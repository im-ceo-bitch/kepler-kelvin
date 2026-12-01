"""Opt-in engineering runtime, exact Intel voice profile. No daemon/install into Kelvin.
Use ONLY in a separate restricted macOS account. HOME separation is not a sandbox.
Default: offline synthetic-provider contract check. Live mode explicitly opt-in.
"""
from __future__ import annotations
import argparse
import ipaddress
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from intel_profile import HERE, load_plan, isolated_env, target_ok
from stage_upstream import stage


def run(args):
    if not target_ok():raise RuntimeError('Expected macOS 15.8.x / Intel / Python 3.11.18')
    if not args.restricted_account:raise RuntimeError('Separate restricted test account required')
    uv=shutil.which('uv')
    if not uv:raise RuntimeError('uv unavailable')
    archive=args.archive.expanduser().resolve(strict=True)
    lines=load_plan(archive)
    params=[]
    if args.live:
        if not args.acknowledge_external_provider:raise RuntimeError('External provider approval required')
        for name in ('provider','provider_key_file','token_file','cert','private_key','model','voice'):
            if not getattr(args,name):raise RuntimeError(f'Live option missing: {name}')
        ip=ipaddress.ip_address(args.bind)
        if not isinstance(ip,ipaddress.IPv4Address) or not (ip.is_loopback or (ip.is_private and not ip.is_unspecified and not ip.is_link_local)):
            raise RuntimeError('Use loopback or a specific private LAN address, never a public/wildcard bind')
        for name in ('provider_key_file','token_file','cert','private_key'):
            params.extend(['--'+name.replace('_','-'),str(Path(getattr(args,name)).expanduser().absolute())])
        params.extend(['--provider',args.provider,'--model',args.model,'--voice',args.voice,'--bind',args.bind,'--port',str(args.port)])
        if args.allow_images:params.append('--allow-images')
    with tempfile.TemporaryDirectory(prefix='kelvin-live-direct-') as t:
        root=Path(t);env=isolated_env(root);venv=root/'venv';req=root/'requirements.txt';req.write_text('\n'.join(lines)+'\n')
        def cmd(a):subprocess.run(a,env=env,cwd=root,check=True,timeout=600)
        cmd([uv,'--no-config','venv','--no-project','--python',sys.executable,str(venv)])
        python=str(venv/'bin/python')
        cmd([uv,'--no-config','pip','sync','--python',python,'--no-index','--no-build','--require-hashes',str(req)])
        cmd([uv,'--no-config','pip','check','--python',python])
        runtime=stage(archive,root/'runtime')
        env.update(HOME=str(runtime/'isolated-home'),NEKO_STORAGE_SELECTED_ROOT=str(runtime/'selected-storage'),NEKO_STORAGE_ANCHOR_ROOT=str(runtime/'anchor-storage'),PYTHONNOUSERSITE='1')
        # Do not use -I here because the script directory must be available for
        # adjacent reviewed adapter modules. -s excludes user site packages;
        # the environment is filtered and cwd is the temporary root.
        if args.live:
            print('Starting foreground experimental explicitly selected realtime bridge. Ctrl-C stops it; no auto-start. External audio can incur charges and be retained by provider.',flush=True)
            subprocess.run([python,'-s',str(HERE/'direct_entry.py'),str(runtime),*params],env=env,cwd=root,check=True)
        else:
            subprocess.run([python,'-s',str(HERE/'direct_protocol_smoke.py'),str(runtime)],env=env,cwd=root,check=True,timeout=60)
    print('Temporary runtime removed. No existing Kelvin files changed.',flush=True)

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('archive',type=Path)
    p.add_argument('--restricted-account',action='store_true',required=True)
    p.add_argument('--provider',choices=('openai','gemini'));p.add_argument('--live',action='store_true');p.add_argument('--acknowledge-external-provider',action='store_true')
    for key in ('provider-key-file','token-file','cert','private-key','model','voice'):p.add_argument('--'+key)
    p.add_argument('--bind',default='127.0.0.1');p.add_argument('--port',type=int,default=49021);p.add_argument('--allow-images',action='store_true')
    run(p.parse_args())
