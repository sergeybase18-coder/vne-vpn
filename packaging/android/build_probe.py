"""Build a small CI-only instrumentation APK with installed Android SDK tools."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import zipfile

root = Path(__file__).resolve().parent
sdk = Path(os.environ['ANDROID_HOME'])
version = lambda path: tuple(map(int, re.findall(r'\d+', path.name)))
tools = max((sdk / 'build-tools').iterdir(), key=version)
platform = max((p for p in (sdk / 'platforms').iterdir() if (p / 'android.jar').exists()), key=version)
android = str(platform / 'android.jar')
output = root / 'out/VNE-Tunnel-Probe.apk'
output.parent.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix='vne-network-probe-') as scratch:
    work = Path(scratch)
    classes, dex = work / 'classes', work / 'dex'
    classes.mkdir(); dex.mkdir()
    subprocess.check_call(['javac', '-source', '8', '-target', '8', '-bootclasspath', android, '-d', str(classes), str(root / 'probe/TunnelProbe.java')])
    subprocess.check_call([str(tools / 'd8'), '--lib', android, '--min-api', '24', '--output', str(dex), *map(str, classes.rglob('*.class'))])
    unsigned, aligned = work / 'probe.apk', work / 'aligned.apk'
    subprocess.check_call([str(tools / 'aapt2'), 'link', '-I', android, '--manifest', str(root / 'probe/AndroidManifest.xml'), '-o', str(unsigned)])
    with zipfile.ZipFile(unsigned, 'a', compression=zipfile.ZIP_DEFLATED) as archive:
        archive.write(dex / 'classes.dex', 'classes.dex')
    subprocess.check_call([str(tools / 'zipalign'), '-f', '4', str(unsigned), str(aligned)])
    subprocess.check_call([str(tools / 'apksigner'), 'sign', '--ks', str(Path.home() / '.android/debug.keystore'), '--ks-pass', 'pass:android', '--key-pass', 'pass:android', '--out', str(output), str(aligned)])
print('Built CI-only Android network probe')
