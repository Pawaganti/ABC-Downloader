#!/usr/bin/env python3
"""Local WebKit HLS regression. Run python3 Tests/WebHLS/run.py."""
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from subprocess import check_output, run
from tempfile import TemporaryDirectory
from threading import Thread, Lock
from urllib.parse import urlsplit
import json
import os

home = Path(__file__).resolve().parent
source = home.parents[1] / "Sources"
tools = Path(os.environ.get("TOOL_DIR", home.parents[1] / "Vendor")).resolve()
ffmpeg, ffprobe = tools / "ffmpeg", tools / "ffprobe"
ledger, lock = [], Lock()
files = {}

def generate(work):
    # List the lower-quality stream first. Both are real H.264/AAC VODs.
    master = ["#EXTM3U", "#EXT-X-VERSION:3"]
    for name, width, height, rate in (("low",160,90,240000), ("high",320,180,880000)):
        folder = work / name
        folder.mkdir()
        run([ffmpeg, "-nostdin", "-loglevel", "error", "-f","lavfi","-i",
             f"testsrc2=size={width}x{height}:rate=24:duration=3", "-f","lavfi","-i",
             "sine=frequency=640:sample_rate=48000:duration=3", "-c:v","libx264","-preset","ultrafast",
             "-g","24","-sc_threshold","0","-bf","0","-pix_fmt","yuv420p",
             "-c:a","aac","-b:a","80k","-f","hls","-hls_time","1","-hls_playlist_type","vod",
             "-hls_segment_filename","clip%02d.ts","media.m3u8"],cwd=folder,timeout=20,check=True)
        master.extend([f"#EXT-X-STREAM-INF:BANDWIDTH={rate},RESOLUTION={width}x{height}", f"{name}/media.m3u8"])
        assert len(list(folder.glob("*.ts"))) == 3
        for file in folder.iterdir():
            files[f"/stream/{name}/{file.name}"] = file.read_bytes()
    files["/stream/master.m3u8"] = ("\n".join(master)+"\n").encode()

class Fixture(BaseHTTPRequestHandler):
    def log_message(self,*args): pass

    def do_GET(self):
        path = urlsplit(self.path).path
        extra, status = [], 200
        if self.server is site and path == "/work":
            mime = "text/html; charset=utf-8"
            body = ('<!doctype html><title>Local fixture</title>'
                    f'<a id="stream" href="{media_origin}stream/master.m3u8">Stream</a>').encode()
            extra.append(("Set-Cookie","hls_fixture=active; Path=/; HttpOnly; SameSite=Strict"))
        elif self.server is media and path in files:
            signed = "hls_fixture=active" in self.headers.get("Cookie","")
            correct = self.headers.get_all("Referer",[]) == [site_origin]
            status = 401 if not signed else (403 if not correct else 200)
            with lock: ledger.append((path,status))
            mime = "video/mp2t" if path.endswith(".ts") else "application/vnd.apple.mpegurl"
            body = files[path] if status == 200 else b"session or page origin missing"
            if status != 200:
                mime = "text/plain"
                print("FAIL",path,status,"signed",signed,"origin matches",correct,flush=True)
        else:
            self.send_error(404)
            return
        self.send_response(status)
        self.send_header("Content-Type",mime)
        self.send_header("Cache-Control","no-store")
        self.send_header("Content-Length",str(len(body)))
        for key,value in extra: self.send_header(key,value)
        self.end_headers()
        self.wfile.write(body)

def inspect(folder):
    products = list(folder.glob("*.mp4"))
    assert len(products) == 1, products
    data = json.loads(check_output([ffprobe,"-v","error","-show_entries",
            "format=duration,format_name:stream=codec_name,codec_type,duration,width,height,nb_frames",
            "-of","json",products[0]],timeout=15))
    tracks = {s["codec_type"]:s for s in data["streams"]}
    video, audio = tracks["video"], tracks["audio"]
    assert "mp4" in data["format"]["format_name"] and len(data["streams"]) == 2, data
    assert (video["codec_name"], video["width"], video["height"], int(video["nb_frames"])) == ("h264",320,180,72), data
    assert audio["codec_name"] == "aac", data
    durations = [float(item["duration"]) for item in (video,audio,data["format"])]
    assert all(2.95 <= d <= 3.10 for d in durations) and max(durations)-min(durations)<0.10, data
    print("PASS ffprobe MP4 H.264 320x180 / AAC, 72 frames. Durations (video, audio, file)", durations)

with TemporaryDirectory(prefix="web-hls ",dir=home) as tmp:
    work = Path(tmp)
    sources = [source/f"{name}.swift" for name in ("StreamTransfer","WebFileTransfer","WebStream")]
    run(["swiftc","-swift-version","5","-target","arm64-apple-macos14.0","-parse-as-library",
         *sources,home/"WebHLSTests.swift","-o",work/"check"],cwd=work,check=True)
    generate(work)
    with ThreadingHTTPServer(("127.0.0.1",0),Fixture) as site, ThreadingHTTPServer(("127.0.0.1",0),Fixture) as media:
        site_origin = f"http://127.0.0.1:{site.server_port}/"
        media_origin = f"http://127.0.0.1:{media.server_port}/"
        for server in (site,media): Thread(target=server.serve_forever,daemon=True).start()
        try:
            page = site_origin+"work?item=721&from=test%2Fpage#fixture"
            run([work/"check",page,work/"output",ffmpeg],cwd=work,timeout=55,check=True)
        finally:
            site.shutdown()
            media.shutdown()
    paths = Counter(path for path,status in ledger if status==200)
    expected = {path for path in files if "/low/" not in path}
    assert set(paths) == expected and all(code==200 for _,code in ledger), ledger
    print("PASS signed-in session and origin verified for master, selected variant and all TS segments",dict(paths))
    inspect(work/"output")
