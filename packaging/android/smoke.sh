#!/usr/bin/env bash
set -euo pipefail
mkdir -p packaging/android/out
adb logcat -c
adb install -r client/build/app/outputs/flutter-apk/app-x86_64-release.apk
python3 - <<'PY'
import re
import subprocess
import time
import xml.etree.ElementTree as ET
from pathlib import Path

package = 'com.vne.vpn.client'
out = Path('packaging/android/out')

def adb(*args):
    return subprocess.check_output(['adb', *args], text=True, errors='replace', timeout=30)

def capture():
    adb('shell', 'screencap', '-p', '/sdcard/vne-home.png')
    subprocess.check_call(['adb', 'pull', '/sdcard/vne-home.png', str(out / 'VNE-Android.png')])

adb('shell', 'am', 'start', '-W', '-n', package + '/.MainActivity')
shown = False
try:
    for attempt in range(5):
        time.sleep(3)
        pid = adb('shell', 'pidof', package).strip()
        if not pid:
            raise SystemExit('VNE process exited')
        adb('shell', 'uiautomator', 'dump', '/sdcard/vne-window.xml')
        subprocess.check_call(['adb', 'pull', '/sdcard/vne-window.xml', str(out / 'window.xml')])
        tree = ET.parse(out / 'window.xml')
        nodes = list(tree.iter('node'))
        if any(n.get('package') == package and 'VPN' in (n.get('text', '') + n.get('content-desc', '')) for n in nodes):
            shown = True
            break
        # First-boot emulators can overlay an ANR from their own launcher.
        # Dismiss only this known external dialog; VNE errors remain failures.
        title = next((n.get('text', '') for n in nodes if n.get('resource-id') == 'android:id/alertTitle'), '')
        if title == "Pixel Launcher isn't responding":
            close = next((n for n in nodes if n.get('resource-id') == 'android:id/aerr_close'), None)
            if close is not None:
                x1, y1, x2, y2 = map(int, re.findall(r'\d+', close.get('bounds', '')))
                adb('shell', 'input', 'tap', str((x1+x2)//2), str((y1+y2)//2))
                adb('shell', 'am', 'start', '-W', '-n', package + '/.MainActivity')
        elif "isn't responding" in title:
            raise SystemExit('Unexpected ANR dialog: ' + title)
    if not shown:
        raise SystemExit('VNE main screen was not displayed')
    import sys
    sys.path.insert(0, 'packaging/android')
    import kernel_smoke
    kernel_smoke.run(adb, out)
    pid = adb('shell', 'pidof', package).strip().split()[0]
    app_logs = adb('logcat', '-d', '--pid=' + pid)
    history = adb('logcat', '-d')
    if 'ANR in ' + package in history or 'Process: ' + package in history:
        raise SystemExit('VNE crashed or became unresponsive during a previous process')
    for marker in ['FATAL EXCEPTION', 'Fatal signal', 'UnsatisfiedLinkError', 'Unhandled Exception']:
        if marker in app_logs:
            raise SystemExit('VNE runtime failure: ' + marker)
finally:
    (out / 'logcat.txt').write_text(adb('logcat', '-d'))
    (out / 'anr.txt').write_text(adb('shell', 'dumpsys', 'dropbox', '--print', 'data_app_anr'))
    capture()
PY
