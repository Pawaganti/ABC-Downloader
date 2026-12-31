"""Run the actual native protocol with an isolated home and local HLS."""
import subprocess, os, sys, tempfile, threading, json, time, queue
from pathlib import Path
from http.server import SimpleHTTPRequestHandler,ThreadingHTTPServer
root=Path(__file__).resolve().parents[2]
class Handler(SimpleHTTPRequestHandler):
    def log_message(self,*args): pass
    def __init__(self,*args,**kw):
        super().__init__(*args,directory=tmp,**kw)
with tempfile.TemporaryDirectory(prefix="abc-inline-") as tmp, ThreadingHTTPServer(('127.0.0.1',0),Handler) as server:
    env=dict(os.environ, HOME=tmp, QT_QPA_PLATFORM='offscreen', NO_PROXY='127.0.0.1,localhost',PYTHONDONTWRITEBYTECODE='1')
    folder=Path(tmp)/'Library/Application Support/TideFetch/Parser'
    folder.mkdir(parents=True)
    (folder/'config.json').write_text(json.dumps(dict(check_core_update=False, save_subs=False, notify_done=False,notify_sound=False,download_dir=tmp)))
    subprocess.run([str(root/'Vendor/ffmpeg'),'-nostdin','-v','error','-f','lavfi','-i','color=size=320x180:rate=24:duration=2','-f','lavfi','-i','sine=duration=2','-c:v','libx264','-preset','ultrafast','-g','24','-c:a','aac','-f','hls','-hls_time','1','-hls_playlist_type','vod','test.m3u8'],cwd=tmp,check=True,timeout=15)
    threading.Thread(target=server.serve_forever,daemon=True).start()
    cmd=sys.argv[1:] or [sys.executable,str(root/'Parser/abc.py')]
    p=subprocess.Popen(cmd+['--inline'],env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=None)
    lines=queue.Queue()
    def read():
        for line in p.stdout:
            if line.startswith(b'ABC1 '): lines.put(json.loads(line[5:]))
        lines.put(None)
    threading.Thread(target=read,daemon=True).start()
    def send(**kw):
        p.stdin.write(json.dumps(kw).encode()+b'\n')
        p.stdin.flush()
    try:
        ready=lines.get(timeout=25)
        print(ready,flush=True)
        assert ready['event']=='ready' and ready['folder']==tmp
        send(op='parse',text=f'http://127.0.0.1:{server.server_port}/test.m3u8')
        assert lines.get(timeout=15)['state']=='loading'
        row=lines.get(timeout=30)
        print(row,flush=True)
        assert row['state']=='video' and 'http:' not in str(row)
        send(op='download', id=row['id'],option=0)
        assert lines.get(timeout=10)['state']=='added'
        for _ in range(100):
            mirror=folder/'library-v1.json'
            recs=json.loads(mirror.read_text()) if mirror.exists() else []
            if recs and recs[0]['phase']=='done' and recs[0]['origin']=='history':
                assert Path(recs[0]['path']).is_file()
                assert Path(recs[0]['path']).suffix=='.mp4'
                print('PASS isolated inline parse, select, download, queue, MP4',flush=True)
                break
            time.sleep(.2)
        else:raise AssertionError(recs)
        media = Path(recs[0]['path'])
        content = media.read_bytes()
        send(op='forget', ids=[recs[0]['id']])
        response = lines.get(timeout=10)
        assert response == dict(event='forgot',count=1),response
        assert media.read_bytes()==content
        assert json.loads(mirror.read_text())==[]
        send(op='forget', ids=[recs[0]['id']])
        assert lines.get(timeout=10).get('text')
        send(op='state')
        assert lines.get(timeout=10)['event']=='ready'
        print('PASS forget only selected record, retain original file, reject stale selection')
        p.stdin.close()
        assert p.wait(timeout=12)==0
    finally:
        if p.poll() is None: p.kill()
        server.shutdown()
