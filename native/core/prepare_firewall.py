"""Apply the VNE persistent-policy patch to the pinned MIT firewall helper."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess


def prepare(go, root):
    source = json.loads(subprocess.check_output(
        [go, 'mod', 'download', '-json', 'golang.zx2c4.com/wireguard/windows@v1.1.1'], cwd=root))
    original = Path(source['Dir']) / 'tunnel/firewall'
    hashes = {
        'blocker.go': 'f1d90254538abf233998ab9e5d824d055deea6ab894bd28f100f6cf0e7524267',
        'zsyscall_windows.go': '884475f84b71d22b4d150bba062a9b12e6238c371ccbaafeac5b8c490b8f24b5',
    }
    for name, digest in hashes.items():
        if hashlib.sha256((original / name).read_bytes()).hexdigest() != digest:
            raise SystemExit('Pinned firewall source hash mismatch: ' + name)
    destination = root / '.upstream/wireguard-windows'
    if not destination.exists():
        shutil.copytree(source['Dir'], destination)
    (destination / 'tunnel/firewall').chmod(0o755)

    text = (original / 'blocker.go').read_text()
    text = text.replace('flags:                cFWPM_SESSION_FLAG_DYNAMIC,', 'flags:                0,')
    text = text.replace('txnWaitTimeoutInMSec: windows.INFINITE,', 'txnWaitTimeoutInMSec: 5000,')
    start = text.index('\tbo := &baseObjects{}')
    end = text.index('\n\t//', start)
    text = text[:start] + '\tbo := &baseObjects{provider: vneProvider, filters: vneSublayer}\n' + text[end:]
    text = text.replace('"WireGuard",', '"VNE VPN",').replace('WireGuard dynamic session', 'VNE persistent session').replace('"WireGuard filters"', '"VNE VPN filters"')
    text = text.replace('providerKey: bo.provider,', 'providerKey: bo.provider,\n\t\t\tflags: 1,')
    text = text.replace('subLayerKey: bo.filters,', 'subLayerKey: bo.filters,\n\t\t\tflags: cFWPM_SUBLAYER_FLAG_PERSISTENT,')
    text = text.replace('objectInstaller := func(session uintptr) error {', '''objectInstaller := func(session uintptr) error {
		if err := vneClearObjects(session); err != nil { return err }
		vneNextFilter = 0''')
    start = text.index('func DisableFirewall()')
    text = text[:start] + '''func DisableFirewall() error {
	session := wfpSession
	if session == 0 {
		var err error
		session, err = createWfpSession()
		if err != nil { return err }
	}
	defer fwpmEngineClose0(session)
	wfpSession = 0
	return runTransaction(session, vneClearObjects)
}
'''
    files = {
        'blocker.go': text,
        'zsyscall_windows.go': (original / 'zsyscall_windows.go').read_text().replace(
            'func fwpmFilterAdd0(', 'func fwpmFilterAdd0Native('),
        'vne_persistent_windows.go': (root / 'patches/firewall_vne_windows.go.inc').read_text(),
    }
    for name, content in files.items():
        path = destination / 'tunnel/firewall' / name
        if path.exists():
            path.chmod(0o644)
        path.write_text(content)
