#!/usr/bin/python3
"""Exercise the narrow CLI contract without running or fetching yt-dlp."""
import sys, os, pathlib, json, time
args = sys.argv[1:]
assert "--ignore-config" in args
assert "--no-cookies" in args and "--no-cookies-from-browser" in args
assert "--no-playlist" in args and "--no-plugin-dirs" in args
assert not any("secret" in value for value in args)
assert args[-2] == "--"
assert args[args.index("--output")+1] == "capture.%(ext)s"
assert "1080" in args[args.index("--format")+1]
assert args[args.index("--concurrent-fragments")+1] == "7"
assert args[args.index("--limit-rate")+1] == "1234567"
name = args[-1].split("/")[-1]
if name == "error":
    print("ERROR: Unsupported URL")
    sys.exit(1)
print('TIDE_TITLE:'+json.dumps("../../example:城市 🎵"),flush=True)
print("TIDE_BYTES:5|10|NA|downloading",file=sys.stderr,flush=True)
if name == "wait": time.sleep(20)
output = pathlib.Path("capture.mp4")
if name == "outside": output = pathlib.Path("../capture.mp4")
if name == "link":
    pathlib.Path("../other.mp4").write_bytes(b"1234567890")
    output.symlink_to("../other.mp4")
elif name == "unsafe":
    output = pathlib.Path("capture.app")
    output.write_bytes(b"1234567890")
else: output.write_bytes(b"1234567890")
print("TIDE_BYTES:10|10|NA|finished",flush=True)
print("TIDE_FINAL:"+json.dumps(str(output) if name == "relative" else str(output.absolute())))
