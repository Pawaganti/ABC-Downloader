"""ABC下载 macOS bridge (added 2026-12-16). No system-browser profile access."""
import json
import os
from pathlib import Path
import subprocess
import sys

FROZEN = bool(getattr(sys, 'frozen', False))
HERE = Path(sys.executable).resolve() if FROZEN else Path(__file__).resolve()
HELPERS = HERE.parents[3] if FROZEN else HERE.parents[2] / 'Vendor'
ROOT = Path.home() / 'Library/Application Support/TideFetch'
DATA = ROOT / 'Parser'
ICON = Path(getattr(sys, '_MEIPASS', HERE.parents[1])) / 'app/abc.png'


def shared_folder():
    try:
        configured = json.loads((ROOT / 'Settings.json').read_text()).get('folder')
        if configured and os.path.isabs(configured):
            return configured
    except (OSError, ValueError, TypeError, AttributeError):
        pass
    return str(Path.home() / 'Downloads')


def keyring(operation, data):
    try:
        result = subprocess.run([str(HELPERS / 'ABCSeal'), operation, 'parser'],
                                input=data, capture_output=True, check=True, timeout=90)
        return result.stdout
    except (OSError, subprocess.SubprocessError) as exc:
        raise OSError('无法访问 ABC下载 的钥匙串项目，未保存未加密的登录信息。') from exc


def open_file(path):
    from PySide6.QtCore import QUrl
    from PySide6.QtGui import QDesktopServices
    path = os.fspath(path)
    if path.startswith(('https://','http://')):
        return QDesktopServices.openUrl(QUrl(path))
    if not os.path.isabs(path) or not os.path.exists(path):
        return False
    return QDesktopServices.openUrl(QUrl.fromLocalFile(path))


def library():
    if FROZEN:
        parent = HELPERS.parents[1]
        if not (parent/'Contents/MacOS/TideFetch').is_file():
            parent = Path('/Applications/ABC下载.app')
        if parent.suffix == '.app' and (parent/'Contents/MacOS/TideFetch').is_file():
            subprocess.Popen(['/usr/bin/open', str(parent)])


def configure():
    os.umask(0o077)
    DATA.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.environ['PATH'] = str(HELPERS) + ':/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin'
    from . import secure_store
    secure_store.set_backend(lambda data: keyring('seal',data), lambda data: keyring('open',data))


def receive(win):
    """Consume plain drafts only. They always require confirmation."""
    import time
    draft = DATA / 'draft.txt'
    try:
        info = draft.lstat()
        import stat
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > 100000:
            return
        text = draft.read_text() if -1 < time.time() - info.st_mtime < 90 else ''
        draft.unlink()
    except (OSError, UnicodeError):
        return
    if text.strip():
        if getattr(win, 'inline', None):
            win.inline.send('draft', text=text.strip())
            return
        win._show_from_tray()
        win._new_parse()
        win.composer.edit.appendPlainText(text.strip())


def attach(win):
    from PySide6.QtCore import QTimer
    win.abcInbox = QTimer(win, interval=500)
    from .abc_library import Library
    import logging
    library_view = win.library_view = Library(DATA)

    def poll():
        receive(win)
        try:
            receive_shortcut(win)
            library_view.refresh(win)
        except Exception:
            logging.exception('ABC library refresh failed')
    win.abcInbox.setInterval(1000)
    win.abcInbox.timeout.connect(poll)
    win.abcInbox.start()
    poll()


_sleep_guard = None
_check_after = 0


def prevent_idle_sleep(active, now):
    """Own one idle-sleep assertion while recording, transferring or merging."""
    global _sleep_guard, _check_after
    if sys.platform != 'darwin':
        return
    if active and now < _check_after:
        return
    _check_after = now + 3 if active else 0
    if active:
        try:
            active = json.loads((ROOT / 'Settings.json').read_text()).get('preventSleep', True)
        except (ValueError, OSError, AttributeError):
            pass
    if _sleep_guard and _sleep_guard.poll() is not None:
        _sleep_guard = None
    if active and not _sleep_guard:
        try:
            _sleep_guard = subprocess.Popen(['/usr/bin/caffeinate', '-i', '-w', str(os.getpid())],
                                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                             stderr=subprocess.DEVNULL)
        except OSError:
            pass
    elif not active and _sleep_guard:
        _sleep_guard.terminate()
        _sleep_guard = None


def receive_shortcut(win):
    """An explicit native hotkey can request parsing, never a download."""
    import time
    import stat
    from urllib.parse import urlsplit
    for file in list(DATA.glob('parse-*.txt'))[:5]:
        meta = file.lstat()
        if not stat.S_ISREG(meta.st_mode) or meta.st_uid != os.getuid() or meta.st_mode & 0o077:
            continue
        data = file.read_bytes() if meta.st_size <= 100000 and -1 < time.time()-meta.st_mtime < 60 else b''
        file.unlink()
        links = []
        for line in data.decode('utf-8', errors='ignore').splitlines()[:100]:
            u = urlsplit(line)
            if (u.scheme in ('http','https') and u.hostname and not u.username and not u.password) or (
                    u.scheme == 'magnet' and 'xt=urn:bt' in u.query):
                links.append(line)
        if links:
            if getattr(win, 'inline', None):
                win.inline.send('shortcut', text='\n'.join(links))
                continue
            win._show_from_tray()
            result = win._submit_text('\n'.join(links))
            if result is not None:
                win._notify_submitted(result)
