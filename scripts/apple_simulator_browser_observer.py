#!/usr/bin/env python3
"""Corroborate the real OS browser, without recording an auth query or account."""
import json,re,subprocess,sys,time
from pathlib import Path

device,kind,out=sys.argv[1],sys.argv[2],Path(sys.argv[3])
assert kind in ['iPhone','iPad']
def call(*args):return subprocess.check_output(args,text=True,stderr=subprocess.DEVNULL).strip()
marker=None
for _ in range(2400):
 try:
  data=Path(call('xcrun','simctl','get_app_container',device,'com.asodya.annotations','data'))
  candidate=data/'Library/Caches/apple-auth-launch-request.json'
  if candidate.is_file():
   safe=json.loads(candidate.read_text())
   if safe.get('origin')!='https://auth.asodya.com' or safe.get('path')!='/login' or safe.get('query_recorded') is not False:raise RuntimeError('Unexpected sanitized launch marker')
   marker=candidate;break
 except (subprocess.CalledProcessError,FileNotFoundError,json.JSONDecodeError):pass
 time.sleep(.5)
if marker is None:raise RuntimeError('Native Sign in observation did not arrive')
time.sleep(10)
raw=out/(kind+'-private-browser.png')
try:
 subprocess.run(['xcrun','simctl','io',device,'screenshot',str(raw)],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
 size=call('/usr/bin/sips','-g','pixelWidth','-g','pixelHeight',str(raw))
 width=int(re.search(r'pixelWidth: (\d+)',size).group(1));height=int(re.search(r'pixelHeight: (\d+)',size).group(1))
 # Exclude all browser address/tool bars; never upload the raw OS image.
 image=kind+'-auth-browser-safe.png'
 subprocess.run(['/usr/bin/sips','--cropToHeightWidth',str(int(height*.6)),str(int(width*.8)),str(raw),'--out',str(out/image)],check=True,stdout=subprocess.DEVNULL)
 processes=call('xcrun','simctl','spawn',device,'launchctl','list')
 report={'device':kind,'origin':'https://auth.asodya.com','path':'/login','query_recorded':False,'browser_process_running':'com.apple.mobilesafari' in processes,'os_capture':image,'account_login_verified':False}
 (out/(kind+'-auth-browser-os.json')).write_text(json.dumps(report,indent=2))
 (marker.parent/'apple-auth-launch-os-verified.json').write_text(json.dumps(report))
finally:
 if raw.exists():raw.unlink()
 # Resume the same native app, allowing the real launcher reply/test to finish.
 subprocess.run(['xcrun','simctl','launch',device,'com.asodya.annotations'],check=False,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
