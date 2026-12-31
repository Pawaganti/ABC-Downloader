#!/usr/bin/env python3
"""Run isolated Store tests. Only loopback fixtures and a temporary job library."""
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from pathlib import Path
from collections import Counter
from urllib.parse import quote
from tempfile import TemporaryDirectory
from subprocess import run
from threading import Thread, Lock, Event
import time, os, re

home = Path(__file__).resolve().parent
payload = bytes(range(256)) * 16384
# Each 4 KiB block is different so a swapped range cannot pass validation.
media = b"".join(bytes([i])*4096 for i in range(256))
media = len(media).to_bytes(4, "big") + b"ftypisom" + media[12:]
media_cases = {"web-capture-1.mp4":1, "web-capture-4.mp4":4, "one-click.mp4":4}
media_requests = {name:[] for name in media_cases}
media_gate = {name:Event() for name in media_cases}
media_active, media_peak = Counter(), Counter()
counter = Counter()
ranges = []
lock = Lock()

class Fixture(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args): pass
    def do_GET(self):
        name = self.path.strip("/")
        with lock:
            counter[name] += 1
        mime = "application/octet-stream"
        file = ""
        if name in media_cases:
            # A signed media URL on a different origin from the work page.
            valid_referrer = self.headers.get_all("Referer", []) == [source_origin]
            span = self.headers.get("Range")
            with lock: media_requests[name].append((span,valid_referrer))
            if not valid_referrer or not span:
                self.send_error(403)
                return
            if span != "bytes=0-0":
                # Keep responses overlapping long enough to verify actual
                # simultaneous requests rather than just the number of slices.
                with lock:
                    media_active[name] += 1
                    media_peak[name] = max(media_peak[name],media_active[name])
                    if media_active[name] == media_cases[name]: media_gate[name].set()
                media_gate[name].wait(1.25)
                with lock: media_active[name] -= 1
            file = name
            data = media
        elif name.startswith("asset"):
            file = "花束素材.zip"
            mime = "application/zip"
            data = ("package-"+name).encode() * 2048
        elif name == "report":
            file = "summary.dat"
            mime = "application/pdf"
            data = b"Report"
        elif name == "weekly.dat": data = b"weekly"
        elif name == "custom": data = b"custom"
        elif name.startswith("large"):
            file = name+".bin"
            data = payload
        elif name == "login.mp4":
            data = b"<!DOCTYPE html><html>Log in</html>"
            mime = "text/html"
        elif name == "resolved-work.mp4":
            data = media
            mime = "video/mp4"
        elif re.fullmatch(r"[0-9a-f-]{36}(?:\.mp4)?", name):
            # CDN addresses and server-assigned filenames contain no useful title.
            data = media
            mime = "video/mp4"
            file = "41752ebd-1e76-5f0b-82a7-91ff1d5d0716.mp4"
        elif name == "no-extension":
            data = media
            mime = "video/mp4"
            file = "untrusted.command"
        elif name in ("movie.m3u8","stream","detected","signed","resolved-playlist",
                      "title.m3u8","title-playlist","title-sniff"):
            data = b'#EXTM3U\n#EXT-X-MAP:URI="header.mp4"\n#EXTINF:1,\nchunk1.m4s\n#EXTINF:1,\nchunk2.m4s\n#EXT-X-ENDLIST\n'
            mime = "application/vnd.apple.mpegurl"
        elif name.startswith("chunk") or name == "header.mp4":
            data = name.encode()
            mime = "video/mp4"
        elif name == "retry" and counter[name] > 1:
            data = b"retry-ok"
        else:
            self.send_error(404)
            return
        total = len(data)
        r = self.headers.get("Range")
        if r:
            first,final = map(int, re.fullmatch("bytes=(\\d+)-(\\d+)",r).groups())
            assert 0 <= first <= final < total, r
            if name.startswith("large"):
                with lock: ranges.append((name,first,final))
            self.send_response(206)
            self.send_header("Content-Range", "bytes %d-%d/%d" % (first,final,total))
            data = data[first:final+1]
        else:
            self.send_response(200)
        self.send_header("ETag",'"fixture-'+name+'"')
        self.send_header("Content-Type",mime)
        self.send_header("Content-Length", str(len(data)))
        if file: self.send_header("Content-Disposition","attachment; filename*=UTF-8''"+quote(file))
        self.end_headers()
        try:
            for i in range(0,len(data),16384):
                self.wfile.write(data[i:i+16384])
                if name.startswith("large") and len(data)>1: time.sleep(0.012)
        except (BrokenPipeError,ConnectionResetError): pass

with TemporaryDirectory(dir=home) as temp:
    root = Path(temp)
    sources = [home/"../../Sources"/(file+".swift") for file in ("Models","Integration","Store","QuickHandoff","WebFileTransfer","WebStream","HTTPTransfer","StreamTransfer","PageTransfer")]
    run(["swiftc","-swift-version","5","-target","arm64-apple-macos14.0","-parse-as-library",*sources,home/"StoreTests.swift","-o",root/"run"],check=True)
    stub = root/"yt-dlp"
    stub.write_text("""#!/bin/sh
printf '%s\\n' 'TIDE_TITLE:"Sample Movie"' 'TIDE_BYTES:3|6|NA|downloading'
printf 'WebVid' > capture.webm
printf '%s\\n' 'TIDE_BYTES:6|6|NA|finished' 'TIDE_FINAL:"capture.webm"'
""")
    stub.chmod(0o700)
    service = ThreadingHTTPServer(("127.0.0.1",0),Fixture)
    site = ThreadingHTTPServer(("127.0.0.1",0),Fixture)
    source_origin = "http://127.0.0.1:%d/"%site.server_port
    assert site.server_port != service.server_port
    for server in (service,site):
        Thread(target=server.serve_forever,daemon=True).start()
    try:
        source = source_origin + "work?item=721&from=mock%2Fprivate#unshared"
        result = run([root/"run","http://127.0.0.1:%d/"%service.server_port,root,source],cwd=root,timeout=50)
        if result.returncode: raise SystemExit(result.returncode)
        assert counter["resolved-work.mp4"] and counter["resolved-playlist"], counter
        assert not counter["wrong-work.mp4"] and not counter["cancelled-work.mp4"], counter
        print("PASS wrong work and cancelled capture never fetch a media URL")
        # One probe plus one body transfer, exactly like the successful baseline.
        assert counter['assetXYZ']==counter['asset1']==2, counter
        print("PASS changing the save directory did not start a second download")
        for key in ["large","largeA"]:
            assert any(n==key and first % (len(payload)//4) > 0 for n,first,end in ranges), (key,ranges)
        print("PASS resumed HTTP ranges start at checkpoint offsets")
        for name,expected in media_cases.items():
            requests = media_requests[name]
            assert requests and requests[0] == ("bytes=0-0",True), requests
            assert all(span and valid for span,valid in requests), requests
            parts = sorted(tuple(map(int,span[6:].split("-"))) for span,_ in requests[1:])
            assert len(parts)==expected and media_peak[name]==expected, (parts, media_peak)
            assert parts[0][0]==0 and parts[-1][1]==len(media)-1, parts
            assert all(a[1]+1==b[0] for a,b in zip(parts,parts[1:])), parts
            print("PASS",name,"HTTP probe and",len(parts),"concurrent non-overlapping ranges with origin-only Referer")
    finally:
        for server in (service,site):
            server.shutdown()
            server.server_close()
