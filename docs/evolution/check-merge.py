#!/usr/bin/env python3
"""Read-only merge gate for the cumulative candidate. No network, writes or Git operations."""
import hashlib
import json
import sys
from pathlib import Path, PurePosixPath


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    if len(sys.argv) != 2:
        raise SystemExit('Usage: python3 docs/evolution/check-merge.py /path/to/checkout')
    root = Path(__file__).resolve().parents[2]
    checkout = Path(sys.argv[1]).resolve()
    if checkout == root or not (checkout / 'Kelvin').is_dir() or not (checkout / 'Kelvin.xcodeproj').is_dir():
        raise SystemExit('Provide a distinct Kelvin checkout, not the extracted candidate')
    manifest = json.loads((root / 'docs/evolution/merge-manifest.json').read_text())
    conflicts = []
    for name, item in sorted(manifest['files'].items()):
        rel = PurePosixPath(name)
        if rel.is_absolute() or '..' in rel.parts or rel.parts[0] not in {'Kelvin','Kelvin.xcodeproj','docs'}:
            raise SystemExit(f'Invalid manifest path: {name}')
        source = root.joinpath(*rel.parts)
        dest = checkout.joinpath(*rel.parts)
        if not source.is_file() or digest(source) != item['sha256']:
            raise SystemExit(f'Candidate content mismatch: {name}')
        if any(p.is_symlink() for p in (dest, *dest.parents) if p != checkout and checkout in p.parents):
            conflicts.append(f'{name}: symlink'); continue
        if not dest.exists():
            if not item['allow_missing']: conflicts.append(f'{name}: missing base file')
            continue
        if not dest.is_file() or digest(dest) not in item['preimages'] + [item['sha256']]:
            conflicts.append(f'{name}: unknown checkout version')
    if conflicts:
        print('STOP: review and merge these files manually; no files changed:')
        for line in conflicts: print(line)
        return 2
    print(f'Known preimages for {len(manifest["files"])} payload files. No files changed. Native acceptance still required.')
    return 0

if __name__ == '__main__':
    sys.exit(main())
