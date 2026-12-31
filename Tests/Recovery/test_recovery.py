"""Two origins on loopback, no website or account access. Compile fixture-only
copies with local origins, short intervals and foreground visibility emulated.
The app keeps the real host/HTTPS checks and the production time intervals.
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from urllib.parse import urlsplit
from collections import Counter
import subprocess

here = Path(__file__).resolve().parent
src = here.parent.parent / 'Sources'
visits = Counter()
class Site(BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        page = urlsplit(self.path)
        if page.path == '/iframe/xpcLogin':
            text = '<div>正在登录</div>' if page.query != 'idle' else '<div>请扫码</div>'
        elif page.path == '/a1234':
            key = page.query
            visits[key] += 1
            if visits[key] > 1 and key == 'auto':
                text = """<button>退出登录</button><script>
                setTimeout(() => {
                  const v = document.createElement('video');
                  v.width=640; v.height=360; v.preload='none';
                  v.src='https://media.example.com/late.mp4';
                  document.body.appendChild(v);
                  v.dispatchEvent(new Event('loadedmetadata'));
                }, 1400);
                </script>"""
            else:
                text = '<button>登录</button><iframe src="%s/iframe/xpcLogin?%s"></iframe>'%(auth,key)
                if key == 'normal':
                    text += """<script>setTimeout(()=>document.body.innerHTML='<button>退出登录</button>',300)</script>"""
        else:
            self.send_error(404); return
        data = ('<!doctype html><meta charset="utf-8"><title>Test</title><body>'+text+'</body>').encode()
        self.send_response(200)
        self.send_header("Content-Type","text/html; charset=UTF-8")
        self.send_header("Cache-Control","no-store")
        self.send_header("Content-Security-Policy","media-src 'none'")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

with TemporaryDirectory() as tmp, ThreadingHTTPServer(('127.0.0.1',0),Site) as works, ThreadingHTTPServer(('127.0.0.1',0),Site) as signin:
    host='http://127.0.0.1:%d'%works.server_port
    auth='http://127.0.0.1:%d'%signin.server_port
    for server in [works,signin]:
        Thread(target=server.serve_forever,daemon=True).start()
    paths=[]
    for file in src.glob("*.swift"):
        if file.name=='main.swift': continue
        if file.name not in ['BrowserCapture.swift','CaptureSignals.swift','PlayerEvents.swift','RenderedMedia.swift']:
            paths.append(str(file));continue
        s=file.read_text()
        if file.name=='CaptureSignals.swift':
            s=s.replace('https://www.xinpianchang.com',host).replace('https://passport.xinpianchang.com',auth)
            s=s.replace('"www.xinpianchang.com"','"127.0.0.1"').replace('"passport.xinpianchang.com"','"127.0.0.1"')
            s=s.replace('"https"', '"http"').replace('[0, 443]',str([works.server_port, signin.server_port]))
            s=s.replace('(u.port == nil || u.port == 443)','true')
            s=s.replace('document.hidden','false').replace('>= 18000','>= 1500').replace('>= 12000','>= 600').replace('check, 850','check, 150')
        elif file.name=='PlayerEvents.swift':
            s=s.replace('document.hidden','false')
        elif file.name=='RenderedMedia.swift':
            s=s.replace('guard publicHTTP(page),','guard page.host == "127.0.0.1",')
        else:
            s=s.replace('web.window?.isKeyWindow == true','true')
        dest=Path(tmp,file.name)
        dest.write_text(s)
        paths.append(str(dest))
    check=Path(tmp,'test')
    subprocess.run(['swiftc','-swift-version','5','-target','arm64-apple-macos14','-warnings-as-errors','-parse-as-library',*paths,here/'Recovery.swift','-o',check],check=True)
    subprocess.run([check,host],check=True,timeout=38)
    assert visits == Counter(auto=2,cancel=1,idle=1,normal=1,once=2,edit=1), visits
    print("PASS loopback request counts",dict(visits))
