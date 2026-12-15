#!/usr/bin/env python3
"""Copy only named, non-secret QA receipts to a non-hidden artifact folder."""
from pathlib import Path
import itertools
import os
import json
import re
import shutil
import sys

root = Path(__file__).resolve().parent.parent
source = root / '.cache/apple-ci'
target = root / 'build/apple-delivery-evidence'
target.mkdir(parents=True, exist_ok=True)
kind = sys.argv[1]
if kind == 'macos':
    expected = ['macos-startup.png']
elif kind in ['ios', 'ios-login']:
    expected = [f'{device}-{suffix}.png' for device in ['iPhone', 'iPad'] for suffix in ['startup', 'sign-in-portrait', 'sign-in-landscape']]
    if kind == 'ios-login':
        expected += [f'{device}-{suffix}' for device in ['iPhone','iPad'] for suffix in ['auth-browser-safe.png','auth-browser-os.json','auth-launch.json']]
else:
    pages = ['overview', 'download'] if os.environ.get('ANNOTATIONS_WEB_CAPTURE_FOCUSED') == 'true' else ['overview', 'features', 'how', 'engineering', 'download']
    expected = ['-'.join(case) + '.png' for case in itertools.product(pages, ['en', 'pt-BR', 'th'], ['light', 'dark'], ['desktop', 'tablet', 'phone'])]
    expected += ['web-receipt.json']
copied, missing = [], []
for name in expected:
    path = source / name
    if not path.is_file():
        missing.append(name)
        continue
    if name.endswith('.png') and path.read_bytes()[:8] != b'\x89PNG\r\n\x1a\n':
        raise RuntimeError('Invalid evidence PNG')
    shutil.copyfile(path, target / name)
    copied.append(name)
if kind == 'web':
    for path in source.glob('download-*.png'):
        if re.fullmatch(r'download-(en|pt-BR|th)-(light|dark)-(desktop|tablet|phone)-(apple-platforms|iphone-installation|iphone-direct)\.png', path.name):
            shutil.copyfile(path, target / path.name)
            copied.append(path.name)
(target / 'evidence-manifest.json').write_text(json.dumps({'kind': kind, 'files': copied, 'missing': missing}, indent=2))
if missing:
    raise SystemExit('Required QA evidence missing: ' + ', '.join(missing))
