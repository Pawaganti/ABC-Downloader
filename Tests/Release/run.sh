#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
swiftc -swift-version 5 -target arm64-apple-macos14 Sources/{Shortcut,Updates,Models}.swift Tests/Release/main.swift -o "$d/test"
"$d/test"
