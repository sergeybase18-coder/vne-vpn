"""Exercise Android VPN permission, the real TUN guard and encrypted storage."""
import re
import shlex
import subprocess
import time
import xml.etree.ElementTree as ET

PACKAGE = 'com.vne.vpn.client'
# Deliberately unreachable public test fixture, not user credentials.
FIXTURE = 'vless://ed6ea550-6fc9-4c48-bf42-df0087598701@127.0.0.1:1?security=tls&type=xhttp&path=/vne&sni=localhost'

def with_country(uri, out):
    # Exit-country check is strict; label CI profiles with the runner's real country.
    cc = (out / 'exit-country.txt').read_text().strip()
    base, sep, frag = uri.partition('#')
    return base + ('&' if '?' in base else '?') + 'vnecountry=' + cc + sep + frag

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

    def add_profile(uri, host):
        click_text('Добавить профиль')
        field = wait_for(lambda n: n.get('class') == 'android.widget.EditText', 'profile input')[-1]
        click(field)
        # Verify the full value before submitting asynchronous key events.
        for offset in range(0, len(uri), 12):
            adb('shell', 'input', 'text', shlex.quote(uri[offset:offset+12]))
            time.sleep(0.15)
        wait_for(lambda n: n.get('class') == 'android.widget.EditText' and text(n) == uri, 'complete profile input')
        click_text('Добавить')
        wait_for(lambda n: text(n) == 'Главная', 'closed import dialog')
        wait_for(lambda n: host in text(n) and n.get('class') != 'android.widget.EditText', 'saved test node')
        print('Profile imported:', host, flush=True)

    def probe(label, expected, dns=True, attempts=1):
        url = 'https://speed.cloudflare.com/__down?bytes=131072' if dns else 'https://1.1.1.1/cdn-cgi/trace'
        for attempt in range(attempts):
            result = subprocess.check_output(['adb', 'shell', 'am', 'instrument', '-w', '-e', 'url', url,
                '-e', 'min_bytes', '131072' if dns else '1', 'com.vne.vpn.probe/.TunnelProbe'], text=True, timeout=45)
            (out / ('network-' + label + '-' + str(attempt + 1) + '.txt')).write_text(result)
            if ('INSTRUMENTATION_RESULT: reachable=' + str(expected).lower()) in result:
                print('Separate-UID TLS network check passed:', label, flush=True)
                return
            if attempt + 1 < attempts:
                time.sleep(2)
        (out / 'connectivity.txt').write_text(adb('shell', 'dumpsys', 'connectivity'))
        (out / 'dnsresolver.txt').write_text(adb('shell', 'dumpsys', 'dnsresolver'))
        raise SystemExit('Separate-UID Android network check failed: ' + label)

    subprocess.check_call(['adb', 'install', '-r', str(out / 'VNE-Tunnel-Probe.apk')])
    # A cold API 35 boot switches cellular -> Wi-Fi after boot_completed.
    # Wait for the ordinary baseline only; guarded/live checks never retry.
    probe('baseline-ip', True, dns=False, attempts=6)
    probe('baseline-dns', True, attempts=6)
    click_text('Серверы')
    add_profile(with_country(FIXTURE, out), '127.0.0.1')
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
    probe('blocked', False, dns=False)
    click_text('Главная')
    click_text('Отключить VPN и снять блокировку')
    wait_for(lambda n: text(n) == 'VPN ОТКЛЮЧЕН', 'explicit VPN disconnect')
    print('Explicit disconnect completed', flush=True)
    probe('restored', True)

    # A new process must restore the profile via Android Keystore/AES-GCM.
    adb('shell', 'am', 'force-stop', PACKAGE)
    adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
    wait_for(lambda n: text(n) == 'VPN ОТКЛЮЧЕН', 'restored main screen')
    click_text('Серверы')
    wait_for(lambda n: '127.0.0.1' in text(n), 'Keystore profile restoration')
    print('Keystore profile restored in a new process', flush=True)
    # The dead XHTTP candidate remains first in protocol preference. The real
    # loopback REALITY fixture proves fallback and actual OS TUN data routing.
    add_profile(with_country((out / 'live-profile.uri').read_text().strip(), out), '10.0.2.2')
    click_text('Главная')
    click_text('Подключиться')
    wait_for(lambda n: text(n) == 'VPN ПОДКЛЮЧЕН', 'live REALITY tunnel after XHTTP fallback')
    probe('live-reality-tun-dns-128k', True)
    click_text('Отключиться')
    wait_for(lambda n: text(n) == 'VPN ОТКЛЮЧЕН', 'live tunnel disconnect')
    probe('live-stop', True)
    adb('shell', 'pm', 'clear', PACKAGE)
    adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
    wait_for(lambda n: 'Добавьте сервер' in text(n), 'clean final screen')
    print('Android OS TUN, REALITY fallback, DNS and 128 KiB from a separate UID, kill switch and Keystore restoration passed')
