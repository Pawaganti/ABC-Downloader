"""Compile the Swift script and run its event simulation without a browser."""
from pathlib import Path
import subprocess
import tempfile

here = Path(__file__).resolve().parent
source = here.parent.parent / 'Sources' / 'PlayerEvents.swift'
with tempfile.TemporaryDirectory(dir=here) as tmp:
    binary = Path(tmp) / 'player-script'
    subprocess.run(['swiftc', '-swift-version', '5', '-warnings-as-errors', str(source),
                    str(here / 'main.swift'), '-o', str(binary)], check=True)
    script = subprocess.check_output([binary])
    subprocess.run(['node', str(here / 'fixtures.js')], input=script, check=True)
