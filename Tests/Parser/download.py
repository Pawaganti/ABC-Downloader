"""Full parser, selector and remux run with a local test video. No accounts."""
import importlib.util, os, sys, tempfile, time, traceback
from pathlib import Path
from threading import Thread
root = Path(__file__).resolve().parents[2]
tmp=tempfile.TemporaryDirectory(prefix='abc-integration-')
dest=Path(tmp.name)
os.environ.update(QT_QPA_PLATFORM='offscreen',HOME=tmp.name,TOOL_DIR=str(root/'Vendor'),NO_PROXY='127.0.0.1,localhost')
sys.path.insert(0,str(root/'Parser'))
from app import abc_mac
abc_mac.configure()
from app import gui,core
from PySide6.QtCore import QTimer
spec = importlib.util.spec_from_file_location("fixture",root/"Tests/Media/run.py")
fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixture)
original = fixture.fixture(dest)
server = fixture.ThreadingHTTPServer(("127.0.0.1",0),fixture.VideoFixture)
Thread(target=server.serve_forever,daemon=True).start()
app=gui.setup_app(['ABC'])
def hook(*errors):
    traceback.print_exception(*errors)
    os._exit(3)
sys.excepthook=hook
win=gui.MainWindow()
win.settings.save_subs=False
win.settings.notify_done=False
win.settings.check_core_update=False
win._check_core_update=lambda:None
win.show()
start=time.monotonic()
def inspect():
    assert time.monotonic()-start<45,'timeout'
    if not win.pan.alive:return
    if not win.rows:
        text='视频分享 http://127.0.0.1:%d/master.m3u8'%server.server_port
        win.composer.edit.setPlainText(text)
        win._parse_input()
        assert len(win.rows)==1
        return
    key,row=next(iter(win.rows.items()))
    assert row.state!='error',row.error
    if row.state!='ok' or not row.combo:return
    if not win.manager.tasks:
        print('PASS quality selection',[o.label for o in row.video.options],flush=True)
        assert win._download_row(key,quiet=True)
        return
    task=win.manager.tasks[0]
    assert task.status!=core.FAILED,task.error
    if task.status!=core.DONE:return
    path=Path(task.filepath)
    assert path.is_file() and path.suffix=='.mp4' and dest in path.parents,path.name
    fixture.inspect(path,original)
    print('PASS parser UI -> HLS playlist -> actual download -> local MP4',flush=True)
    timer.stop()
    win.close()
timer=QTimer(win,interval=200)
timer.timeout.connect(inspect)
timer.start()
try:
    sys.exit(app.exec())
finally:
    server.shutdown()
    server.server_close()
