#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
DIR="${1:-$PWD/build}"
mkdir -p "$DIR"
DIR=$(cd "$DIR";pwd)
tmp=$(mktemp -d "$DIR/.make.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
app="$tmp/ABC下载.app"
contents="$app/Contents"
mkdir -p "$contents"/{MacOS,Resources,Helpers}
if [ ! -f Vendor/yt-dlp ] || [ ! -f Vendor/ffmpeg ] || [ ! -f Vendor/ffprobe ];then ./fetch-tools.sh;fi
shasum -a 256 -c Tools.sha256
if [[ ! -d Vendor/ABCParser.app || ! -x Vendor/pan-engine || ! -x Vendor/ABCSeal ]]; then
  ./Packaging/parser.sh
fi
ditto Vendor/ABCParser.app "$contents/Helpers/ABCParser.app"
cp Vendor/{pan-engine,ABCSeal} "$contents/Helpers/"
cp Info.plist "$contents/"
cp -R Resources/. "$contents/Resources/"
cp -R Extension "$contents/Resources/"
cp Vendor/{yt-dlp,ffmpeg,ffprobe} "$contents/Helpers/"
chmod +x "$contents/Helpers/"{ffmpeg,ffprobe,yt-dlp,pan-engine,ABCSeal}
swiftc -swift-version 5 -target arm64-apple-macos14 -O -whole-module-optimization Sources/*.swift -o "$contents/MacOS/TideFetch" & compiler=$!
swiftc -swift-version 5 -target arm64-apple-macos14 -O Bridge/main.swift Sources/QuickHandoff.swift -o "$contents/Helpers/TideBridge"
swiftc Tests/Extension/Icon.swift -o "$tmp/makeicon"
icon="$tmp/AppIcon.iconset"
mkdir -p "$icon"
for n in 16 32 128 256 512;do
  "$tmp/makeicon" "$n" "$icon/icon_${n}x${n}.png" app
  "$tmp/makeicon" "$((n*2))" "$icon/icon_${n}x${n}@2x.png" app
done
iconutil -c icns "$icon" -o "$contents/Resources/AppIcon.icns"
wait "$compiler"
codesign --force --sign - --timestamp=none --identifier net.tidefetch.bridge "$contents/Helpers/TideBridge"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"
out="$DIR/ABC下载.app"
if [ -e "$out" ];then
 if [ "$(plutil -extract CFBundleIdentifier raw "$out/Contents/Info.plist")" != "net.tidefetch.mac" ];then echo "Unexpected destination, exiting";exit 1;fi
 mv "$out" "$tmp/old.app"
fi
mv "$app" "$out"
echo "$out"
