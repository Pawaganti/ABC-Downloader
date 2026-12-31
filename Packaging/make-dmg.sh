#!/bin/bash
# Build with dmgbuild available on PATH, and pass the folder with the compiled .app.
set -euo pipefail
stage=$(cd "$1";pwd)
cd "$(dirname "$0")/.."
codesign --verify --deep --strict "$stage/ABC下载.app"
diff -rq Extension "$stage/ABC下载.app/Contents/Resources/Extension"
swift Packaging/DMGBackground.swift "$stage/installer"
python3 Packaging/guide.py "$stage/安装说明.html"
ditto Extension "$stage/浏览器扩展"
dmgbuild -s Packaging/dmg.py -D "stage=$stage" "ABC下载 1.5.2" "$stage/ABC下载-1.5.2-AppleSilicon.dmg"
hdiutil verify "$stage/ABC下载-1.5.2-AppleSilicon.dmg"
