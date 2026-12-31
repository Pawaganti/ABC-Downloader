#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
d="$(mktemp -d Tests/SignIn/temp.XXXXXX)"
trap 'rm -rf "$d"' EXIT
swiftc -swift-version 5 -target arm64-apple-macos14 -parse-as-library \
  $(find Sources -name '*.swift' ! -name main.swift) Tests/SignIn/SignInTest.swift -o "$d/check"
python3 Tests/SignIn/fixture.py "$d/check"
