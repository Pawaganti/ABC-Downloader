#!/usr/bin/env python3
"""Run with TOOL_DIR="$PWD/Vendor" python3 Tests/Media/run.py from source root.
TOOL_DIR must contain yt-dlp, ffmpeg, and ffprobe. No external network needed.
"""
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from subprocess import check_output, run
from tempfile import TemporaryDirectory
from threading import Thread, Lock
from urllib.parse import urlsplit
import json, os, re

home = Path(__file__).resolve().parent
src = home.parents[1] / "Sources"
tools = Path(os.getenv("TOOL_DIR", ""))
if not tools.is_absolute():
    raise SystemExit("Set TOOL_DIR to the absolute path of Vendor or the app's Contents/Helpers directory")
yt, ffmpeg, probe = [tools / name for name in ("yt-dlp", "ffmpeg", "ffprobe")]
for item in (yt, ffmpeg, probe):
    if not item.is_file() or not os.access(item, os.X_OK):
        raise SystemExit("Missing executable: " + str(item))

base = [ffmpeg, "-nostdin", "-v", "error", "-hide_banner"]
hits = Counter()
lock = Lock()
allowed = {}

class VideoFixture(BaseHTTPRequestHandler):
    def log_message(self, *args): pass

    def serve(self, body):
        path = urlsplit(self.path).path
        if path not in allowed:
            self.send_error(404)
            return
        with lock:
            hits[path] += 1
        mime, content = allowed[path]
        first, last = 0, len(content)-1
        span = self.headers.get("Range")
        if span:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", span)
            if not match:
                self.send_error(416)
                return
            first = int(match.group(1))
            last = min(last, int(match.group(2) or last))
            if first > last:
                self.send_error(416)
                return
            self.send_response(206)
            self.send_header("Content-Range", "bytes %d-%d/%d" % (first, last, len(content)))
        else:
            self.send_response(200)
        self.send_header("Accept-Ranges","bytes")
        self.send_header("Content-Type",mime)
        self.send_header("Content-Length", str(last-first+1))
        self.end_headers()
        if body:
            try: self.wfile.write(content[first:last+1])
            except (BrokenPipeError, ConnectionResetError): pass

    def do_GET(self): self.serve(True)
    def do_HEAD(self): self.serve(False)

def fixture(work):
    codecs = check_output(base + ["-encoders"], text=True, timeout=15)
    codec = ["-c:v","libx264","-preset","ultrafast","-sc_threshold","0"] if "libx264" in codecs else ["-c:v","h264_videotoolbox","-allow_sw","1"]
    path = work / "sample.mp4"
    run(base + ["-f","lavfi","-i","testsrc2=size=320x180:rate=24:duration=3",
                "-f","lavfi","-i","sine=frequency=440:sample_rate=48000:duration=3"] + codec +
               ["-g","24","-bf","0","-pix_fmt","yuv420p","-c:a","aac","-b:a","80k","-movflags","+faststart",path],
        cwd=work, check=True, timeout=30)
    run(base + ["-i",path,"-map","0:v:0","-map","0:a:0","-c","copy","-f","hls","-hls_time","1",
                "-hls_playlist_type","vod","-hls_segment_filename","clip%02d.ts","media.m3u8"],
        cwd=work, check=True, timeout=30)
    chunks = sorted(work.glob("clip*.ts"))
    assert len(chunks)==3, "HLS segmentation failed"
    allowed["/watch.html"] = ("text/html; charset=utf-8",
        '<!doctype html><html><head><meta charset="utf-8"><title>潮汐视频测试</title></head><body><video controls><source src="/sample.mp4" type="video/mp4"></video></body></html>'.encode())
    allowed["/sample.mp4"] = ("video/mp4",path.read_bytes())
    allowed["/master.m3u8"] = ("application/vnd.apple.mpegurl", b'#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=320x180,CODECS="avc1.42C01E,mp4a.40.2"\nmedia.m3u8\n')
    allowed["/media.m3u8"] = ("application/vnd.apple.mpegurl", (work/"media.m3u8").read_bytes())
    for chunk in chunks:
        allowed["/"+chunk.name] = ("video/mp2t", chunk.read_bytes())
        allowed["/"+chunk.name.replace("clip", "cold")] = ("video/mp2t", chunk.read_bytes())
    playlist = (work/"media.m3u8").read_bytes()
    allowed["/retry.m3u8"] = ("application/vnd.apple.mpegurl", playlist.replace(b"clip", b"cold"))
    allowed["/false-media.m3u8"] = ("application/vnd.apple.mpegurl", playlist.replace(b"clip01.ts", b"expired.ts"))
    allowed["/expired.ts"] = ("video/mp2t", b"\xef\xbb\xbf\n  <!DOCTYPE HTML><html>Please sign in</html>")
    for prefix, mapping in [
        ("fragment.mp4", ["-map", "0:v:0", "-map", "0:a:0"]),
        ("pictures", ["-map", "0:v:0"]),
        ("music", ["-map", "0:a:0"])
    ]:
        run(base + ["-i",path] + mapping + ["-c","copy","-f","hls","-hls_time","1",
             "-hls_playlist_type","vod","-hls_segment_type","fmp4","-hls_fmp4_init_filename",prefix+"-init.mp4",
             "-hls_segment_filename",prefix+"%02d.m4s",prefix+".m3u8"], cwd=work,check=True,timeout=30)
        for part in work.glob(prefix+"*"):
            mime = "application/vnd.apple.mpegurl" if part.suffix == ".m3u8" else "video/mp4"
            allowed["/"+part.name] = mime,part.read_bytes()
    allowed["/separate.m3u8"] = ("application/vnd.apple.mpegurl",
        b'#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="test",DEFAULT=YES,URI="music.m3u8"\n'
        b'#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=320x180,AUDIO="a"\npictures.m3u8\n')
    return path

def decoded_video(path):
    return check_output(base + ["-i",path,"-map","0:v:0","-f","md5","-"], text=True, timeout=30).strip()

def inspect(path, source):
    if path.parent.name != "Page":
        data = path.read_bytes()
        assert data[4:8] == b'ftyp' and 0 < data.find(b'moov') < data.find(b'mdat') and b'moof' not in data, path
    clip = json.loads(check_output([probe,"-v","error","-show_entries","format=duration,format_name:stream=codec_type,codec_name,width,height,nb_frames","-of","json",path],timeout=20))
    streams = clip["streams"]
    codecs = {s["codec_type"]:s["codec_name"] for s in streams}
    video = next(s for s in streams if s["codec_type"]=="video")
    assert codecs == {"video":"h264","audio":"aac"}, clip
    assert video["width"]==320 and video["height"]==180 and int(video["nb_frames"])==72, clip
    assert 2.95 <= float(clip["format"]["duration"]) < 3.25 and "mp4" in clip["format"]["format_name"], clip
    assert decoded_video(path) == decoded_video(source), "Decoded frames changed after transfer"
    samples = check_output(base + ["-i",path,"-map","0:a:0","-ac","1","-ar","48000","-f","s16le","-"], timeout=20)
    assert len(samples) >= 2*48000*2.95 and samples.count(0) < len(samples)*0.75, "Missing or silent audio"
    print("PASS ffprobe + frame checksums + decoded audio", path.name, "H.264 320×180, 72 frames, AAC,",clip["format"]["duration"],"s")

if __name__ == "__main__":
    with TemporaryDirectory(prefix="media fixture ",dir=home) as tmp:
        work=Path(tmp)
        print("Local yt-dlp",check_output([yt,"--ignore-config","--no-plugin-dirs","--version"],cwd=work,text=True,timeout=25).strip(),flush=True)
        print(check_output([ffmpeg,"-version"],cwd=work,text=True,timeout=20).splitlines()[0],flush=True)
        original = fixture(work)
        run(["swiftc","-swift-version","5","-target","arm64-apple-macos14.0","-parse-as-library",src/"PageTransfer.swift",src/"StreamTransfer.swift",home/"MediaTests.swift","-o",work/"run"],cwd=work,check=True)
        server = ThreadingHTTPServer(("127.0.0.1",0),VideoFixture)
        Thread(target=server.serve_forever,daemon=True).start()
        try:
            run([work/"run","http://127.0.0.1:%d/"%server.server_port,work],cwd=work,check=True,timeout=90)
            assert set(allowed).issubset(hits), (hits,set(allowed)-set(hits))
            assert all(hits["/cold%02d.ts" % i] == 1 for i in range(3)), "Remux retries must reuse valid segments"
            print("PASS loopback server received all media requests",dict(hits))
            for folder in ["Page","Stream","Fragmented","Separate","Retry"]:
                files = list((work/folder).glob("*.mp4"))
                assert len(files)==1, files
                inspect(files[0],original)
        finally:
            server.shutdown()
            server.server_close()
