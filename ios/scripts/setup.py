#!/usr/bin/env python3
"""Download the exact verified compiler into the project; no system installation."""
import hashlib
import json
import tarfile
import urllib.request
from pathlib import Path

root = Path(__file__).resolve().parent.parent
metadata = json.loads((root / 'Configuration/BuildTools.json').read_text())
compiler = root / 'Tools/go/bin/go'
tools = root / 'Tools'
version_file = tools / 'go/VERSION'
if compiler.exists():
    if version_file.exists() and version_file.read_text().splitlines()[0] == metadata['version']:
        print('Local Go compiler is already present.')
        raise SystemExit(0)
    # Pinned version changed: drop the old toolchain and its patched copy so nothing stale is built.
    import shutil
    shutil.rmtree(tools / 'go')
    shutil.rmtree(root / 'build/patched-go', ignore_errors=True)
tools.mkdir(exist_ok=True)
archive = tools / metadata['filename']
urllib.request.urlretrieve('https://go.dev/dl/' + metadata['filename'], archive)
if hashlib.sha256(archive.read_bytes()).hexdigest() != metadata['sha256']:
    archive.unlink()
    raise SystemExit('Go archive checksum mismatch.')
with tarfile.open(archive) as bundle:
    for item in bundle.getmembers():
        if item.name.startswith('/') or '..' in Path(item.name).parts or item.issym() or item.islnk():
            raise SystemExit('Unexpected Go archive member.')
    bundle.extractall(tools)
archive.unlink()
(tools / 'go-version.json').write_text(json.dumps(metadata, indent=2))
print('Downloaded and verified ' + metadata['version'])
