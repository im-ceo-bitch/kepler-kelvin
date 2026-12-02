#!/usr/bin/env python3
"""Optional Mac-only, current-login LaunchAgent for the existing engineering watch worker.
No Gateway install/restart, no persistent LoginItem, no provider secrets copied.
"""
import argparse, os, pathlib, plistlib, shutil, subprocess, sys
HERE=pathlib.Path(__file__).resolve().parent
AGENTS=HERE.parent/'MultiAgent'/'AgentsUI'
sys.path.insert(0,str(AGENTS)); sys.path.insert(0,str(AGENTS.parent))
import engineering as eng
import server as ui
import team as t

LABEL='com.kelvin.ac.studio-worker'
def main():
    p=argparse.ArgumentParser(); p.add_argument('--home',type=pathlib.Path,required=True); p.add_argument('action',choices=['start','status']); p.add_argument('--authorize-background-worker',action='store_true'); args=p.parse_args()
    t.require(sys.platform=='darwin' and os.getuid()!=0,'Run as the logged-in Mac owner, never root')
    home=t.private_dir(args.home.resolve()); domain='gui/'+str(os.getuid()); target=domain+'/'+LABEL
    if args.action=='status':
        print('Watch lock held:',ui.worker_watching(home)); subprocess.run(['/bin/launchctl','print',target],check=False); return
    t.require(args.authorize_background_worker,'Explicit background worker authorization required')
    t.require(not ui.worker_watching(home),'A watch worker already holds the lock; leave it running')
    t.require(not any(j['queued'] or j['status']=='running' or j['unresolvedRun'] for j in eng.list_jobs(home)['jobs']),'Inspect queued/running/unresolved jobs before starting a new worker')
    # A custom profile/remote gateway environment must be started from its original Terminal.
    t.require(not any(k.startswith('OPENCLAW_') for k in os.environ),'Custom OpenClaw environment detected; use foreground watch in original Terminal')
    path=os.environ.get('PATH',''); python=str(pathlib.Path(sys.executable).resolve())
    t.require(path and all(x.startswith('/') for x in path.split(':')) and shutil.which('openclaw',path=path),'Use the same absolute PATH as the working OpenClaw CLI')
    env={'PATH':path,'HOME':str(pathlib.Path.home()),'USER':os.environ.get('USER',''),'LOGNAME':os.environ.get('LOGNAME','')}
    # Read-only preflight under the exact worker environment, no stdout auth dump.
    r=subprocess.run([python,str(AGENTS/'openclaw_adapter.py'),'--home',str(home),'preflight'],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=150)
    t.require(r.returncode==0,'Worker preflight failed under launch environment; use original Terminal')
    t.require(subprocess.run(['/bin/launchctl','print',target],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode!=0,'Worker label already registered; inspect it instead of replacing')
    private=t.private_dir(home/'desktop-worker'); plist=private/'worker.plist'
    logs=[private/'stdout.log',private/'stderr.log']
    for log in logs:
        if not log.exists() and not log.is_symlink():
            fd=os.open(log,os.O_CREAT|os.O_EXCL|os.O_WRONLY|os.O_NOFOLLOW,0o600); os.close(fd)
        t.private_file(log)
    data={'Label':LABEL,'ProgramArguments':[python,str(AGENTS/'engineering.py'),'--home',str(home),'watch'],'EnvironmentVariables':env,'WorkingDirectory':str(AGENTS),'RunAtLoad':True,'KeepAlive':False,'StandardOutPath':str(logs[0]),'StandardErrorPath':str(logs[1]),'ProcessType':'Background','Umask':0o077}
    t.require(not plist.exists() and not plist.is_symlink(),'Existing local worker plist retained; inspect/remove it manually before a new registration')
    fd=os.open(plist,os.O_CREAT|os.O_EXCL|os.O_WRONLY|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,'wb') as f: plistlib.dump(data,f)
    subprocess.run(['/bin/launchctl','bootstrap',domain,str(plist)],check=True)
    print('Worker registered for this login. Check status and watch lock; no automatic restart on exit.')
if __name__=='__main__':
    try: main()
    except (t.SafeError,OSError,subprocess.SubprocessError) as e: raise SystemExit(str(e) if isinstance(e,t.SafeError) else 'Worker operation failed; inspect local state, do not retry blindly') from None
