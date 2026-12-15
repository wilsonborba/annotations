#!/usr/bin/env python3
"""Check every macOS binary before publishing a universal application archive."""
from pathlib import Path
import json
import plistlib
import re
import subprocess
import sys

app = Path(sys.argv[1])
info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
assert info['CFBundleIdentifier'] == 'com.asodya.annotations'
assert info['LSMinimumSystemVersion'] == '14.0'
binaries = []
magics = {bytes.fromhex(x) for x in ['cffaedfe', 'feedfacf', 'cafebabe', 'bebafeca', 'cafebabf']}
for path in app.rglob('*'):
    if not path.is_file() or path.is_symlink():
        continue
    with path.open('rb') as stream:
        if stream.read(4) not in magics:
            continue
    arches = subprocess.check_output(['lipo', '-archs', str(path)], text=True).strip().split()
    assert {'arm64', 'x86_64'} <= set(arches), 'Missing universal slice: ' + str(path.relative_to(app))
    commands = subprocess.check_output(['otool', '-l', str(path)], text=True)
    minimums = re.findall(r'\bminos\s+([0-9.]+)', commands)
    minimums += re.findall(r'LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version ([0-9.]+)', commands)
    assert all(tuple(map(int, x.split('.'))) <= (14, 0, 0) for x in minimums), 'Nested binary needs a newer macOS'
    subprocess.run(['codesign', '--verify', '--strict', str(path)], check=True)
    binaries.append({'path': str(path.relative_to(app)), 'architectures': arches, 'minimums': minimums})
assert binaries and any(x['path'] == 'Contents/MacOS/Annotations' for x in binaries)
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
print(json.dumps({'version': info['CFBundleShortVersionString'], 'build_number': info['CFBundleVersion'], 'minimum_macos': '14.0', 'architectures': ['arm64', 'x86_64'], 'notarization_verified': False, 'binaries': binaries}, indent=2))
