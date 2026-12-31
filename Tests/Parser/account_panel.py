"""Exercise the actual account UI, without opening a browser or using saved sessions."""
from pathlib import Path
import os
import sys
import tempfile
import time
from unittest.mock import patch

with tempfile.TemporaryDirectory() as home:
    os.environ.update(HOME=home, QT_QPA_PLATFORM='offscreen', NO_PROXY='127.0.0.1')
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Parser'))
    sys.argv[1:] = ['--inline']
    from app import abc_inline, abc_mac, browser, gui, login_check, login_ui, site_login, theme
    from PySide6.QtCore import QPoint
    from PySide6.QtWidgets import QComboBox, QPushButton

    abc_mac.configure()
    app = gui.setup_app(sys.argv)
    app.setQuitOnLastWindowClosed(False)
    win = gui.MainWindow()
    win.settings.check_core_update = False

    def pump():
        for _ in range(8):
            app.processEvents()
            time.sleep(.02)

    def fits(panel):
        area = panel.pages['network']
        assert panel.size() == win.central.size() == win.inline.tool.size()
        assert panel.panel.geometry() == panel.rect()
        assert win.stack.isHidden() and win.sidebar.isHidden() and not win.isVisible()
        assert area.horizontalScrollBar().maximum() == 0
        for control in area.findChildren(QPushButton) + area.findChildren(QComboBox):
            if control.isVisible():
                x = control.mapTo(area.viewport(), QPoint(0, 0)).x()
                assert x >= 0 and x + control.width() <= area.viewport().width(), control
                assert control.width() >= control.minimumSizeHint().width() - 2, control

    with (patch.object(abc_inline.Inline, 'read', lambda self: None),
          patch.object(abc_inline.Inline, 'send') as send,
          patch.object(site_login, 'status', return_value={'youtube.com': {'saved': 1}}) as saved,
          patch.object(site_login, 'refresh'),
          patch.object(login_check, 'check_all', return_value=[]),
          patch.object(browser, 'open_plain'),
          patch.object(browser, 'close_plain')):
        win.inline = abc_inline.Inline(win)
        abc_mac.attach(win)
        win.inline.open_tool('network')
        pump()
        panel = win.settings_panel
        assert panel.account_mark.isVisible() and panel.heading.text() == '账号登录'
        assert panel.site_tags['youtube.com'].text() == '待确认'
        for mode, width, height in [('light', 1008, 734), ('light', 770, 490), ('dark', 870, 602)]:
            theme.apply(app, mode)
            win.inline.tool.resize(width, height)
            pump()
            for state, label in [('ok','已登录'), ('saved','待确认'), ('bad','已失效')]:
                panel._show_site(login_check.Login('youtube.com', 'YouTube', state, offline=state == 'saved'))
                pump()
                fits(panel)
                assert panel.site_tags['youtube.com'].text() == label
                send.assert_called_with('account', state=state)
                win.inline.ready()
                assert send.call_args.kwargs['state'] == state
            print('PASS', mode, width, height, 'login panel and status')
        dialog = login_ui.LoginDialog(win.central, site_login.get('youtube.com'), win.settings)
        dialog.open()
        pump()
        assert dialog.rect().contains(dialog.panel.geometry())
        assert dialog.done_btn.isVisible() and dialog.done_btn.isEnabled()
        dialog._cancel()
        pump()
        area = panel.pages['network']
        area.verticalScrollBar().setValue(area.verticalScrollBar().maximum())
        panel.close_panel()
        pump()
        assert not win.inline.tool.isVisible()
        win.inline.open_tool('tasks')
        pump()
        assert win.stack.isVisible() and not panel.isVisible()
        win.inline.act({'op': 'dismiss'})
        saved.return_value = {}
        win.inline.open_tool('network')
        pump()
        assert area.verticalScrollBar().value() == 0
        assert win.inline.youtube_state == 'none' and panel.site_tags['youtube.com'].text() == '未登录'
        fits(panel)
        panel.close_panel()
        pump()
        win.inline.act({'op': 'end'})
        pump()
        print('PASS login prompt, reopen, logout and no second main window')
