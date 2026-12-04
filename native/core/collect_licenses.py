"""Collect dependency license notices from the exact modules used by this build."""
import argparse
import json
from pathlib import Path
import subprocess
parser=argparse.ArgumentParser()
parser.add_argument('--go',default='go')
args=parser.parse_args()
root=Path(__file__).resolve().parent
# Include the full pinned module graph for both target platforms even when
# this checkout's cache has so far compiled only the host or Windows target.
subprocess.check_call([args.go,'mod','download','all'],cwd=root)
raw=subprocess.check_output([args.go,'list','-m','-json','all'],cwd=root).decode()
modules=[];decoder=json.JSONDecoder()
while raw.strip():
    obj,end=decoder.raw_decode(raw.lstrip());modules.append(obj);raw=raw.lstrip()[end:]
text=['VNE native dependency license notices\n\nVersions are fixed by native/core/go.mod and go.sum.\n']
missing=[]
for m in modules:
    if m.get('Path')=='github.com/sergeybase18-coder/vne-vpn/native/core':continue
    directory=m.get('Dir')
    if not directory: continue # Not downloaded or linked into this build.
    files=[p for p in Path(directory).iterdir() if p.is_file() and p.name.lower() in ['license','license.txt','license.md','licence','copying','notice','copyright']]
    if not files:missing.append(m['Path']);continue
    text.append('\n'+'='*72+'\n'+m['Path']+' '+m.get('Version','workspace')+'\n')
    for p in sorted(files):text.append('\n'+p.name+'\n'+p.read_text(errors='replace')+'\n')
if missing:
    raise SystemExit('Missing license files: '+', '.join(missing))
output=root.parent/'plugin/assets/THIRD_PARTY_LICENSES.txt'
output.parent.mkdir(parents=True,exist_ok=True)
output.write_text(''.join(text))
print('Collected dependency notices')
