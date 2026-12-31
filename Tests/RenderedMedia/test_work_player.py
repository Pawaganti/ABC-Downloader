"""Isolated WebKit fixture. Only the temporary test copy uses a loopback
origin, in-memory website store and offscreen window. No production queue.
"""
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit
from tempfile import TemporaryDirectory
from threading import Thread
import subprocess

here = Path(__file__).resolve().parent
source = here.parents[1]/"Sources"

class Site(BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_GET(self):
        url = urlsplit(self.path)
        if url.path not in ("/a1234","/a5678"):
            self.send_error(404)
            return
        if url.query == "navigated":
            self.send_response(302)
            self.send_header("Location","/a5678?direct")
            self.end_headers()
            return
        video = '<video width="640" height="360" preload="none" src="/movie.mp4?sig=a%2Bb%3Dc"></video>'
        if url.query in {"ambiguous","chooseSecond"}:
            video += video.replace("movie.mp4","other.mp4")
        if url.query == "chooseHLS":
            video += video.replace("movie.mp4","list.m3u8")
        if url.query == "delayed":
            video = '<script>setTimeout(()=>document.body.insertAdjacentHTML("beforeend",\'' + video + '\'),500)</script>'
        html = ('<!doctype html><meta charset="utf-8"><title>作品测试</title>'
                '<meta property="og:video" content="/thumbnail.mp4"><body>'
                '<a href="/wrong.m3u8">link</a><audio preload="none" src="/sample.mp3"></audio>' + video).encode()
        self.send_response(200)
        self.send_header("Content-Type","text/html; charset=utf-8")
        self.send_header("Content-Length",str(len(html)))
        self.send_header("Cache-Control","no-store")
        self.end_headers()
        self.wfile.write(html)

with TemporaryDirectory() as folder, ThreadingHTTPServer(("127.0.0.1",0),Site) as site:
    Thread(target=site.serve_forever,daemon=True).start()
    host = "http://127.0.0.1:%d" % site.server_port
    tmp = Path(folder)
    paths = []
    for file in source.glob("*.swift"):
        if file.name == "main.swift": continue
        if file.name not in {"BrowserCapture.swift","RenderedMedia.swift","CaptureSignals.swift"}:
            paths.append(file)
            continue
        text = file.read_text()
        if file.name == "CaptureSignals.swift":
            text = text.replace("https://www.xinpianchang.com",host).replace('"www.xinpianchang.com"', '"127.0.0.1"')
            text = text.replace('"https"', '"http"').replace('(u.port == nil || u.port == 443)', 'u.port == %d' % site.server_port)
        if file.name == "BrowserCapture.swift":
            text = text.replace("let s = CaptureSession()", "let s = CaptureSession(profile: .nonPersistent())")
            text = text.replace("w.makeKeyAndOrderFront(nil)", "w.contentView?.layoutSubtreeIfNeeded()")
            text = text.replace("s.work = work", """s.work = work
        WorkPlayerTest.session = s
        WorkPlayerTest.select = { [weak s] item in
            guard let s else { return }
            s.work?.pick(item, session: s)
        }""")
        if file.name == "RenderedMedia.swift":
            text = text.replace('internal(u.hostname)', 'u.hostname !== "127.0.0.1"')
            text = text.replace("guard publicHTTP(page),", 'guard page.host == "127.0.0.1",')
            text = text.replace("publicHTTP(url)\n", 'url.host == "127.0.0.1"\n')
            text = text.replace('$0.url.scheme == "https"', '$0.url.scheme == "http"')
        copy = tmp/file.name
        copy.write_text(text)
        paths.append(copy)
    run = tmp/"check"
    subprocess.run(["swiftc","-swift-version","5","-target","arm64-apple-macos14","-warnings-as-errors",
                    "-parse-as-library",*paths,here/"WorkPlayerTest.swift","-o",run],check=True)
    subprocess.run([run,host,tmp],timeout=30,check=True)
