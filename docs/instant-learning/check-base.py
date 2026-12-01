#!/usr/bin/env python3
"""Read-only check of the exact repository preimages; does not apply the overlay."""
import argparse, hashlib, json
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('checkout',type=Path);p.add_argument('--manifest',type=Path,default=Path(__file__).with_name('base-manifest.json'));a=p.parse_args()
m=json.loads(a.manifest.read_text()); errors=[]
for item in m['files']:
    f=a.checkout/item['path']; old=item['base_sha256']
    if f.is_symlink() or any(x.is_symlink() for x in f.parents if x!=a.checkout.parent):errors.append(item['path']);continue
    if old is None:
        if f.exists(): errors.append(item['path'])
    elif not f.is_file() or hashlib.sha256(f.read_bytes()).hexdigest()!=old: errors.append(item['path'])
if errors:
    print('Conflict: do not overwrite:\n'+'\n'.join(errors));raise SystemExit(1)
print('All overlay preimages match; no tracked source conflict detected.')
