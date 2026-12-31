#!/usr/bin/env python3
"""Offline HLS and adapter integration tests. Requires Swift + Python 3."""
import os, subprocess, tempfile, threading, time, pathlib, urllib.parse, socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from collections import Counter
home = pathlib.Path(__file__).resolve().parent
hits = Counter()
gate = threading.Lock()
payload = b"".join(bytes([i]) * 32768 for i in range(1, 17))

class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args): pass

    def do_GET(self):
        name = self.path.split("?")[0]
        with gate:
            hits[name] += 1
            visit = hits[name]
        if self.headers.get("X-Test") != "yes": self.send_error(403); return
        kind = "application/vnd.apple.mpegurl"
        status = 200
        extra = {}
        if name == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/hls/master.m3u8")
            self.end_headers()
            return
        elif name == "/hls/master.m3u8":
            body = '#EXTM3U\r\n#EXT-X-STREAM-INF:BANDWIDTH=1000000,CODECS="avc1,mp4a",RESOLUTION=854x480\r\nlow.m3u8\r\n#EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1920x1080\nhigh.m3u8\n'
        elif name == "/hls/low.m3u8": body = "#EXTM3U\n#EXTINF:4,\nlow.ts\n#EXT-X-ENDLIST\n"
        elif name == "/hls/low.ts": body = b"low-quality"; kind = "video/mp2t"
        elif name == "/hls/high.m3u8":
            body = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:6\n" + "".join("#EXTINF:3.5,test\nchunk%d.ts?x=test+val\n" % i for i in range(16)) + "#EXT-X-ENDLIST\n"
        elif name.startswith("/hls/chunk"):
            index = int(name.split("chunk")[1].split(".")[0])
            if name == "/hls/chunk7.ts" and visit == 1: self.send_error(503); return
            body = payload[32768*index:32768*(index+1)]; kind = "video/mp2t"
            time.sleep((4 - index%4)*0.018)
        elif name == "/params.m3u8":
            body = '#EXTM3U\n#EXT-X-DEFINE:QUERYPARAM="a"\n#EXT-X-DEFINE:NAME="child",VALUE="parts"\n#EXT-X-STREAM-INF:BANDWIDTH=5\n{$child}.m3u8\n'
        elif name == "/parts.m3u8":
            body = '#EXTM3U\n#EXT-X-DEFINE:IMPORT="a"\n#EXTINF:2,\n/hls/{$a}.ts\n#EXT-X-ENDLIST\n'
        elif name == "/bytes.m3u8":
            body = '#EXTM3U\n#EXT-X-MAP:URI="source.mp4",BYTERANGE="4@0"\n#EXTINF:2,\n#EXT-X-BYTERANGE:6@4\nsource.mp4\n#EXTINF:2,\n#EXT-X-BYTERANGE:10\nsource.mp4\n#EXT-X-ENDLIST\n'
        elif name == "/source.mp4":
            first, last = map(int, self.headers["Range"].split("=")[1].split("-"))
            body = b"abcdefghijklmnopqrst"[first:last+1]; kind = "video/mp4"
            status = 206; extra["Content-Range"] = "bytes %s-%s/20"%(first,last)
        elif name == "/encrypted.m3u8":
            body = '#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="no.key"\n#EXTINF:3,\nno.ts\n'
        elif name == "/bad.m3u8": body = '#EXTM3U\n#EXTINF:1,\nfile:///tmp/secrets\n'
        elif name == "/invalid.m3u8": body = '<HTML>not media</HTML>'
        elif name == "/fake.m3u8": body = '#EXTM3U\n#EXTINF:1,\nexpired.ts\n'
        elif name == "/expired.ts": body = b"<html>login</html>"; kind = "text/html"
        elif name == "/live.m3u8": body = '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:8\n#EXTINF:3,\nhls/low.ts\n'
        elif name == "/audio/master.m3u8":
            body = '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="English",URI="en.m3u8"\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="中文",DEFAULT=YES,URI="zh.m3u8"\n#EXT-X-STREAM-INF:BANDWIDTH=123456,AUDIO="a"\nvideo.m3u8\n'
        elif name.startswith("/audio/") and name.endswith(".m3u8"):
            stream = name[7:-5]
            body = '#EXTM3U\n#EXT-X-MAP:URI="'+stream+'.mp4"\n#EXTINF:1,\n'+stream+'.m4s\n#EXT-X-ENDLIST\n'
        elif name.startswith("/audio/") and name.endswith((".mp4",".m4s")):
            kind = "video/mp4"
            body = (pathlib.Path(self.server.folder) / name[7:]).read_bytes()
        else: self.send_error(404); return
        if isinstance(body, str): body = body.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length",str(len(body)))
        for k,v in extra.items(): self.send_header(k,v)
        self.end_headers()
        try: self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError): pass

with tempfile.TemporaryDirectory(dir=home) as folder:
    server = ThreadingHTTPServer(("127.0.0.1",0),Handler)
    server.folder = folder
    threading.Thread(target=server.serve_forever,daemon=True).start()
    os.chdir(folder)
    command = ["swiftc","-swift-version","5","-target","arm64-apple-macos14.0","-parse-as-library",str(home/"../../Sources/StreamTransfer.swift"),str(home/"HLSTest.swift"),"-o","./run"]
    subprocess.run(command,check=True)
    subprocess.run(["./run","http://127.0.0.1:%s/"%server.server_port, folder],check=True,timeout=35)
    assert hits["/hls/chunk7.ts"] >= 2 and any(hits["/hls/chunk%d.ts"%i] == 1 for i in range(3)), hits
    assert not hits["/no.key"] and not hits["/no.ts"]
    print("PASS request counts confirm segment resume and retry")
    server.shutdown()

with tempfile.TemporaryDirectory(dir=home) as folder:
    os.chdir(folder)
    tool = pathlib.Path(folder) / "yt-dlp"
    tool.write_bytes((home / "FakeTool.py").read_bytes())
    tool.chmod(0o700)
    subprocess.run(["swiftc","-swift-version","5","-target","arm64-apple-macos14.0","-parse-as-library",str(home/"../../Sources/PageTransfer.swift"),str(home/"PageTest.swift"),"-o","./page"],check=True)
    subprocess.run(["./page",str(tool),folder],check=True,timeout=10)
