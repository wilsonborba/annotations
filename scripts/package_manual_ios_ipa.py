#!/usr/bin/env python3
"""Package one verified unsigned device archive for user-managed signing only."""
import copy
import hashlib
import json
from pathlib import Path, PurePosixPath
import plistlib
import re
import stat
import struct
import sys
import zipfile

source, output = map(Path, sys.argv[1:3])
expected_version, expected_build = sys.argv[3:5]
with zipfile.ZipFile(source) as archive:
    matches = [n for n in archive.namelist() if re.search(r'/Products/Applications/[^/]+\.app/Info\.plist$', n)]
    if len(matches) != 1:
        raise RuntimeError('Exactly one device application is required')
    info_path = matches[0]
    info = plistlib.loads(archive.read(info_path))
    if info.get('CFBundleIdentifier') != 'com.asodya.annotations':
        raise RuntimeError('Unexpected application identity')
    if info.get('CFBundleShortVersionString') != expected_version or str(info.get('CFBundleVersion')) != expected_build:
        raise RuntimeError('Archive version/build does not match the declared artifact')
    if set(info.get('UIDeviceFamily', [])) != {1, 2}:
        raise RuntimeError('Both iPhone and iPad device families are required')
    if 'iPhoneOS' not in info.get('CFBundleSupportedPlatforms', []) or info.get('DTPlatformName') != 'iphoneos':
        raise RuntimeError('A real device archive is required, never a simulator application')
    app_prefix = info_path[:-len('Info.plist')]
    app_name = PurePosixPath(app_prefix.rstrip('/')).name
    executable = archive.getinfo(app_prefix + info['CFBundleExecutable'])
    header = archive.read(executable)[:32]
    if header[:4] != bytes.fromhex('cffaedfe') or struct.unpack_from('<I', header, 4)[0] != 0x100000c:
        raise RuntimeError('Expected an arm64 device executable')
    if not ((executable.external_attr >> 16) & 0o111):
        raise RuntimeError('Device executable is missing its executable mode')
    entries = [i for i in archive.infolist() if i.filename.startswith(app_prefix)]
    output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=6) as ipa:
        payload = zipfile.ZipInfo('Payload/')
        payload.create_system = 3
        payload.external_attr = (stat.S_IFDIR | 0o755) << 16 | 0x10
        ipa.writestr(payload, b'')
        for entry in entries:
            relative = entry.filename[len(app_prefix):]
            if '..' in PurePosixPath(relative).parts or relative.startswith('/'):
                raise RuntimeError('Unsafe archive member')
            target = copy.copy(entry)
            target.filename = 'Payload/' + app_name + '/' + relative
            ipa.writestr(target, archive.read(entry))
    with zipfile.ZipFile(output) as ipa:
        if any(not n.startswith('Payload/') for n in ipa.namelist()):
            raise RuntimeError('IPA must contain only Payload')
        for entry in entries:
            target = ipa.getinfo('Payload/' + app_name + '/' + entry.filename[len(app_prefix):])
            if (target.CRC, target.file_size, target.external_attr) != (entry.CRC, entry.file_size, entry.external_attr):
                raise RuntimeError('IPA changed an application member or its mode')
with output.open('rb') as stream:
    digest = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b''):
        digest.update(chunk)
receipt = {
    'filename': output.name, 'sha256': digest.hexdigest(), 'size_bytes': output.stat().st_size,
    'version': expected_version, 'build_number': int(expected_build),
    'bundle_id': info['CFBundleIdentifier'], 'minimum_ios': info.get('MinimumOSVersion'),
    'platform': 'iphoneos', 'architectures': ['arm64'], 'device_families': [1, 2],
    'channel': 'manual installation; user-managed signing required', 'physical_device_qa': False,
    'packaging': 'Only original Products/Applications application copied into Payload; CRC/size/modes preserved',
}
print(json.dumps(receipt, indent=2))
