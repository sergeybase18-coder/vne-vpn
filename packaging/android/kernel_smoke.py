"""Exercise Android VPN permission, the real TUN guard and encrypted storage."""
import re
import shlex
import subprocess
import time
import xml.etree.ElementTree as ET

PACKAGE = 'com.vne.vpn.client'
# Deliberately unreachable public test fixture, not user credentials.
FIXTURE = 'vless://ed6ea550-6fc9-4c48-bf42-df0087598701@127.0.0.1:1?security=tls&type=tcp&sni=localhost'

def run(adb, out):
    def nodes():
        adb('shell', 'rm', '-f', '/sdcard/vne-kernel.xml')
        dumped = adb('shell', 'uiautomator', 'dump', '/sdcard/vne-kernel.xml')
        if 'dumped to' not in dumped:
            return []  # Never interact with an old hierarchy after a null root.
        subprocess.check_call(['adb', 'pull', '/sdcard/vne-kernel.xml', str(out / 'kernel-window.xml')])
        current = list(ET.parse(out / 'kernel-window.xml').iter('node'))
        title = next((n.get('text', '') for n in current if n.get('resource-id') == 'android:id/alertTitle'), '')
        if title in ("System UI isn't responding", "Pixel Launcher isn't responding"):
            # First-boot emulator components may stall independently of VNE.
            # Keep their ANR in logcat; only dismiss these exact external titles.
            wait = next((n for n in current if n.get('resource-id') == 'android:id/aerr_wait'), None)
            if wait is not None:
                print('Waiting for external emulator component:', title, flush=True)
                click(wait)
                time.sleep(2)
                return []
        elif "isn't responding" in title:
            raise SystemExit('Unexpected ANR during VPN test: ' + title)
        return current
    def text(node):
        return node.get('text', '') or node.get('content-desc', '')
    def click(node):
        x1, y1, x2, y2 = map(int, re.findall(r'\d+', node.get('bounds', '')))
        adb('shell', 'input', 'tap', str((x1+x2)//2), str((y1+y2)//2))
    def wait_for(predicate, label):
        for _ in range(10):
            available = [n for n in nodes() if predicate(n)]
            if available:
                return available
            time.sleep(1)
        raise SystemExit('Android VPN integration: missing ' + label)
    def find_text(label):
        # Flutter's scroll view exposes only visible semantic nodes.
        for _ in range(5):
            matches = [n for n in nodes() if text(n) == label]
            if matches:
                return matches
            adb('shell', 'input', 'swipe', '540', '1800', '540', '700', '300')
        return wait_for(lambda n: text(n) == label, label)
    def click_text(label):
        matches = find_text(label)
        click(matches[-1])
        time.sleep(0.5)

    click_text('Серверы')
    click_text('Добавить профиль')
    field = wait_for(lambda n: n.get('class') == 'android.widget.EditText', 'profile input')[-1]
    click(field)
    # Input events can still be queued when the shell command returns. Feed
    # short chunks and verify the whole value before submitting the dialog.
    for offset in range(0, len(FIXTURE), 12):
        adb('shell', 'input', 'text', shlex.quote(FIXTURE[offset:offset+12]))
        time.sleep(0.15)
    wait_for(lambda n: n.get('class') == 'android.widget.EditText' and text(n) == FIXTURE, 'complete profile input')
    click_text('Добавить')
    wait_for(lambda n: text(n) == 'Главная', 'closed import dialog')
    wait_for(lambda n: '127.0.0.1' in text(n) and n.get('class') != 'android.widget.EditText', 'saved test node')
    print('Profile imported', flush=True)
    click_text('Главная')
    click_text('Подключиться')
    permission = wait_for(lambda n: n.get('resource-id') == 'android:id/button1' and n.get('package') == 'com.android.vpndialogs', 'Android VPN permission')[-1]
    click(permission)
    find_text('Отключить VPN и снять блокировку')
    click_text('Диагностика')
    wait_for(lambda n: 'Включён' in text(n) and 'блокируется' in text(n), 'real tunnel kill switch')
    vpn = adb('shell', 'dumpsys', 'vpn_management')
    (out / 'vpn-guard.txt').write_text(vpn)
    if PACKAGE not in vpn:
        raise SystemExit('Android did not register the real VNE VPN interface')
    print('Native TUN guard confirmed', flush=True)
    click_text('Главная')
    click_text('Отключить VPN и снять блокировку')
    wait_for(lambda n: text(n) == 'VPN ОТКЛЮЧЕН', 'explicit VPN disconnect')
    print('Explicit disconnect completed', flush=True)

    # A new process must restore the profile via Android Keystore/AES-GCM.
    adb('shell', 'am', 'force-stop', PACKAGE)
    adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
    wait_for(lambda n: text(n) == 'VPN ОТКЛЮЧЕН', 'restored main screen')
    click_text('Серверы')
    wait_for(lambda n: '127.0.0.1' in text(n), 'Keystore profile restoration')
    print('Keystore profile restored in a new process', flush=True)
    adb('shell', 'pm', 'clear', PACKAGE)
    adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
    wait_for(lambda n: 'Добавьте сервер' in text(n), 'clean final screen')
    print('Android VPN permission, TUN guard, explicit disconnect and encrypted profile restoration passed')
