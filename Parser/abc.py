"""ABC下载 macOS parser entry point. Adapted from LinkDownloader 2.8.1."""
import fcntl
import os
import sys

if __name__ == '__main__':
    if sys.argv[1:] == ['--check-components']:
        from app.abc_check import run
        sys.exit(run())
    from app import abc_mac
    # Finder, Spotlight and pre-1.5 shortcuts can still target this nested bundle.
    # Only a piped child of the native UI should ever run the parser.
    if sys.argv[1:] != ['--inline']:
        abc_mac.library()
        sys.exit(0)
    abc_mac.configure()
    lock = open(abc_mac.DATA / 'parser.lock', 'a+b')
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit(0)
    if sys.stdout is None or sys.stderr is None:
        sys.stdout = sys.stderr = open(os.devnull, 'w')
    from app import core_update
    if getattr(sys, 'frozen', False):
        core_update.install_override()
    from app import gui
    gui.run()
