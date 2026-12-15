#!/usr/bin/env python3
"""Fetch pinned official CPU runtimes. Never weaken HTTPS or package integrity."""
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tarfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parent.parent
CACHE = ROOT / '.cache/apple-runtime'
OUT = ROOT / 'native/handwriting_ocr/target/apple'
NUGET_SHA512 = 't8XcsYtOgX5JaqEOVteT267xUpu9XYUUyhQPhyYLzUuP8ymVNLfOOJpce3MiWZ3quIh8bf43TDAFdMix4lo5kA=='
MAC_SHA256 = '49ae8e3a66ccb18d98ad3fe7f5906b6d7887df8a5edd40f49eb2b14e20885809'


def fetch(name, url, algorithm, expected):
    CACHE.mkdir(parents=True, exist_ok=True)
    path = CACHE / name
    if not path.exists():
        request = urllib.request.Request(url, headers={'User-Agent': 'Annotations-Apple-build'})
        with urllib.request.urlopen(request, timeout=120) as source, path.open('wb') as target:
            shutil.copyfileobj(source, target, length=1024 * 1024)
    hasher = hashlib.new(algorithm)
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            hasher.update(chunk)
    digest = hasher.digest()
    actual = base64.b64encode(digest).decode() if algorithm == 'sha512' else digest.hex()
    if actual != expected:
        path.unlink()
        raise RuntimeError('Official runtime integrity check failed')
    return path


def prepare_ios():
    package = fetch('onnxruntime-1.24.1.nupkg', 'https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/1.24.1/microsoft.ml.onnxruntime.1.24.1.nupkg', 'sha512', NUGET_SHA512)
    marker = CACHE / 'nuget-signature-verified'
    if not marker.exists() or marker.read_text() != NUGET_SHA512:
        subprocess.run(['dotnet', 'nuget', 'verify', str(package), '--all'], check=True)
        marker.write_text(NUGET_SHA512)
    variant = 'ios-arm64_x86_64-simulator' if os.environ.get('PLATFORM_NAME') == 'iphonesimulator' else 'ios-arm64'
    destination = OUT / 'onnxruntime-ios/onnxruntime.framework'
    destination.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(package) as archive:
        license_bytes = archive.read('LICENSE')
        (OUT / 'ONNX-Runtime-ThirdPartyNotices.txt').write_bytes(archive.read('ThirdPartyNotices.txt'))
        with zipfile.ZipFile(io.BytesIO(archive.read('runtimes/ios/native/onnxruntime.xcframework.zip'))) as xc:
            metadata = plistlib.loads(xc.read('onnxruntime.xcframework/Info.plist'))
            selected = next(x for x in metadata['AvailableLibraries'] if x['LibraryIdentifier'] == variant)
            assert 'arm64' in selected['SupportedArchitectures']
            for name in ['onnxruntime', 'Info.plist']:
                (destination / name).write_bytes(xc.read(f'onnxruntime.xcframework/{variant}/onnxruntime.framework/{name}'))
            info = plistlib.loads((destination / 'Info.plist').read_bytes())
            assert info['CFBundleShortVersionString'] == '1.24.1'
            assert info['MinimumOSVersion'] == '15.1'
    (OUT / 'ONNX-Runtime-LICENSE.txt').write_bytes(license_bytes)
    print(json.dumps({'runtime': 'ONNX Runtime', 'version': '1.24.1', 'platform': variant, 'minimum_os': '15.1', 'license': 'MIT', 'published_sha512_verified': True, 'nuget_signature_verified': True}))


def prepare_macos():
    package = fetch('onnxruntime-osx-universal2-1.23.2.tgz', 'https://github.com/microsoft/onnxruntime/releases/download/v1.23.2/onnxruntime-osx-universal2-1.23.2.tgz', 'sha256', MAC_SHA256)
    with tarfile.open(package) as archive:
        library = next(x for x in archive.getmembers() if x.isfile() and x.name.endswith('/lib/libonnxruntime.1.23.2.dylib'))
        license_file = next(x for x in archive.getmembers() if x.isfile() and x.name.endswith('/LICENSE'))
        (OUT / 'libonnxruntime.dylib').write_bytes(archive.extractfile(library).read())
        (OUT / 'ONNX-Runtime-LICENSE.txt').write_bytes(archive.extractfile(license_file).read())
        notices = next(x for x in archive.getmembers() if x.isfile() and x.name.lower().endswith('/thirdpartynotices.txt'))
        (OUT / 'ONNX-Runtime-ThirdPartyNotices.txt').write_bytes(archive.extractfile(notices).read())
    subprocess.run(['lipo', str(OUT / 'libonnxruntime.dylib'), '-verify_arch', 'arm64', 'x86_64'], check=True)
    subprocess.run(['install_name_tool', '-id', '@rpath/libonnxruntime.dylib', str(OUT / 'libonnxruntime.dylib')], check=True)
    print(json.dumps({'runtime': 'ONNX Runtime', 'version': '1.23.2', 'platform': 'macos', 'architectures': ['arm64', 'x86_64'], 'license': 'MIT', 'published_sha256_verified': True}))


if __name__ == '__main__':
    OUT.mkdir(parents=True, exist_ok=True)
    {'macos': prepare_macos, 'ios': prepare_ios}[sys.argv[1]]()
