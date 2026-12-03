#!/usr/bin/env bash
set -euo pipefail
mkdir -p packaging/android/out
adb logcat -c
adb install -r client/build/app/outputs/flutter-apk/app-x86_64-release.apk
adb shell am start -W -n com.vne.vpn.client/.MainActivity
sleep 5
adb shell pidof com.vne.vpn.client
adb shell uiautomator dump /sdcard/vne-window.xml
adb pull /sdcard/vne-window.xml packaging/android/out/window.xml
adb logcat -d > packaging/android/out/logcat.txt
python3 - <<'PY'
from pathlib import Path
logs=Path('packaging/android/out/logcat.txt').read_text(errors='replace')
for marker in ['FATAL EXCEPTION', 'Fatal signal', 'UnsatisfiedLinkError', 'Unhandled Exception']:
    if marker in logs:
        raise SystemExit('Android runtime failure: '+marker)
ui=Path('packaging/android/out/window.xml').read_text(errors='replace')
if 'VPN' not in ui:
    raise SystemExit('VNE main screen was not displayed')
PY
adb shell screencap -p /sdcard/vne-home.png
adb pull /sdcard/vne-home.png packaging/android/out/VNE-Android.png
