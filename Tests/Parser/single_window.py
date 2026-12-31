"""Confirm the hidden parser never opens a second main screen, even on a legacy handoff."""
from pathlib import Path
import os, sys,tempfile, time
from unittest.mock import patch
with tempfile.TemporaryDirectory() as tmp:
    os.environ.update(HOME=tmp,QT_QPA_PLATFORM='offscreen',NO_PROXY='127.0.0.1')
    sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Parser'))
    sys.argv[1:]=['--inline']
    from app import abc_mac,gui,abc_inline
    from PySide6.QtWidgets import QMainWindow
    abc_mac.configure()
    app=gui.setup_app(sys.argv)
    app.setQuitOnLastWindowClosed(False)
    win=gui.MainWindow()
    win.settings.check_core_update=False
    with patch.object(abc_inline.Inline,'read',lambda self:None),patch.object(abc_inline.Inline,'send')as send:
        win.inline=abc_inline.Inline(win)
        abc_mac.attach(win)
        def pump():
            for _ in range(5):
                app.processEvents()
                time.sleep(.03)
            assert not any(w.isVisible() and isinstance(w,QMainWindow) for w in app.topLevelWidgets())
        pump()
        win._show_from_tray()
        send.assert_called_with('focus')
        (abc_mac.DATA/'draft.txt').write_text('https://example.org/test')
        abc_mac.receive(win)
        send.assert_called_with('draft',text='https://example.org/test')
        f=abc_mac.DATA/'parse-temp.txt'
        f.write_text('https://example.org/test')
        f.chmod(0o600)
        abc_mac.receive_shortcut(win)
        send.assert_called_with('shortcut',text='https://example.org/test')
        for mode in ('tasks','history','log','network','download','tasks'):
            win.inline.act({'op':'tool','page':mode})
            pump()
            assert win.inline.tool.isVisible()
            assert not any(x.isVisible() for x in (win.greeting,win.composer_box,win.nav_new,win.brand))
            if mode in ('network','download'):
                assert win.settings_panel.isVisible()
                win.settings_panel.close_panel()
            else:
                win.inline.act({'op':'dismiss'})
            pump()
            assert not win.inline.tool.isVisible()
            print('PASS no second main interface:',mode,flush=True)
        win.inline.act({'op':'end'})
        pump()
