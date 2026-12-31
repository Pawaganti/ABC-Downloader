#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
target="$root/Vendor"
py="${ABC_PYTHON:-python3}"
mkdir -p "$target"
export PYTHONDONTWRITEBYTECODE=1
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc Tests/Extension/Icon.swift -o "$tmp/icon"
mkdir "$tmp/ABC.iconset"
for n in 16 32 128 256 512; do
  "$tmp/icon" "$n" "$tmp/ABC.iconset/icon_${n}x${n}.png" app
  "$tmp/icon" "$((n*2))" "$tmp/ABC.iconset/icon_${n}x${n}@2x.png" app
done
iconutil -c icns "$tmp/ABC.iconset" -o "$tmp/ABC.icns"
export ABC_ICON="$tmp/ABC.icns"
swiftc -swift-version 5 -target arm64-apple-macos14 -O Seal/main.swift -o "$target/ABCSeal"
(cd Parser/pan; go build -p 5 -trimpath -ldflags="-s -w" -o "$target/pan-engine" ./cmd/pan-engine)
for bin in ABCSeal pan-engine; do codesign --force -s - --timestamp=none "$target/$bin"; done
cd Parser
"$py" -m PyInstaller --workpath "$tmp/pywork" --distpath "$tmp/dist" --noconfirm build.spec
codesign --verify --deep --strict "$tmp/dist/ABCParser.app"
if [[ -d "$target/ABCParser.app" ]]; then mv "$target/ABCParser.app" "$tmp/old.app"; fi
mv "$tmp/dist/ABCParser.app" "$target/"
