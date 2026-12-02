#!/usr/bin/env python3
"""Reproducible upstream source selection; never executes upstream code."""
import hashlib, json, stat, sys, tarfile, zipfile, io, gzip
from pathlib import Path, PurePosixPath

VERSION = '0.1.191'
ROOT = 'OpenMausBot-main'
MEDIA = {'.png','.jpg','.jpeg','.webp','.gif','.mp4','.mov','.webm','.pdf','.avif','.ico','.wav','.mp3'}

def sha(data): return hashlib.sha256(data).hexdigest()

def make(source, target):
    target.mkdir(parents=True, exist_ok=True)
    files, omitted = {}, []
    with zipfile.ZipFile(source) as z, (target/'upstream-source.tar.gz').open('wb') as f:
        if z.testzip() is not None: raise ValueError('Corrupt source ZIP')
        with gzip.GzipFile(fileobj=f, mode='wb', mtime=0, filename='') as gz, tarfile.open(fileobj=gz, mode='w|') as tar:
            for entry in sorted(z.infolist(), key=lambda x:x.filename):
                if entry.is_dir(): continue
                parts=entry.filename.split('/')
                if parts[0]!=ROOT or any(p in ('','.', '..') or '\\' in p for p in parts): raise ValueError('Unsafe source path')
                name='/'.join(parts[1:]); p=PurePosixPath(name)
                if stat.S_IFMT(entry.external_attr>>16) not in (0,stat.S_IFREG): raise ValueError('Nonregular upstream member')
                if p.parts[0]=='enterprise' or (p.parts[0]=='docs' and p.suffix.lower() in MEDIA):
                    omitted.append(name); continue
                if name in files: raise ValueError('Duplicate source path')
                data=z.read(entry); files[name]=sha(data)
                info=tarfile.TarInfo(name); info.size=len(data); info.mode=0o700 if (entry.external_attr>>16)&0o111 else 0o600
                tar.addfile(info,io.BytesIO(data))
            package=json.loads(z.read(ROOT+'/package.json'))
            if package['version']!=VERSION or package['license']!='Apache-2.0': raise ValueError('Unexpected upstream')
    manifest={'name':'OpenMausBot','version':VERSION,'originalZipSHA256':sha(source.read_bytes()),'bundleSHA256':sha((target/'upstream-source.tar.gz').read_bytes()),'files':files,'omitted':omitted}
    (target/'upstream-manifest.json').write_text(json.dumps(manifest,indent=2,sort_keys=True)+'\n')
    print('Original regular files:',len(files),'omitted:',len(omitted))
if __name__=='__main__': make(Path(sys.argv[1]),Path(sys.argv[2]))
