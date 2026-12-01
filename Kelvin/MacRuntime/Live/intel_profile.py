"""Isolated Intel dependency gate for the voice-core candidate (not a server installer)."""
from __future__ import annotations
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import tomllib
from urllib.parse import urlsplit
import zipfile
from stage_upstream import MANIFEST, verify, stage

HERE=Path(__file__).resolve().parent
EXPECTED_CORE=frozenset('annotated-types anyio av backoff cachetools certifi charset-normalizer distro filelock h11 httpcore httpx idna jiter jmespath numpy openai orjson ormsgpack packaging pillow portalocker psutil pydantic pydantic-core pyzmq regex requests sniffio socksio soxr toml tomli tomli-w tornado tqdm typing-extensions typing-inspection urllib3 websocket-client websockets'.split())


def load_plan(archive, manifest_path=HERE/'intel-profile.json'):
    verify(archive)
    data=json.loads(manifest_path.read_text())
    if data['archive_sha256']!=MANIFEST['archive_sha256'] or data['lock_sha256']!=MANIFEST['files']['uv.lock']:raise ValueError('profile source mismatch')
    with zipfile.ZipFile(archive) as z: raw=z.read(MANIFEST['archive_root']+'uv.lock')
    if hashlib.sha256(raw).hexdigest()!=data['lock_sha256']:raise ValueError('lock mismatch')
    lock=tomllib.loads(raw.decode())
    entries=data['profiles']['voice-core-probe']['packages']
    return validate_entries(entries,lock)


def validate_entries(entries, lock):
    by={(p['name'],p.get('version')):p for p in lock['package']}
    seen=set(); lines=[]
    for e in entries:
        name=e['name']; version=e['version']; url=e['url']; digest=e['hash']
        u=urlsplit(url)
        if name in seen or not re.fullmatch(r'[a-z0-9-]+',name) or e['status']!='wheel' or name in {'cryptography','google-auth','google-genai','aiotieba','bilibili-api-dev'}:raise ValueError('invalid core entry')
        if u.scheme!='https' or u.netloc!='files.pythonhosted.org' or u.query or u.fragment or not u.path.endswith('.whl') or not re.fullmatch(r'sha256:[0-9a-f]{64}',digest):raise ValueError('invalid artifact')
        p=by.get((name,version),{})
        if not any(w['url']==url and w['hash']==digest for w in p.get('wheels',[])):raise ValueError('wheel not present in pinned lock')
        seen.add(name);lines.append(f'{name} @ {url} --hash={digest}')
    if seen!=EXPECTED_CORE:raise ValueError('core dependencies incomplete')
    return lines


def target_ok():
    return sys.platform=='darwin' and platform.machine()=='x86_64' and sys.version_info[:3]==(3,11,18) and platform.mac_ver()[0].split('.')[:2]==['15','8']


def isolated_env(root):
    env={k:v for k,v in os.environ.items() if k in ('PATH','LANG','LC_ALL','LC_CTYPE','TMPDIR','SSL_CERT_FILE','SSL_CERT_DIR')}
    home=root/'home';home.mkdir(mode=0o700)
    env.update(HOME=str(home), UV_CACHE_DIR=str(root/'cache'), UV_PYTHON_DOWNLOADS='never', UV_NO_CONFIG='true', OPENBLAS_NUM_THREADS='1', OMP_NUM_THREADS='1', VECLIB_MAXIMUM_THREADS='1')
    return env


def run(archive, *, install=False, smoke=False):
    if not target_ok():raise RuntimeError('Profile is for macOS 15.8.x / Intel / CPython 3.11.18 only.')
    uv=shutil.which('uv')
    if not uv:raise RuntimeError('uv not found')
    lines=load_plan(archive)
    print(f'Pinned voice-core plan: {len(lines)} wheels; full upstream remains blocked by cryptography.',flush=True)
    with tempfile.TemporaryDirectory(prefix='kelvin-live-intel-') as tmp:
        root=Path(tmp); env=isolated_env(root); venv=root/'venv'; req=root/'requirements.txt'
        req.write_text('\n'.join(lines)+'\n')
        def cmd(args, custom_env=env, cwd=root):subprocess.run(args,env=custom_env,cwd=cwd,check=True,timeout=600)
        cmd([uv,'--no-config','venv','--no-project','--python',sys.executable,str(venv)])
        python=str(venv/'bin/python')
        args=[uv,'--no-config','pip','sync','--python',python,'--no-index','--no-build','--require-hashes',str(req)]
        if not install and not smoke:args.append('--dry-run')
        cmd(args)
        if install or smoke:
            cmd([uv,'--no-config','pip','check','--python',python])
            cmd([python,'-I','-c','import numpy, soxr, av, websockets, orjson, zmq; print("PASS: native dependency imports")'])
        if smoke:
            runtime=stage(archive,root/'runtime')
            smoke_env=dict(env,HOME=str(runtime/'isolated-home'),NEKO_STORAGE_SELECTED_ROOT=str(runtime/'selected-storage'),NEKO_STORAGE_ANCHOR_ROOT=str(runtime/'anchor-storage'))
            cmd([python,'-I',str(HERE/'intel_core_smoke.py'),str(runtime)],smoke_env)
    print('Temporary environment removed. No service started; existing Kelvin unchanged.',flush=True)


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('archive',type=Path);p.add_argument('--install-probe',action='store_true',help='install exact wheels in a temporary venv and verify imports');p.add_argument('--restricted-account-smoke',action='store_true',help='execute original upstream imports/DSP ONLY in a separate restricted test account; not a sandbox')
    a=p.parse_args();run(a.archive.expanduser().resolve(strict=True),install=a.install_probe,smoke=a.restricted_account_smoke)

if __name__=='__main__':main()
