#!/usr/bin/env python3
"""Private in-memory WebKit store. Loopback endpoints only. No real accounts."""
import time, tempfile, subprocess, threading
from urllib.parse import urlsplit
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

home=Path(__file__).resolve().parent
class Fixture(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_GET(self):
        endpoint = urlsplit(self.path).path.strip("/")
        markers = self.headers.get("Cookie","")
        print("request",endpoint,"test session active" if "test_ordinary=active" in markers else "no test session",flush=True)
        code=200
        mime="video/mp4"
        content=b"-"*65536
        extra=[]
        if self.server is media:
            # Same host and distinct ports model a same-site CDN on another
            # origin. Only the origin of the page is allowed in Referer.
            values = self.headers.get_all("Referer", [])
            correct = values == [source_origin]
            signed = "test_strict=active" in markers
            checks.append((endpoint, correct, signed))
            print("CDN origin-only Referer:", "PASS" if correct else ("MISSING" if not values else "WRONG"),flush=True)
            if endpoint != "asset.mp4" or not correct or not signed:
                code = 403
        elif endpoint=="session":
            content=b"<!doctype html><title>Local session</title>Ready"
            mime="text/html"
            extra=[("Set-Cookie","test_strict=active; HttpOnly; Path=/; SameSite=Strict"),
                   ("Set-Cookie","test_ordinary=active; HttpOnly; Path=/")]
        elif endpoint=="redirect":
            code=302; extra=[("Location","/ordinary")]; content=b""
        elif endpoint in ("status-401", "status-403", "status-410"):
            code=int(endpoint[-3:])
            mime="text/html"
            content=b"<!doctype html><title>Unavailable</title>"
        elif endpoint=="html" or (endpoint=="protected" and "test_strict=active" not in markers) or (endpoint=="ordinary" and "test_ordinary=active" not in markers):
            mime="text/html"
            content=b"<!doctype html><title>Sign in</title>"
        elif endpoint=="js":
            mime="application/javascript";content=b"window.location='/session';"
        elif endpoint=="fake":
            mime="application/octet-stream";content=b"\n <HTML>Please log in</HTML>"
        elif endpoint=="live":
            mime="application/vnd.apple.mpegurl";content=b"#EXTM3U\n#EXTINF:1,\n/public\n"
        elif endpoint=="slow": content=b"-"*(1024*1024*2)
        elif endpoint not in ("protected","ordinary","public"): code=404
        if mime in ("video/mp4","application/octet-stream"): extra.append(("Content-Disposition",'attachment; filename="direct.mp4"'))
        self.send_response(code)
        self.send_header("Cache-Control","no-store")
        self.send_header("Content-Length",str(len(content)))
        self.send_header("Content-Type",mime)
        for k,v in extra:self.send_header(k,v)
        self.end_headers()
        try:
            if endpoint=="slow":
                for i in range(0,len(content),16384):
                    self.wfile.write(content[i:i+16384])
                    time.sleep(.025)
            else: self.wfile.write(content)
        except (BrokenPipeError,ConnectionResetError):pass

with tempfile.TemporaryDirectory(dir=home) as tmp:
    executable = Path(tmp)/"web-test"
    subprocess.run(["swiftc","-swift-version","5","-target","arm64-apple-macos14.0","-parse-as-library",home/"../../Sources/WebFileTransfer.swift",home/"WebFileTests.swift","-o",executable],check=True)
    service=ThreadingHTTPServer(("127.0.0.1",0),Fixture)
    media=ThreadingHTTPServer(("127.0.0.1",0),Fixture)
    source_origin="http://127.0.0.1:%d/"%service.server_port
    media_origin="http://127.0.0.1:%d/"%media.server_port
    assert source_origin != media_origin
    checks=[]
    for server in (service,media):
        threading.Thread(target=server.serve_forever,daemon=True).start()
    try:
        result=subprocess.run([executable,source_origin,tmp,media_origin],cwd=tmp,timeout=45)
        if result.returncode: raise SystemExit(result.returncode)
        assert checks == [("asset.mp4",True,True)]*2, checks
        print("PASS current view and retry both sent the real page origin + '/' without path, query or fragment")
        successful={"after-login","default-cookie","safe-redirect","public",
                    "reopened-session","reopened-strict","media-open","media-closed"}
        for path in Path(tmp).iterdir():
            if path.is_dir() and path.name not in successful:
                assert not list(path.iterdir()),"unexpected partial file in "+path.name
        print("PASS no residual files from rejected or cancelled transfers")
    finally:
        for server in (service,media):
            server.shutdown()
            server.server_close()
