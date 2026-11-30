#!/usr/bin/env python3
"""Opt-in, per-user companion listener; does not configure Tailscale or public routing."""
import os,plistlib,subprocess,sys
from pathlib import Path
import kelvin_runtime as k

def main():
    if sys.platform!='darwin' or os.getuid()==0: raise SystemExit('Run as logged-in macOS user.')
    os.umask(0o077);home=k.default_home();agents=Path.home()/'Library/LaunchAgents';label='ac.kelvin.local-companion';plist=agents/(label+'.plist')
    worker=agents/'ac.kelvin.local-runtime.plist'
    with worker.open('rb') as f: args=plistlib.load(f)['ProgramArguments']
    if len(args)!=4 or args[1:]!=['-u',str(home/'kelvin_runtime.py'),'worker'] or not Path(args[0]).is_absolute(): raise SystemExit('Invalid installed worker.')
    with k.contextlib.closing(k.connect(home)) as conn:
        if not k.setting(conn,'bridge_pair'): raise SystemExit('Pair a workspace locally first.')
    if plist.exists() or plist.is_symlink(): raise SystemExit('Companion already installed; no changes.')
    config={'Label':label,'ProgramArguments':[args[0],'-u',args[2],'bridge-serve'],'RunAtLoad':True,'KeepAlive':True,'ThrottleInterval':10,'StandardOutPath':str(home/'bridge.out.log'),'StandardErrorPath':str(home/'bridge.err.log')}
    with plist.open('xb') as f: plistlib.dump(config,f)
    subprocess.run(['/bin/launchctl','bootstrap',f'gui/{os.getuid()}',str(plist)],check=True)
    print('Companion registered on loopback. Private HTTPS setup remains separate.')
if __name__=='__main__':main()
