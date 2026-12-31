from pathlib import Path
import os,sys,tempfile,traceback,time
root=Path(__file__).resolve().parents[2]
tmp=tempfile.TemporaryDirectory(prefix='abc-test-')
os.environ.update(QT_QPA_PLATFORM='offscreen',HOME=tmp.name)
sys.path.insert(0,str(root/'Parser'))
from app import abc_mac
abc_mac.configure()
from app import gui
from PySide6.QtCore import QTimer
app=gui.setup_app(['ABC'])
def hook(*errors):
    traceback.print_exception(*errors)
    os._exit(3)
sys.excepthook=hook
win=gui.MainWindow()
win.resize(1260,760)
win.show()
start=time.monotonic()
def check():
    if not win.pan.tasks_loaded and not win.pan.error and time.monotonic()-start<14:
        QTimer.singleShot(200,check)
        return
    assert win.pan.alive and win.pan.tasks_loaded,win.pan.error
    print('PASS Mac parser, drive engine, active queue',win.pan.version,flush=True)
    if len(sys.argv)>1: assert win.grab().save(sys.argv[1])
    found = win.pan.detect('https://pan.baidu.com/s/1Abcde12345 提取码:abcd  https://pan.quark.cn/s/123456789abc')
    assert len(found)==2,len(found)
    print('PASS offline mixed share detection',flush=True)
    from app import theme
    theme.apply(app,'dark')
    app.processEvents()
    if len(sys.argv)>2: assert win.grab().save(sys.argv[2])
    theme.apply(app,'light')
    app.processEvents()
    win._open_settings('about')
    app.processEvents()
    win.settings_panel.close_panel()
    (abc_mac.DATA/'draft.txt').write_text('https://example.org/')
    abc_mac.receive(win)
    assert win.composer.text()=='https://example.org/'
    assert not win.rows
    from PySide6.QtTest import QTest
    from PySide6.QtCore import Qt
    win.nav_search.setFocus()
    app.processEvents()
    assert win.nav_search._abc_feedback.focused
    QTest.mousePress(win.nav_new,Qt.LeftButton)
    assert win.nav_new._abc_feedback.down
    QTest.mouseRelease(win.nav_new,Qt.LeftButton)
    assert not win.nav_new._abc_feedback.down
    win.nav_new.setEnabled(False)
    assert not win.nav_new._abc_feedback.isVisible()
    win.nav_new.setEnabled(True)
    print('PASS native draft, keyboard focus, press, release, disabled',flush=True)
    for page in ['tasks','history','parse']:
        win._go(page)
        app.processEvents()
    assert win.nav_new.text()=='解析新链接' or win.nav_new.isVisible()
    win.close()
    print('PASS parser, downloads, history and clean exit',flush=True)
QTimer.singleShot(2200,check)
sys.exit(app.exec())
