#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p Vendor
tmp=$(mktemp -d "${TMPDIR:-/tmp}/tidefetch.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
get() { curl --proto '=https' --proto-redir '=https' --retry 2 --max-time 180 -fsSL "$1" -o "$2"; }
if ! echo '1f5896e8d8f6a29c97ce1b9831923284cbe852d086a52b9d7286065e5bbed619  Vendor/yt-dlp'| shasum -a 256 -c - 2>/dev/null; then
    get 'https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp_macos' "$tmp/yt-dlp"
    echo "1f5896e8d8f6a29c97ce1b9831923284cbe852d086a52b9d7286065e5bbed619  $tmp/yt-dlp" | shasum -a 256 -c -
    install -m755 "$tmp/yt-dlp" Vendor/yt-dlp
fi
base="https://ffmpeg.martin-riedl.de/download/macos/arm64/1795207104_9.1"
fetchmedia() {
  tool=$1
  get "$base/$tool.zip.sha256" "$tmp/$tool.sha"
  head -c 200 "$tmp/$tool.sha";echo
  hash=$(grep -Eo '[0-9a-fA-F]{64}' "$tmp/$tool.sha"|head -1)
  get "$base/$tool.zip" "$tmp/$tool.zip"
  echo "$hash  $tmp/$tool.zip"|shasum -a 256 -c -
  unzip -p "$tmp/$tool.zip" "$tool" > "$tmp/$tool"
  chmod 755 "$tmp/$tool"
  codesign --verify --strict "$tmp/$tool"
  codesign -dv "$tmp/$tool" 2>&1 | head -20
  install -m755 "$tmp/$tool" "Vendor/$tool"
}
fetchmedia ffmpeg & pid=$!
fetchmedia ffprobe
wait "$pid"
