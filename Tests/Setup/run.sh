#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
swiftc -swift-version 5 -target arm64-apple-macos14 Sources/Models.swift Sources/Integration.swift Tests/Setup/main.swift -o "$d/verify"
"$d/verify"
