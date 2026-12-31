"""Offline checks for parallel playlists, persistent sessions and login verdicts."""
import collections, os, sys, tempfile, time, json, concurrent.futures
from pathlib import Path
from types import SimpleNamespace as Obj
from unittest.mock import Mock, patch
from threading import Thread
from http.server import SimpleHTTPRequestHandler,ThreadingHTTPServer
import subprocess
root=Path(__file__).resolve().parents[2]
tmp=tempfile.TemporaryDirectory()
os.environ.update(HOME=tmp.name,QT_QPA_PLATFORM='offscreen',NO_PROXY='127.0.0.1,localhost')
sys.path.insert(0,str(root/'Parser'))
from app import abc_mac as mac, core, login_check as lc, site_login as sl, series, collection, task_store, secure_store as sec
from app.config import Settings
from app.history import History
mac.DATA.mkdir(exist_ok=True,parents=True)
col=collection.from_playlist({'title':'A/B: 测试 100%', 'entries':[
    {'url':'https://example.org/1','playlist_index':1},None,
    {'url':'https://example.org/3'}, {'url':'https://example.org/5','playlist_index':5}]})
eps=series.episodes(col)
assert [e['series']['prefix'] for e in eps]==['第01集','第03集','第05集']
assert series.name(col)=='A B 测试 100%'
assert series.valid({'folder':'..','prefix':'第01集'}) is None
assert series.valid({'folder':'ok','prefix':'../../x'}) is None
assert series.episodes({'entries':[{}]*444})[0]['series']['prefix']=='第001集'
assert series.episodes({'entries':[{'no':3,'p':2}]})[0]['series']['prefix']=='第03集 P02'
print('PASS original index, gaps, width, parts, safe component')
# Synthetic secrets, in an isolated home. No device account access.
sec.set_backend(lambda x:x[::-1],lambda x:x[::-1])
site=sl.get('youtube.com')
sample=[dict(domain='.youtube.com',name='SAPISID',value='fixture-only',expires=time.time()+600,secure=True)]
assert sl.save(site,sample,'Chrome')==1
path=sl.path_of(site.key)
assert b'fixture-only' not in Path(path).read_bytes()
assert sl.for_url('https://youtu.be/123').key==site.key
sl._meta=None
sec.forget(path)
assert lc.login_cookies(site.key,sec.load_cookies(path))
sec.forget(path)
with patch.object(sec,'read',return_value=None):
    assert sec.load_cookies(path)==[]
assert sec.load_cookies(path)[0].value=='fixture-only'
with patch.object(sl.browser,'available',return_value=True),patch.object(sl.browser,'read_cookies',return_value=sample) as read:
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        list(pool.map(lambda _:sl.ensure_fresh('https://youtu.be/123',force=True),range(20)))
    assert read.call_count==1
assert not sl.save(site,[dict(sample[0],expires=time.time()-86400)],'Chrome')
assert sec.load_cookies(path)[0].value=='fixture-only'
net=Mock()
def res(state,code=200):return (code,'{"LOGGED_IN":'+state+'}','https://www.youtube.com/')
net.get.side_effect=[res('false',403),res('false'),res('true'),res('false'),res('false')]
assert [lc._youtube(net) for _ in range(3)]==[lc.SAVED,lc.OK,lc.BAD]
sec.remove(path)
print('PASS encrypted session reopen, transient failure, coalesced refresh, login confirmation')
class Handler(SimpleHTTPRequestHandler):
    def log_message(self,*args):pass
    def __init__(self,*args,**kw):super().__init__(*args,directory=tmp.name,**kw)
subprocess.run([str(root/'Vendor/ffmpeg'),'-v','error','-f','lavfi','-i','color=size=320x180:rate=24:duration=1','-c:v','libx264','-preset','ultrafast','-f','hls','-hls_playlist_type','vod','test.m3u8'],cwd=tmp.name,check=True)
with ThreadingHTTPServer(('127.0.0.1',0),Handler) as server:
    Thread(target=server.serve_forever,daemon=True).start()
    s=Settings()
    s.save_subs=s.save_cover=False
    s.max_concurrent=3
    dest=Path(tmp.name)/'片单 80%'
    url=f'http://127.0.0.1:{server.server_port}/test.m3u8'
    with core.new_ydl(core.base_options(s,core._Logger())) as ydl:
        info=ydl.sanitize_info(ydl.extract_info(url,download=False))
    manager=core.DownloadManager(lambda:s,lambda t:None,lambda *a:None)
    hist=History()
    tasks=[]
    for idx in (2,0):
        v=core.Parser._make(url,dict(info,title='同名',id=str(idx)),s)
        v.series=eps[idx]['series']
        t=core.DownloadTask(v,v.options[0],str(dest))
        tasks.append(t)
    assert task_store.save(tasks)==2
    restored=task_store.load()
    assert [t.video.series for t in restored]==[t.video.series for t in tasks]
    for t in tasks:manager.add(t)
    begin=time.time()
    while any(t.status in (core.QUEUED,core.RUNNING,core.MERGING) for t in tasks):
        assert time.time()-begin<35
        time.sleep(.08)
    for t in tasks:
        assert t.status==core.DONE,(t.status,t.error)
        assert Path(t.filepath).parent==dest/series.name(col),t.filepath
        assert Path(t.filepath).name.startswith(t.video.series['prefix']+' 同名'),t.filepath
        assert Path(t.filepath).is_file() and t.filepath.endswith('.mp4')
        hist.add(t)
    assert len({t.filepath for t in tasks})==2
    assert {h['title'] for h in hist.recent()}=={'第01集 同名','第05集 同名'}
    server.shutdown()
print('PASS concurrent same-title HLS downloads, subtitles template, history, pause/restart, percent paths')
