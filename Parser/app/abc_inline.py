"""Private parent/child pipe for the SwiftUI download page. No listening socket.
Only ephemeral IDs and display text go back to the parent, never media URLs or cookies.
The native application owns the only main window. Qt provides optional, scoped dialogs.
"""
from collections import deque
import json
import os
import sys
import threading
import uuid
from pathlib import Path

from PySide6.QtCore import QObject, Signal, QTimer, Qt
from PySide6.QtWidgets import QDialog, QVBoxLayout, QDialogButtonBox
from . import browser, collection, core, login_check, pan, series, site_login
from .history import VIDEO, video_key
from .tg import is_tg_url


class Inline(QObject):
    incoming = Signal(object)

    def __init__(self, win):
        super().__init__(win)
        self.win = win
        self.tool = None
        self.tool_mode = None
        self.objects = {}
        self.pending = deque()
        self.running = set()
        self.auth = None
        self.youtube_state = 'saved' if site_login.logged_in('youtube.com') else 'none'
        self.output_lock = threading.Lock()
        self.incoming.connect(self.dispatch)
        self.timer = QTimer(self, interval=500)
        self.timer.timeout.connect(self.tick)
        self.timer.start()
        threading.Thread(target=self.read, daemon=True).start()
        self.ready()

    def account_state(self, state):
        self.youtube_state = state
        self.send('account', state=state)

    def ready(self):
        s = self.win.settings
        self.send('ready', folder=s.download_dir, subs=s.save_subs, cover=s.save_cover,
                  dm=s.save_danmaku, hdr=s.show_hdr, state=self.youtube_state)

    def read(self):
        try:
            # A daemon thread blocked on sys.stdin.buffer can abort the embedded
            # interpreter when macOS closes the helper while the parent is alive.
            with os.fdopen(os.dup(sys.stdin.fileno()), 'rb') as stream:
                for line in stream:
                    if len(line) <= 200000:
                        msg = json.loads(line)
                        if isinstance(msg, dict):
                            self.incoming.emit(msg)
        finally:
            self.incoming.emit({'op':'end'})

    def send(self, kind, **payload):
        try:
            with self.output_lock:
                print('ABC1 '+json.dumps(dict(event=kind, **payload), ensure_ascii=True, separators=(',',':')), flush=True)
        except (OSError, ValueError):
            pass

    def tick(self):
        if self.auth and not browser.plain_open():
            self.finish_login()
        self.pump()

    def dispatch(self, msg):
        try:
            self.act(msg)
        except Exception:
            self.send('error', text='操作未完成，请重新解析或检查保存目录。')

    def act(self, m):
        w = self.win
        op = m.get('op')
        if op == 'state':
            self.ready()
        elif op == 'end':
            self.timer.stop()
            self.pending.clear()
            self.objects.clear()
            w._force_quit = True
            w._quit()
        elif op == 'forget':
            try:
                count = w.library_view.forget(w, m['ids'])
                self.send('forgot', count=count)
            except Exception:
                self.send('forgot', text='下载列表已更新或记录不可用，请重新选择。')
        elif op == 'tool':
            self.open_tool(m.get('page'), m.get('text', ''))
        elif op == 'dismiss':
            if self.tool:
                self.tool.reject()
        elif op == 'folder':
            dest = m['path']
            if os.path.isabs(dest) and os.path.isdir(dest) and w._set_dir(dest):
                self.ready()
        elif op == 'option' and m.get('key') in ('save_subs','save_cover','save_danmaku','show_hdr'):
            w._toggle_setting(m['key'], bool(m['enable']))
            w.setting_changed(m['key'])
            self.ready()
        elif op == 'login':
            self.login(bool(m.get('interactive')))
        elif op == 'finish':
            self.finish_login()
        elif op == 'reset':
            self.clear()
        elif op == 'parse':
            text = core.unwrap_links(m['text'].strip())
            if pan.has_pan_link(text) or any(is_tg_url(x) for x in core.extract_urls(text)):
                self.open_tool('files', text)
                return
            urls = core.extract_urls(text)
            if not urls:
                self.send('error', text='请输入视频或播放列表链接。')
                return
            if len(urls)>100:
                self.send('error',text='一次最多解析 100 条链接。播放列表可直接粘贴一个网址。')
                return
            self.clear()
            for url in urls:
                self.parse(url)
        elif op == 'retry':
            item = self.objects.get(m['id'])
            if item and item.get('error'):
                self.parse(item['url'], token=m['id'], batch=item.get('batch'))
        elif op == 'list':
            item = self.objects[m['id']]
            col = item['collection']
            if col.get('entries') is not None:
                self.show_list(m['id'], col)
                return
            def load():
                try:
                    collection.load_lazy(col, lambda u: core.Parser._flat(u, w.settings))
                    w.bridge.ui_call.emit(lambda:self.show_list(m['id'], col))
                except Exception:
                    self.send('error',text='未能读取合集，请检查网络后重试。')
            threading.Thread(target=load, daemon=True).start()
        elif op == 'download':
            item = self.objects[m['id']]
            self.enqueue(m['id'], item['video'], int(m['option']), w.settings.download_dir)
        elif op == 'batch':
            item = self.objects[m['id']]
            chosen = set(m['indices'])
            quality = int(m.get('quality', 0))
            for i, entry in enumerate(item['entries']):
                if i not in chosen or entry.get('invalid') or not entry['url'].startswith(('https://','http://')):
                    continue
                key = f"{m['id']}-{i}"
                if key in self.objects and not self.objects[key].get('error'):
                    continue
                batch = (entry, quality, w.settings.download_dir)
                self.objects[key] = dict(batch=batch, url=entry['url'])
                self.pending.append(key)
            self.send('batch',count=len(self.pending))
            self.pump()

    # The legacy desktop window is never shown. A scoped chooser can reuse
    # the complex file trees, settings and section editors without its home,
    # composer, navigation, tray or a second download library window.
    def update_tool(self, page):
        if not self.tool:
            return
        w = self.win
        w.stack.setVisible(self.tool_mode not in ('network', 'download'))
        w.sidebar.setVisible(page == 'history' and self.tool_mode not in ('network', 'download'))
        titles = {'parse':'选择文件与下载选项', 'tasks':'任务详情', 'history':'记录与分区', 'log':'运行日志'}
        self.tool.setWindowTitle(titles.get(page, '下载选项'))
        w.composer_box.hide()
        if page == 'parse':
            w._update_parse_mode()

    def _make_tool(self):
        w = self.win
        box = self.tool = QDialog()
        box.setWindowFlags(Qt.Dialog | Qt.WindowTitleHint | Qt.WindowCloseButtonHint)
        box.setMinimumSize(770, 490)
        layout = QVBoxLayout(box)
        layout.setContentsMargins(0,0,0,0)
        layout.setSpacing(0)
        layout.addWidget(w.takeCentralWidget(), 1)
        w.side_grip.hide()
        collapsed = w.settings.sidebar_collapsed
        w._set_collapsed(False)
        w.settings.sidebar_collapsed = collapsed
        w.side_grip.hide()
        for x in (w.side_spark,w.brand,w.collapse_btn,w.nav_new.parentWidget(),w.account,w.composer_box):
            x.hide()
        self.buttons = QDialogButtonBox()
        self.buttons.setContentsMargins(12,6,12,8)
        self.buttons.addButton('完成', QDialogButtonBox.AcceptRole)
        self.buttons.accepted.connect(box.accept)
        layout.addWidget(self.buttons)
        box.finished.connect(self._done_tool)

    def _done_tool(self, *_):
        self.tool_mode = None
        panel = self.win.settings_panel
        if panel:
            panel.hide()
        self.send('return')
        self.ready()

    def open_tool(self, mode, text=''):
        w = self.win
        if mode not in ('files','network','download','tasks','history','log','torrent','qr','import','telegram','sniff'):
            raise ValueError('Unknown tool')
        if self.tool is None:
            self._make_tool()
        dialog = self.tool
        if dialog.isVisible():
            dialog.raise_()
            dialog.activateWindow()
            self.send('tool')
            return
        self.tool_mode = mode
        if w.settings_panel is not None:
            w.settings_panel.hide()
        settings = mode in ('network','download')
        self.buttons.setVisible(not settings)
        w._go(mode if mode in ('tasks','history','log') else 'parse')
        if mode == 'history':
            w._show_section(None)
        if mode == 'files' and text.strip():
            w.fresh = True
            result = w._submit_text(text)
            if not result or not result[1]:
                self.send('error',text='未能识别链接，请检查地址或稍后再试。')
                return
        screen = dialog.screen().availableGeometry()
        dialog.resize(min(1008 if settings else 970, screen.width() - 40),
                      min(734 if settings else 625, screen.height() - 68))
        if settings:
            w._open_settings(mode)
            if not getattr(w.settings_panel, '_native_close', False):
                w.settings_panel.closed.connect(lambda: dialog.accept() if self.tool_mode in ('network','download') else None)
                w.settings_panel._native_close = True
        dialog.show()
        dialog.raise_()
        dialog.activateWindow()
        w._on_shown_again()
        self.send('tool')
        launch = {'torrent':w._open_torrent_files, 'qr':w._qr_pick_files, 'import':w._import_links,
                  'telegram':w.tg_pick_channel, 'sniff':w.sniff_prompt}.get(mode)
        if launch:
            QTimer.singleShot(0, launch)

    def clear(self):
        self.objects = {k:x for k,x in self.objects.items() if k in self.running or k in self.pending}

    def pump(self):
        while self.pending and len(self.running) < 5:
            token = self.pending.popleft()
            item = self.objects[token]
            self.parse(item['url'], token, item['batch'])

    def parse(self, url, token=None, batch=None):
        w = self.win
        token = token or uuid.uuid4().hex
        obj = self.objects[token] = dict(url=url, batch=batch)
        if batch:
            self.running.add(token)
        label = batch[0]['series']['prefix'] + ' ' + batch[0]['title'] if batch else '正在解析'
        self.send('row', id=token, title=label, state='loading')
        def deliver(fn, payload):
            def received():
                if self.objects.get(token) is not obj:
                    return
                self.running.discard(token)
                try:
                    fn(token, obj, payload)
                except Exception:
                    self.failed(token, obj, '解析结果不可用，请重试。')
                self.pump()
            w.bridge.ui_call.emit(received)
        w.parser.submit(url, lambda _,v:deliver(self.video, v),
                        lambda _,why,raw:deliver(self.failed, why.head or why.text),
                        lambda _,col:deliver(self.expanded, col), probe=not batch,
                        wanted=lambda:self.objects.get(token) is obj)

    def failed(self, token, obj, message):
        obj['error'] = True
        batch = obj.get('batch')
        title = batch[0]['series']['prefix']+' '+batch[0]['title'] if batch else '解析失败'
        self.send('row',id=token,title=title,state='error',detail=str(message)[:160])

    def expanded(self, token, obj, col):
        if obj.get('batch'):
            self.failed(token,obj,'子列表需要单独解析。')
            return
        obj['collection'] = col
        self.win._record_parse(VIDEO, col.get('pkey') or 'list:'+obj['url'], series.name(col),
                               col.get('platform') or '',col.get('uploader') or '',obj['url'],
                               collection.summary(col),len(col.get('entries') or []))
        self.send('row',id=token,title=series.name(col),state='list',collection='选集')
        self.show_list(token, col)

    def show_list(self, token, col):
        if token not in self.objects:
            return
        entries = series.episodes(col)
        self.objects[token]['entries'] = entries
        self.send('list',id=token,title=series.name(col),
                  entries=[dict(id=i, label=e['series']['prefix'], title=str(e.get('title') or '未命名')[:220],
                                invalid=bool(e.get('invalid'))) for i,e in enumerate(entries)])

    def video(self, token, obj, video):
        if 'video' in obj:  # Multiple results on one page
            token = uuid.uuid4().hex
            obj = self.objects[token] = dict(url=obj['url'], batch=obj.get('batch'))
        obj['video'] = video
        obj['collection'] = video.collection
        batch = obj.get('batch')
        if batch:
            entry, quality, folder = batch
            if video.platform == 'YouTube' and entry.get('id') and entry['id'] != video.info.get('id'):
                self.failed(token, obj, '视频标识与列表不一致，已停止该集。')
                return
            video.series = entry['series']
        self.win._record_parse(VIDEO, video_key(video.info), series.title(video), video.platform,
                               video.uploader, video.info.get('webpage_url') or obj['url'],
                               core.short_summary(video.info, video.options))
        if not video.options:
            self.failed(token,obj,'没有可用的媒体格式。')
            return
        if batch and not video.info.get('is_live'):
            choices = [(i,o.res) for i,o in enumerate(video.options) if o.kind == 'video']
            if choices:
                eligible = [x for x in choices if quality <= 0 or x[1] <= quality]
                index = (max(eligible,key=lambda x:x[1]) if eligible else min(choices,key=lambda x:x[1]))[0]
                self.enqueue(token,video,index,folder)
                return
        self.send('row', id=token, title=series.title(video), state='video', detail=video.platform,
                  collection=collection.kind_label(video.collection) if video.collection else None,
                  options=[str(o.label)[:140] for o in video.options])

    def enqueue(self, token, video, index, folder):
        w = self.win
        option = video.options[index]
        key = video_key(video.info)
        if any(video_key(t.video.info)==key and t.option.format==option.format and
               t.status in (core.QUEUED,core.RUNNING,core.MERGING,core.PAUSED)
               for t in w.manager.tasks):
            status = '任务已在队列'
        elif w.history and any(h['quality']==option.tag and h['exists'] and
                               (not video.series or os.path.basename(h['filepath']).startswith(video.series['prefix']+' ')
                                and Path(h['filepath']).parent == Path(folder)/video.series['folder'])
                               for h in w.history.lookup(video.info)) and not video.info.get('is_live'):
            status = '已下载，跳过'
        else:
            task = core.DownloadTask(video, option, folder, save_cover=w.settings.save_cover)
            task.save_subs = w.settings.save_subs
            task.save_danmaku = w.settings.save_danmaku
            task.cloud = w.cloud_wanted()
            w.manager.add(task)
            status = '已加入下载'
        self.send('row', id=token, state='added', title=series.title(video), detail=status,
                  collection=collection.kind_label(video.collection) if video.collection else None)

    def login(self, interactive):
        if self.auth or getattr(self,'checking',False):
            return
        self.checking = True
        site = site_login.get('youtube.com')
        def run():
            try:
                if interactive:
                    name = site_login.browser_of(site.key) or browser.find_browser()[1]
                    browser.open_plain(site.url, name)
                    self.auth = (site,name)
                    self.send('auth',state='open',text='在专用浏览器中登录 YouTube，再点击「完成登录」。')
                else:
                    try:
                        site_login.ensure_fresh('https://www.youtube.com/', force=True)
                    except (OSError, browser.BrowserError):
                        pass
                    self.checked(site)
            except Exception:
                self.send('auth',state=self.youtube_state,text='无法打开登录窗口，请检查登录浏览器。' if interactive
                          else '暂时无法检查登录状态，请稍后重试。')
            finally:
                self.checking = False
        threading.Thread(target=run,daemon=True).start()

    def checked(self, site):
        res = login_check.check(site.key,self.win.settings,saved=site_login.logged_in(site.key),force=True)
        self.youtube_state = res.state
        self.send('auth',state=res.state,text='YouTube · '+res.text)

    def finish_login(self):
        if not self.auth:
            return
        site,name = self.auth
        self.auth = None
        self.checking = True
        def run():
            try:
                browser.close_plain()
                fresh = browser.read_cookies(name)
                if not site_login.save(site,fresh,name):
                    self.send('auth',state=self.youtube_state,text='未检测到新登录。')
                    return
                self.checked(site)
            except Exception:
                self.send('auth',state=self.youtube_state,text='读取登录状态失败，请检查钥匙串权限后重试。')
            finally:
                self.checking = False
        threading.Thread(target=run,daemon=True).start()
