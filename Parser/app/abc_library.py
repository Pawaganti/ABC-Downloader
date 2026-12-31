"""View-only projection for the native library. Never migrate databases or export URLs."""
import json
import os
import stat
import time
import uuid
from pathlib import Path

from . import core, pan, series

VIDEO = {core.QUEUED: 'waiting', core.RUNNING: 'running', core.MERGING: 'finishing',
         core.PAUSED: 'paused', core.DONE: 'done', core.EXISTS: 'done', core.FAILED: 'failed'}
DRIVE = {pan.QUEUED: 'waiting', pan.RUNNING: 'running', pan.COMPLETED: 'done',
         pan.PAUSED: 'paused', pan.FAILED: 'failed'}


def number(value):
    try:
        return max(0, min(2**60, int(value or 0)))
    except (TypeError, ValueError, OverflowError):
        return 0


class Library:
    def __init__(self, folder):
        self.folder = folder
        self.session = uuid.uuid4()
        self.starts = {}
        self.last_history = -10
        self.history = []
        self.last_write = -10
        self.previous = None
        self.actions = {}

    @staticmethod
    def history_id(row_id):
        return str(uuid.uuid5(uuid.NAMESPACE_URL, 'abc/history/'+str(row_id)))

    def forget(self, win, ids):
        # The pipe can only address known record IDs. It accepts no paths or SQL.
        wanted = {str(i).lower() for i in ids}
        if not wanted:
            return 0
        records = [r for r in win.history.recent(limit=-1, kind='video')
                   if self.history_id(r['id']) in wanted]
        tasks, drive = [], []
        for uid in wanted:
            if uid not in self.actions:
                continue
            engine, _, item = self.actions[uid]
            if engine == 'video' and item in win.manager.tasks and item.status in (core.DONE, core.EXISTS, core.FAILED):
                tasks.append(item)
            elif engine == 'drive' and win.pan.tasks.get(item, {}).get('status') in (pan.COMPLETED, pan.FAILED):
                drive.append(item)
        if len(records) + len(tasks) + len(drive) != len(wanted):
            raise ValueError('列表已更新，请重新选择。')
        if records:
            win._forget_records(records)
        for task in tasks:
            win._remove_task(task)
        if drive:
            win.pan.call('removeMany', {'ids': drive, 'deleteFile': False})
        self.last_history = -10
        self.refresh(win)
        return len(wanted)


    def commands(self, win, actions):
        for file in list(self.folder.glob('control-*.json'))[:16]:
            try:
                meta = file.lstat()
                if not stat.S_ISREG(meta.st_mode) or meta.st_uid != os.getuid():
                    continue
                data = file.read_bytes() if meta.st_size <= 100000 and -1 < time.time()-meta.st_mtime < 60 else b''
                file.unlink()
                if not data:
                    continue
                msg = json.loads(data)
                if not isinstance(msg, dict) or not isinstance(msg.get('ids'), list):
                    continue
                op = msg.get('op')
                if op not in ('pause','resume'):
                    continue
                ids = [key.lower() for key in msg['ids'] if isinstance(key, str)]
                drive = []
                for key in dict.fromkeys(ids):
                    if key not in actions:
                        continue
                    engine, state, obj = actions[key]
                    if state not in (('waiting','running') if op == 'pause' else ('paused','failed')):
                        continue
                    if engine == 'drive':
                        drive.append(obj)
                    elif op == 'pause':
                        if not obj.live:
                            win.manager.pause(obj)
                    else:
                        win.manager.resume(obj)
                if drive:
                    win.pan.call(op + 'Many', {'ids':drive})
            except (ValueError, OSError, TypeError):
                continue

    def refresh(self, win):
        now = time.monotonic()
        rows, actions, completed = [], {}, set()
        if win.history and now - self.last_history >= 4:
            self.history = win.history.recent(limit=-1)
            self.last_history = now

        def add(engine, key, state, title, path, size, count, speed=0, stamp=None, task=None, platform=''):
            if not state:
                return
            path = str(path or '')
            if not os.path.isabs(path) or '\x00' in path or state != 'done':
                path = ''
            if path:
                if path in completed:
                    return
                completed.add(path)
            stable = engine == 'history'
            uid = str(uuid.uuid5(uuid.NAMESPACE_URL if stable else self.session, 'abc/'+engine+'/'+str(key)))
            if not stable:
                actions[uid] = (engine, state, task)
            title = str(title or os.path.basename(path) or '解析任务')
            if '://' in title or '?token=' in title:
                title = '解析任务'
            platform = str(platform or '')[:80]
            if '/' in platform or '?' in platform:
                platform = ''
            rows.append(dict(id=uid, origin=engine, platform=platform, phase=state, name=title[:350], path=path,
                             size=number(size), count=number(size if state=='done' and size else count),
                             speed=number(speed) if state=='running' else 0,
                             live=bool(engine=='video' and task.live),
                             created=stamp or self.starts.setdefault(uid, time.time())))

        # Prefer a persistent row over any transient completed task for the same file.
        for item in self.history:
            if not item['filepath'] and not item['size']:
                continue
            add('history', item['id'], 'done', item['title'], item['filepath'], item['size'], item['size'],
                stamp=item['ts'], platform=item.get('platform'))
        for t in list(win.manager.tasks):
            add('video', t.id, VIDEO.get(t.status), os.path.basename(t.filepath) or series.title(t.video),
                t.filepath, t.total, t.downloaded, t.speed, task=t, platform=getattr(t.video, 'platform', ''))
        for key, item in list(win.pan.tasks.items()):
            add('drive', key, DRIVE.get(item.get('status')), item.get('name'), item.get('filePath'),
                item.get('size'), item.get('downloaded'), item.get('speed'), task=key)
        self.commands(win, actions)
        self.actions = actions
        target = self.folder / 'library-v1.json'
        if rows == self.previous:
            if now - self.last_write >= 4 and actions and target.is_file():
                os.utime(target, follow_symlinks=False)
                self.last_write = now
            return
        tmp = self.folder / ('.library-' + uuid.uuid4().hex)
        try:
            with tmp.open('xb') as f:
                os.fchmod(f.fileno(), 0o600)
                f.write(json.dumps(rows, separators=(',',':'), ensure_ascii=False).encode())
            tmp.replace(target)
        finally:
            tmp.unlink(missing_ok=True)
        self.previous = rows
        self.last_write = now
