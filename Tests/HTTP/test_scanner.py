"""Run the offline site grabber tests with python3 Tests/HTTP/test_scanner.py."""
from pathlib import Path
import subprocess
import tempfile

here = Path(__file__).resolve().parent
source = here.parent.parent / 'Sources' / 'PageScanner.swift'
with tempfile.TemporaryDirectory(dir=here) as tmp:
    output = Path(tmp) / 'fixture'
    subprocess.run(['swiftc','-swift-version','5',str(source),str(here / 'ScanFixture.swift'),'-o',str(output)],check=True)
    subprocess.run([str(output)],check=True)
