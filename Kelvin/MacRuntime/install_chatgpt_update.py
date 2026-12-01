#!/usr/bin/env python3
"""Update only the optional Kelvin companion. No OpenClaw service/config mutation."""
import argparse, hashlib, json, os, pathlib, plistlib, shutil, subprocess, sys, tempfile, time
import kelvin_runtime as k
from chatgpt_account import private_dir

BASE_BRIDGE='90b23cb565cd75485718cd608bfb8e0f509393e2f3b61ad5e454a3db2338c666'
LABEL='ac.kelvin.local-companion'
NAMES=('bridge.py','chatgpt_account.py')

def sha(p): return hashlib.sha256(p.read_bytes()).hexdigest()
def replace(src,dst):
    fd,tmp=tempfile.mkstemp(dir=dst.parent,prefix='.chatgpt-update-')
    try:
        with os.fdopen(fd,'wb') as f: f.write(src.read_bytes()); f.flush(); os.fsync(f.fileno())
        os.replace(tmp,dst)
    finally:
        if os.path.exists(tmp):os.unlink(tmp)
def main():
    parser=argparse.ArgumentParser();parser.add_argument('--confirm',required=True,action='store_true');parser.add_argument('--openclaw',required=True);args=parser.parse_args()
    if sys.platform!='darwin' or os.getuid()==0 or sys.version_info<(3,9):raise SystemExit('Use Python 3.9+ as your regular macOS user, without sudo.')
    os.umask(0o077);home=private_dir(k.default_home());source=pathlib.Path(__file__).resolve().parent
    exe=pathlib.Path(args.openclaw).expanduser().resolve(strict=True)
    if not exe.is_file() or not os.access(exe,os.X_OK):raise SystemExit('OpenClaw executable unavailable; no changes.')
    node=shutil.which('node'); config={'executable':str(exe),'nodeDirectory':str(pathlib.Path(node).resolve().parent) if node else None}
    plist=pathlib.Path.home()/'Library'/'LaunchAgents'/(LABEL+'.plist')
    if not plist.is_file() or plist.is_symlink():raise SystemExit('Install and pair the original private companion before this update. No changes.')
    with plist.open('rb') as f: launch=plistlib.load(f)
    argv=launch.get('ProgramArguments',[])
    if launch.get('Label')!=LABEL or len(argv)!=4 or argv[1:]!=['-u',str(home/'kelvin_runtime.py'),'bridge-serve'] or not pathlib.Path(argv[0]).is_absolute():raise SystemExit('Unknown companion service; no changes.')
    for name in (*NAMES,'chatgpt-cli.json'):
        p=home/name
        if p.is_symlink() or (p.exists() and (not p.is_file() or p.stat().st_uid!=os.getuid() or p.stat().st_mode & 0o077)):raise SystemExit('Unsafe installed file; no changes.')
    if not (home/'bridge.py').is_file() or sha(home/'bridge.py') not in (BASE_BRIDGE,sha(source/'bridge.py')):raise SystemExit('Installed bridge differs from supplied repository base. Merge deliberately; no changes.')
    if (home/'chatgpt_account.py').exists() and sha(home/'chatgpt_account.py')!=sha(source/'chatgpt_account.py'):raise SystemExit('A different ChatGPT adapter is already installed. No changes.')
    if (home/'chatgpt-cli.json').exists() and json.loads((home/'chatgpt-cli.json').read_text())!=config:raise SystemExit('Existing adapter executable differs. Review local configuration; no changes.')
    with k.contextlib.closing(k.connect(home)) as conn:
        if not k.setting(conn,'bridge_pair'):raise SystemExit('Pair your Mac companion first. No changes.')
    # Syntax/import checks without executing an account login or changing the existing service.
    for name in NAMES: compile((source/name).read_bytes(),name,'exec')
    domain=f'gui/{os.getuid()}';service=domain+'/'+LABEL
    if subprocess.run(['/bin/launchctl','print',service],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode!=0:raise SystemExit('Expected running companion not found. No changes.')
    backup=pathlib.Path(tempfile.mkdtemp(prefix='chatgpt-update-backup-',dir=home));backup.chmod(0o700)
    for name in (*NAMES,'chatgpt-cli.json'):
        if (home/name).exists():shutil.copy2(home/name,backup/name)
    # Stop only the companion, never the worker, OpenClaw, or another service.
    subprocess.run(['/bin/launchctl','bootout',service],check=True)
    try:
        for name in NAMES:replace(source/name,home/name)
        if not (home/'chatgpt-cli.json').exists():
            staged=backup/'new-config';staged.write_text(json.dumps(config));replace(staged,home/'chatgpt-cli.json')
        subprocess.run([argv[0],'-B','-c','import bridge'],cwd=home,check=True)
        subprocess.run(['/bin/launchctl','bootstrap',domain,str(plist)],check=True)
        time.sleep(1)
        subprocess.run(['/bin/launchctl','print',service],stdout=subprocess.DEVNULL,check=True)
    except BaseException:
        subprocess.run(['/bin/launchctl','bootout',service],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        for name in (*NAMES,'chatgpt-cli.json'):
            if (backup/name).exists():replace(backup/name,home/name)
            else:(home/name).unlink(missing_ok=True)
        subprocess.run(['/bin/launchctl','bootstrap',domain,str(plist)],check=False)
        raise SystemExit('Companion update not confirmed. Attempted rollback; verify service locally. Backup: '+str(backup))
    print('Companion registered with updated adapter. Verify from iPhone; live auth is not tested. Backup: '+str(backup))
if __name__=='__main__':main()
