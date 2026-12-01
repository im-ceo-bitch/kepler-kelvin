#!/usr/bin/env python3
"""Install an independent per-user LaunchAgent; never modifies OpenClaw or another Kelvin service."""
import os, plistlib, shutil, subprocess, sys, platform
from pathlib import Path
from kelvin_runtime import default_home, connect

LABEL='ac.kelvin.local-runtime'

def main():
    if sys.platform!='darwin' or os.getuid()==0 or sys.version_info<(3,9):
        raise SystemExit('Requires macOS, Python 3.9+ and a regular logged-in user (no sudo).')
    try: major=int(platform.mac_ver()[0].split('.')[0])
    except ValueError: major=0
    if major<14: raise SystemExit('Native computer control requires macOS 14 or newer.')
    os.umask(0o077)
    home=default_home()
    connect(home).close()
    agents=Path.home()/'Library'/'LaunchAgents'; agents.mkdir(parents=True,exist_ok=True)
    plist=agents/(LABEL+'.plist'); destination=home/'kelvin_runtime.py'; module=home/'autonomy.py'; asc=home/'asc.py'; helper=home/'kelvin-computer'
    domain=f'gui/{os.getuid()}'
    if any(p.exists() or p.is_symlink() for p in (plist,destination,module,asc,helper,*[home/name for name in ('intelligence.py','telegram_account.py','bridge.py','chatgpt_account.py','learning.py','adaptive_learning.py')])):
        raise SystemExit('Runtime files already exist. No files replaced. See the update instructions.')
    if subprocess.run(['/bin/launchctl','print',domain+'/'+LABEL],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode==0:
        raise SystemExit('Existing service detected; no changes made.')
    python=str(Path(sys.executable).resolve())
    if not os.path.isabs(python): raise SystemExit('Python must have an absolute path.')
    source=Path(__file__).resolve().parent
    subprocess.run(['/bin/bash',str(source/'Native'/'build.sh')],check=True)
    for src,dst,mode in [(source/'kelvin_runtime.py',destination,0o600),(source/'autonomy.py',module,0o600),(source/'asc.py',asc,0o600),*[(source/name,home/name,0o600) for name in ('intelligence.py','telegram_account.py','bridge.py','chatgpt_account.py','learning.py','adaptive_learning.py')],(source/'Native'/'build'/'kelvin-computer',helper,0o700)]:
        with src.open('rb') as inp, dst.open('xb') as out: shutil.copyfileobj(inp,out)
        dst.chmod(mode)
    config={'Label':LABEL,'ProgramArguments':[python,'-u',str(destination),'worker'],
            'RunAtLoad':True,'KeepAlive':True,'ThrottleInterval':10,
            'StandardOutPath':str(home/'worker.out.log'),'StandardErrorPath':str(home/'worker.err.log'),
            'ProcessType':'Background','EnvironmentVariables':{'PATH':'/usr/bin:/bin:/usr/sbin:/sbin','PYTHONUNBUFFERED':'1'}}
    with plist.open('xb') as f: plistlib.dump(config,f)
    try:
        subprocess.run(['/bin/launchctl','bootstrap',domain,str(plist)],check=True)
    except subprocess.CalledProcessError:
        raise SystemExit('LaunchAgent not confirmed. Files retained for diagnosis; see README.')
    print('LaunchAgent registered. Verify heartbeat using the status command in README.')

if __name__=='__main__': main()
