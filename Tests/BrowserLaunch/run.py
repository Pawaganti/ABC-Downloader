"""Run from a logged-in macOS session with TOOL_DIR pointing to Vendor.
Exercise app launch and delivery with a unique test bundle, no Chrome or real queue.
"""
import importlib.util, shutil, json, plistlib, subprocess, sys, time, uuid
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
sys.dont_write_bytecode = True
here = Path(__file__).resolve().parent
root = here.parents[1]
src = root / "Sources"
spec = importlib.util.spec_from_file_location("fixture",here.parent/"Media/run.py")
fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixture)

def run(*args):
    subprocess.run(args,check=True,timeout=60)

def compile_test(tmp, count):
    bid = "net.tidefetch.fixture." + uuid.uuid4().hex
    contents = tmp / "Receiver.app/Contents"
    for name in ("MacOS", "Helpers"):
        (contents/name).mkdir(parents=True)
    info = dict(CFBundleIdentifier=bid, CFBundlePackageType="APPL", CFBundleExecutable="Receiver",
                CFBundleName="Receiver", LSBackgroundOnly=True, FixtureRequests=count,
                NSAppTransportSecurity={"NSAllowsLocalNetworking":True})
    (contents/"Info.plist").write_bytes(plistlib.dumps(info))
    bridge = (root/"Bridge/main.swift").read_text().replace('"net.tidefetch.mac"', '"'+bid+'"')
    start = bridge.index("    let root = FileManager.default.urls")
    end = bridge.index("    let launchURL",start)
    bridge = bridge[:start]+'    let root = app.deletingLastPathComponent().appendingPathComponent("Library")\n'+bridge[end:]
    (tmp/"main.swift").write_text(bridge)
    host = contents/"Helpers/TideBridge"
    shutil.copy2(fixture.probe, contents/"Helpers/ffprobe")
    swift = ["swiftc","-swift-version","5","-target","arm64-apple-macos14"]
    run(*swift,tmp/"main.swift",src/"QuickHandoff.swift","-o",host)
    files = ["Models","QuickHandoff","Integration","Store","WebFileTransfer","WebStream","StreamTransfer","HTTPTransfer","PageTransfer"]
    run(*swift,*[src/(f+".swift") for f in files],here/"main.swift","-o",contents/"MacOS/Receiver")
    run("codesign","-fs","-","--timestamp=none",contents.parent)
    return host

# The fixture application needs no macOS Documents or Downloads folder access.
with TemporaryDirectory(prefix="TideFetch-QuickTest-") as folder:
    tmp = Path(folder)
    original = fixture.fixture(tmp)
    direct, stream = str(uuid.uuid4())+".mp4", str(uuid.uuid4())
    fixture.allowed["/"+direct] = fixture.allowed["/sample.mp4"]
    fixture.allowed["/"+stream] = fixture.allowed["/master.m3u8"]
    # Two otherwise identical CDN responses: current extension with the page
    # title, then an older extension relying on the local MP4's title tag.
    tagged = tmp/"tagged.mp4"
    run(*fixture.base, "-i", original, "-c", "copy", "-metadata", "title=文件内标题",
        "-movflags", "+faststart", tagged)
    current, legacy = str(uuid.uuid4())+".mp4", str(uuid.uuid4())+".mp4"
    for name in (current, legacy):
        fixture.allowed["/"+name] = ("video/mp4", tagged.read_bytes())
    generic = "https://example.org/"
    xpc = "https://www.xinpianchang.com/"
    # A title is a Unicode stem supplied by Chrome. Keep the two legacy
    # title-less cases to check backwards compatibility in the same session.
    cases = [
        (direct, "示例集团2025年大事记", "示例集团2025年大事记 [320×180].mp4", generic),
        (stream, "分片作品 & 花絮 + 2.0", "分片作品 & 花絮 + 2.0 [320×180].mp4", generic),
        (current, "示例集团2025年大事记-宣传片:企业形象视频-新片场", "示例集团2025年大事记-宣传片_企业形象视频-新片场 [320×180].mp4", xpc),
        (legacy, "", "文件内标题 [320×180].mp4", generic),
        ("sample.mp4", "", "sample.mp4", generic),
        ("master.m3u8", "", None, generic),
    ]
    # A burst of opaque URLs, two real resolutions, no embedded title.
    # Use generated media and unique fake work titles, never user files.
    batch = []
    for qty, frame, label in [(13, '3840x2160', '4K'), (7, '1920x1080', '1080p')]:
        rendered = tmp / (label + '.mp4')
        run(*fixture.base, "-f", "lavfi", "-i", "color=s=" + frame + ":d=0.15",
            "-c:v", "libx264", "-threads", "2", "-preset", "ultrafast", rendered)
        for i in range(qty):
            path = str(uuid.uuid4())+".mp4"
            title = f"样片 {len(batch)+1} & 花絮-宣传片:企业形象视频-新片场"
            fixture.allowed["/"+path] = ("video/mp4",rendered.read_bytes())
            batch.append((path, title, title.replace(":", "_") + " ["+label+"].mp4", xpc))
    cases.extend(batch)
    shutil.copy2(fixture.ffmpeg, tmp / "ffmpeg")
    host = compile_test(tmp, len(cases))
    server = fixture.ThreadingHTTPServer(("127.0.0.1",0),fixture.VideoFixture)
    Thread(target=server.serve_forever,daemon=True).start()
    try:
        for i, (name, title, _, origin) in enumerate(cases):
            mime = fixture.allowed["/"+name][0] if name == stream else ""
            page = origin + ("a10000001" if origin == xpc else "watch?private=ignored")
            run("node",here/"send.cjs",host,f"http://127.0.0.1:{server.server_port}/{name}?v=demo%2B1", title, mime, page)
            if i >= len(cases) - len(batch) and i < len(cases)-1:
                continue
            deadline = time.monotonic()+30
            result = tmp/"outcome"
            while time.monotonic() < deadline and not result.exists():
                if i+1 < len(cases) and len(list((tmp/"Downloads").glob("*.mp4"))) > i: break
                time.sleep(0.1)
            if result.exists(): assert result.read_text()=="ok",result.read_text()
        assert result.read_text()=="ok"
        jobs = json.loads((tmp/"Library/Queue.json").read_text())["jobs"]
        assert len(jobs)==len(cases) and all(j["browserMedia"] for j in jobs)
        files = list((tmp/"Downloads").glob("*.mp4"))
        assert len(files)==len(cases)
        assert {j["name"] for j in jobs} == {f.name for f in files}, jobs
        for i, (name, _, filename, origin) in enumerate(cases):
            job = next(j for j in jobs if j["url"].endswith("/"+name+"?v=demo%2B1"))
            assert job["source"] == origin, job["source"]
            if filename: assert job["name"]==filename, (filename,job["name"])
            if name.endswith(".mp4"): assert (tmp/"Downloads"/filename).read_bytes()==fixture.allowed["/"+name][1]
            print("PASS", "warm delivery" if i else "cold launch", job["name"])
        assert all(job.get('browserTitle') for job in jobs if job['source'] == xpc)
        for f in files:
            if not f.name.startswith("样片 "): fixture.inspect(f,original)
        print("PASS 20 concurrent selections (13 x 4K, 7 x 1080p), exact titles, bytes and queue")
        print("PASS titled and legacy media, metadata fallback, HLS remux, one activation each, no confirmation")
    finally:
        server.shutdown()
        server.server_close()
