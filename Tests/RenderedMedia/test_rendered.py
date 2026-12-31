"""Synthetic fixtures only. Requires Swift and Node. No network or browser."""
from pathlib import Path
import subprocess
import tempfile

here = Path(__file__).resolve().parent
source = here.parent.parent / 'Sources' / 'RenderedMedia.swift'
with tempfile.TemporaryDirectory(dir=here) as tmp:
    binary = Path(tmp) / 'test'
    subprocess.run(['swiftc', '-swift-version', '5', '-warnings-as-errors', str(source),
                    str(here / 'main.swift'), '-o', str(binary)], check=True)
    subprocess.run([binary],check=True)
    script = subprocess.check_output([binary,'--script'])
    for case in ('--snapshot', '--playlists'):
        data = subprocess.check_output(['node', str(here / 'fixtures.js'),case], input=script)
        subprocess.run([binary,case],input=data,check=True)
