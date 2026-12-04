"""Prepare the pinned MPL-2.0 Xray source with the reviewed close-race fix.

Does not modify the global Go module cache. Source is reproducible from go.sum.
Run before go test/build/gomobile bind; the generated go.work stays local.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
from prepare_firewall import prepare as prepare_firewall

parser = argparse.ArgumentParser()
parser.add_argument('--go', default='go')
args = parser.parse_args()
root = Path(__file__).resolve().parent
module = 'github.com/xtls/xray-core@v1.260327.1-0.20260930074004-b26a91de4f32'
source = json.loads(subprocess.check_output([args.go, 'mod', 'download', '-json', module], cwd=root))
if 'Error' in source:
    raise SystemExit('Unable to verify pinned upstream')
original = Path(source['Dir']) / 'transport/internet/hysteria/conn.go'
if hashlib.sha256(original.read_bytes()).hexdigest() != 'eb63ebfa129add02bdf54b58f593382ff30e19b3a2e0f250b4ae8d8ad23a5aa1':
    raise SystemExit('Upstream source hash mismatch')
text = original.read_text()
before = '\tfor range ticker.C {\n\t\tif m.closed {\n\t\t\treturn\n\t\t}\n\n\t\tm.RLock()'
after = '\tfor range ticker.C {\n\t\tm.RLock()\n\t\tif m.closed {\n\t\t\tm.RUnlock()\n\t\t\treturn\n\t\t}'
if text.count(before) != 1:
    raise SystemExit('Upstream close-race patch context mismatch')
destination = root / '.upstream/xray'
if not destination.exists():
    shutil.copytree(source['Dir'], destination)
patched = destination / 'transport/internet/hysteria/conn.go'
patched.chmod(0o644)
patched.write_text(text.replace(before, after))
prepare_firewall(args.go, root)
(root / 'go.work').write_text('go 1.27.1\n\nuse (\n .\n ./.upstream/xray\n ./.upstream/wireguard-windows\n)\n')
print('Prepared pinned Xray shutdown fix and persistent VNE WFP policy')
