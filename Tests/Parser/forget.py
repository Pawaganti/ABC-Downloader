"""Only temporary, synthetic records. Exercise the same scoped confirmations as Qt."""
import os, sys, tempfile
from pathlib import Path
from types import SimpleNamespace as Obj
from unittest.mock import patch, Mock
with tempfile.TemporaryDirectory() as tmp:
    os.environ.update(HOME=tmp,QT_QPA_PLATFORM='offscreen')
    sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Parser'))
    from app.history import History, VIDEO, PAN
    from app import gui
    h=History(path=str(Path(tmp)/'history.db'))
    f=Path(tmp)/'v.mp4'
    f.write_bytes(b'test')
    def add(i):
        rid=h.add_record(str(i),str(i),'YouTube','','','1080',str(f),4)
        return rid
    ids=[add(i) for i in range(352)]
    sid=h.record(ids[0])['section_id']
    assert sid
    h.move(ids[-2:],None)
    h.add_parse(PAN,'d','云盘','','','')
    h.add_parse(VIDEO,'v','视频','','','')
    win=Obj(history=h,manager=Obj(tasks=[]),_after_history_change=Mock(),notify=Mock())
    win._forget_records=lambda rows, **kw:gui.MainWindow._forget_records(win,rows,**kw)
    def scoped(*args):
        gui.MainWindow._clear_scope(win,*args)
    with patch.object(gui.ui,'confirm',return_value=False):scoped(True,sid,VIDEO,'','YouTube')
    assert h.count()==352
    with patch.object(gui.ui,'confirm',return_value=True):
        scoped(True,sid,VIDEO,'349','YouTube')
        assert h.count()==351 and not h.record(ids[349])
        scoped(True,sid,VIDEO,'','YouTube')
        assert h.count()==2 and all(h.record(i) for i in ids[-2:])
        assert h.parse_count()==2
        scoped(False,None,PAN,'','云盘')
        assert h.parse_count()==1 and h.parse_count(VIDEO)==1 and h.count()==2
        gui.MainWindow._delete_history(win,ids[-1])
    assert h.count()==1 and h.record(ids[-2]) and f.read_bytes()==b'test'
    snapshot=h.recent(limit=-1)
    add(42)
    h.forget_snapshot(snapshot)
    assert h.count()==1 and h.record(h.recent()[0]['id'])['title']=='42'
    print('PASS 352 rows, cancellation, paginated section, search, single item, other sources and later downloads preserved')
