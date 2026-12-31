#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
swiftc -swift-version 5 -target arm64-apple-macos14 Sources/QuickHandoff.swift Tests/QuickHandoff/main.swift -o "$d/check"
"$d/check" "$d"
swiftc -swift-version 5 -target arm64-apple-macos14 -typecheck Bridge/main.swift Sources/QuickHandoff.swift
