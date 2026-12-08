#!/usr/bin/env python3
"""Build-time only: bundle pinned official universal HandBrakeCLI as arm64."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import urllib.request

root = Path(__file__).resolve().parent.parent
version = '1.11.2'
url = f'https://github.com/HandBrake/HandBrake/releases/download/{version}/HandBrakeCLI-{version}.dmg'
expected = '14463aa81038aaa3ce421dc6cee65fd6c82fdabda040931541ccca38939299fa'
archive = root / '.build/handbrake' / f'HandBrakeCLI-{version}.dmg'
archive.parent.mkdir(parents=True, exist_ok=True)
if not archive.exists():
    urllib.request.urlretrieve(url, archive)
if hashlib.sha256(archive.read_bytes()).hexdigest() != expected:
    raise SystemExit('HandBrake archive checksum mismatch')
destination = root / 'Resources/HandBrake'
(destination / 'bin').mkdir(parents=True, exist_ok=True)
(destination / 'Licenses').mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix='airu-handbrake-') as mount:
    subprocess.run(['hdiutil', 'attach', '-nobrowse', '-readonly', '-mountpoint', mount, str(archive)], check=True)
    try:
        target = destination / 'bin/HandBrakeCLI'
        target.unlink(missing_ok=True)
        subprocess.run(['lipo', f'{mount}/HandBrakeCLI', '-thin', 'arm64', '-output', str(target)], check=True)
        target.chmod(0o755)
        subprocess.run(['codesign', '--force', '--sign', '-', str(target)], check=True)
        for name in ['COPYING', 'LICENSE', 'AUTHORS.markdown']:
            shutil.copy2(Path(mount) / 'doc' / name, destination / 'Licenses' / name)
    finally:
        subprocess.run(['hdiutil', 'detach', mount], check=True)
(destination / 'manifest.json').write_text(json.dumps(dict(version=version, url=url, archiveSHA256=expected), indent=2) + '\n')
