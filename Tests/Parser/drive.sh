#!/bin/bash
# Match the layout of Contents/Helpers in each Go test directory.
# A one-run key replaces only the Keychain lookup in the temporary test build.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export ABC_TEST_ROOT="$tmp"
umask 077
python3 - <<'PY'
from pathlib import Path
import os
root = Path(os.environ['ABC_TEST_ROOT'])
(root / 'test.key').write_bytes(os.urandom(32))
swift = Path('Seal/main.swift').read_text()
first = swift.index('func secret(create: Bool)')
end = swift.index('func transform(', first)
swift = swift[:first] + '''func secret(create: Bool) throws -> SymmetricKey {
    guard let root = ProcessInfo.processInfo.environment["ABC_TEST_ROOT"] else { throw SealError.unavailable }
    let file = URL(fileURLWithPath: root).appendingPathComponent("test.key")
    let bytes = try Data(contentsOf: file)
    guard bytes.count == 32 else { throw SealError.unavailable }
    return SymmetricKey(data: bytes)
}
''' + swift[end:]
assert 'SecItem' not in swift
(root / 'main.swift').write_text(swift)
PY
swiftc -D TEST_SEAL Seal/main.swift -o "$tmp/testSeal"
"$tmp/testSeal"
swiftc "$tmp/main.swift" -o "$tmp/ABCSeal"
cat > "$tmp/run" <<'WRAPPER'
#!/bin/bash
set -euo pipefail
ln -s "$ABC_TEST_ROOT/ABCSeal" "$(dirname "$1")/ABCSeal"
exec "$@"
WRAPPER
chmod 700 "$tmp/run"
cd Parser/pan
go test -count=1 -timeout 100s -p 4 -exec "$tmp/run" "$@" ./...
