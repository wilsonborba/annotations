#!/usr/bin/env python3
"""Public simulator-only package facts; no credential or device data."""
import json,plistlib,subprocess,sys
from pathlib import Path
app=Path(sys.argv[1]); info=plistlib.loads((app/'Info.plist').read_bytes())
assert info['CFBundleIdentifier']=='com.asodya.annotations'
assert 'iPhoneSimulator' in info['CFBundleSupportedPlatforms']
arches=subprocess.check_output(['lipo','-archs',str(app/info['CFBundleExecutable'])],text=True).split()
print(json.dumps({'kind':'iOS Simulator only, not an IPA or physical-device package','bundle_id':info['CFBundleIdentifier'],'version':info['CFBundleShortVersionString'],'build_number':info['CFBundleVersion'],'minimum_ios':info.get('MinimumOSVersion'),'architectures':arches,'entrypoint':'lib/main.dart','api_origin':'https://api.asodya.com','auth_origin':'https://auth.asodya.com','contains_integration_test_entrypoint':False,'deferred_features':['Apple handwriting OCR module and genuine model inference']},indent=2))
