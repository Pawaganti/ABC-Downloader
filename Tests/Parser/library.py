"""Test the parser side using disposable jobs only."""
import json, os, sys, time, tempfile
from pathlib import Path
from types import SimpleNamespace as Obj
from unittest.mock import Mock

with tempfile.TemporaryDirectory(prefix='abc-library-') as tmp:
    os.environ['HOME'] = tmp
    sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Parser'))
    from app import abc_mac as mac, abc_library as lib, core
    mac.DATA.mkdir(parents=True,exist_ok=True)
    path = str(Path(tmp)/'test.mp4')
    task = Obj(status=core.RUNNING, video=Obj(title='样片', url='https://example.invalid/?token=private'),
               filepath='', downloaded=12, total=90, speed=9, live=False, id=12)
    win = Obj(manager=Mock(tasks=[task]),pan=Mock(tasks={'t':dict(status='paused', size=50, name='云盘文件')}),
              history=Mock(),_submit_text=Mock(return_value=(1,1)),_notify_submitted=Mock(),_show_from_tray=Mock())
    win.history.recent.return_value=[dict(id=1, title='历史', filepath=path, size=30, ts=10)]
    library=lib.Library(mac.DATA)
    library.refresh(win)
    file=mac.DATA/'library-v1.json'
    rows=sorted(json.loads(file.read_text()), key=lambda r: ["video","drive","history"].index(r["origin"]))
    assert len(rows)==3 and 'private' not in file.read_text() and not file.stat().st_mode & 0o077
    def send(op, *ids):
        (mac.DATA/'control-123.json').write_text(json.dumps(dict(op=op,ids=ids)))
        library.refresh(win)
    send('pause',rows[0]['id'].upper(), rows[0]['id'])
    win.manager.pause.assert_called_once_with(task)
    task.live=True
    send('pause',rows[0]['id'])
    assert win.manager.pause.call_count==1
    task.live=False
    task.status=core.PAUSED
    send('resume',rows[0]['id'],rows[1]['id'])
    win.manager.resume.assert_called_once_with(task)
    win.pan.call.assert_called_once_with('resumeMany', {'ids':['t']})
    task.status=core.DONE
    task.filepath=path
    library.refresh(win)
    assert len(json.loads(file.read_text()))==2
    assert json.loads(file.read_text())[0]["id"] == rows[2]["id"]
    for text in ['file:///tmp/local', 'https://example.invalid/test']:
        f=mac.DATA/'parse-123.txt'
        f.write_text(text)
        f.chmod(0o600)
        mac.receive_shortcut(win)
    win._submit_text.assert_called_once_with('https://example.invalid/test')
    print('PASS local projection, dedup, no URLs, pause/resume, live protection, shortcut parsing')
    if sys.platform=='darwin':
        mac.prevent_idle_sleep(True,10)
        proc=mac._sleep_guard
        try:
            assert proc and proc.poll() is None
            mac.prevent_idle_sleep(True,14)
            assert mac._sleep_guard is proc
            (mac.ROOT/'Settings.json').write_text('{"preventSleep":false}')
            mac.prevent_idle_sleep(True,18)
            assert mac._sleep_guard is None
            proc.wait(timeout=3)
        finally:
            mac.prevent_idle_sleep(False,19)
        print('PASS macOS sleep assertion started, reused and released')
