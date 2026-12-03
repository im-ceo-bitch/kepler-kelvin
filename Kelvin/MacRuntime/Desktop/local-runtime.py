#!/usr/bin/env python3
"""Packaged Studio bootstrap. No OpenClaw writes, provider login or automatic probes.
Only starts Kelvin-owned loopback services, using an existing private Tailscale route.
The one-time pairing receipt is private on disk until the native client acknowledges it.
"""
import hashlib, http.client, json, os, shutil, socket, subprocess, sys, time
from pathlib import Path
HERE=Path(__file__).resolve().parent
A=HERE/'AgentsUI' if (HERE/'AgentsUI').is_dir() else HERE.parent/'MultiAgent'/'AgentsUI'
sys.path[:0]=[str(A),str(A.parent)]
import team as t
import server as ui
from openclaw_adapter import CLI
PORT=8791
HOME=Path.home()/'Library'/'Application Support'/'Kelvin'/'OpenClawStudio'
VERSION=1

def route():
    exe=Path('/Applications/Tailscale.app/Contents/MacOS/Tailscale')
    if not exe.is_file(): exe=shutil.which('tailscale')
    t.require(exe,'Tailscale not found. Connect the existing private network first.')
    try:
        status=json.loads(subprocess.check_output([str(exe),'status','--json'],stderr=subprocess.DEVNULL,timeout=10))
        serve=json.loads(subprocess.check_output([str(exe),'serve','status','--json'],stderr=subprocess.DEVNULL,timeout=10))
        host=status['Self']['DNSName'].rstrip('.').lower(); key=host+':443'
        t.require(status.get('BackendState')=='Running' and host.endswith('.ts.net'),'Tailscale is not connected')
        t.require(not serve.get('AllowFunnel',{}).get(key),'Public Funnel must be disabled')
        target=serve.get('Web',{}).get(key,{}).get('Handlers',{}).get('/',{}).get('Proxy')
        t.require(target in ('http://127.0.0.1:8791','http://localhost:8791'),'Existing private HTTPS route to port 8791 not found; no network settings changed')
        return 'https://'+host
    except (ValueError,KeyError,TypeError,OSError,subprocess.SubprocessError): raise t.SafeError('Cannot verify existing private Tailscale HTTPS route') from None

def listening():
    with socket.socket() as sock:
        sock.settimeout(.5); return sock.connect_ex(('127.0.0.1',PORT))==0

def snapshot(origin,token):
    c=http.client.HTTPConnection('127.0.0.1',PORT,timeout=4)
    try:
        c.request('POST','/api/desktop',json.dumps({'op':'desktop-snapshot','body':{}}),{'Authorization':'Bearer '+token,'Origin':origin,'Content-Type':'application/json'})
        r=c.getresponse(); raw=r.read(4_000_001)
        if r.status!=200 or len(raw)>4_000_000: return False
        d=json.loads(raw); return d.get('backend')=='openclaw' and d.get('unifiedVersion')==VERSION and d.get('monitorVersion')==1
    except (OSError,ValueError,http.client.HTTPException): return False
    finally: c.close()

def stage_runtime(home):
    # Running services must not rely on a mounted DMG or an app that Finder may replace.
    import tempfile
    source=HERE
    t.require((source/'dist'/'index.html').is_file() and (source/'AgentsUI'/'server.py').is_file(),'Bundled Studio runtime incomplete; use unified build')
    paths=[source/'team.py',source/'manage.py',source/'local-runtime.py']
    paths += [source/'AgentsUI'/name for name in ('server.py','openclaw_adapter.py','engineering.py')]
    paths += sorted(p for p in (source/'dist').rglob('*') if p.is_file())
    fingerprint=hashlib.sha256()
    for path in paths:
        t.require(path.is_file() and not path.is_symlink() and path.resolve().is_relative_to(source.resolve()),'Unsafe runtime bundle')
        fingerprint.update(str(path.relative_to(source)).encode()+b'\0'+t.digest(path).encode()+b'\0')
    root=t.private_dir(home/'runtime-versions'); dest=root/fingerprint.hexdigest()[:24]
    if not dest.exists():
        temp=Path(tempfile.mkdtemp(prefix='stage-',dir=root))
        try:
            for path in paths:
                out=temp/path.relative_to(source); out.parent.mkdir(parents=True,exist_ok=True); shutil.copyfile(path,out); os.chmod(out,0o600)
            os.rename(temp,dest)
        finally:
            if temp.exists(): shutil.rmtree(temp)
    t.private_dir(dest)
    for path in paths:
        out=t.private_file(dest/path.relative_to(source))
        t.require(out.resolve().is_relative_to(dest.resolve()) and t.digest(out)==t.digest(path),'Staged runtime changed; no process started')
    return dest

def launch(home,script,args,log):
    p=home/log
    if not p.exists() and not p.is_symlink():
        fd=os.open(p,os.O_CREAT|os.O_EXCL|os.O_WRONLY|os.O_NOFOLLOW,0o600); os.close(fd)
    t.private_file(p)
    with p.open('ab') as f:
        return subprocess.Popen([sys.executable,str(script),'--home',str(home),*args],stdin=subprocess.DEVNULL,stdout=f,stderr=f,start_new_session=True,cwd=str(script.parent),close_fds=True)

def credential(home,origin,provided):
    conf=home/'agents-ui-pair.json'; receipt=home/'desktop-pairing-receipt.json'
    if conf.exists() or conf.is_symlink():
        c=t.read_json(conf); t.require(c.get('origin')==origin,'Existing Studio pairing uses a different origin; no rotation performed')
        if not provided and receipt.exists(): provided=t.read_json(receipt).get('token','')
        t.require(isinstance(provided,str) and ui.TOKEN.fullmatch(provided) and hashlib.sha256(provided.encode()).hexdigest()==c.get('digest'),'Existing Studio pairing: enter its existing code in Connections; no rotation performed')
        return provided
    t.require(not listening(),'Port 8791 is occupied; no pairing created')
    token=ui.pair(home,origin)
    t.atomic_json(receipt,{'token':token,'origin':origin})
    return token

def setup(home,request):
    with t.lock(home,'unified-setup.lock'):
        CLI().rpc('health')
        origin=route(); token=credential(home,origin,request.get('token',''))
        if listening():
            t.require(snapshot(origin,token),'Port 8791 already in use by an older or different service. No process was stopped.')
        else:
            runtime=stage_runtime(home); dist=runtime/'dist'
            proc=launch(home,runtime/'AgentsUI'/'server.py',['serve','--backend','openclaw','--dist',str(dist),'--port',str(PORT)],'unified-server.log')
            for _ in range(30):
                if snapshot(origin,token): break
                t.require(proc.poll() is None,'Kelvin Studio service exited; inspect unified-server.log locally')
                time.sleep(.25)
            else: raise t.SafeError('Studio did not respond in time; no duplicate process started')
        return {'ok':True,'origin':origin,'token':token}

def acknowledge(home,request):
    p=home/'desktop-pairing-receipt.json'
    if p.exists():
        r=t.read_json(p)
        if r.get('token')==request.get('token'): p.unlink()
    return {'ok':True}

def worker(home):
    import engineering as eng
    with t.lock(home,'unified-setup.lock'):
        if ui.worker_watching(home): return {'ok':True}
        t.require(not any(j['queued'] or j['status']=='running' or j['unresolvedRun'] for j in eng.list_jobs(home)['jobs']),'Existing queued or unresolved jobs need local review; worker not started')
        CLI().rpc('health')
        # Host checks actual Mac/Xcode capabilities before any new work is admitted.
        host=eng.Host()
        host.command([host.xcrun,'simctl','list','devices','available','-j'])
        runtime=stage_runtime(home)
        proc=launch(home,runtime/'AgentsUI'/'engineering.py',['watch'],'unified-worker.log')
        for _ in range(20):
            if ui.worker_watching(home): return {'ok':True}
            t.require(proc.poll() is None,'Worker exited; inspect unified-worker.log locally')
            time.sleep(.25)
        raise t.SafeError('Worker lock not confirmed; no duplicate process started')

def engineering_action(home,request):
    import engineering as eng
    import openclaw_adapter as a
    action=request['action']
    host=eng.Host()
    if action=='devices':
        data=json.loads(host.command([host.xcrun,'simctl','list','devices','available','-j']))
        return {'ok':True,'devices':[{'id':x['udid'],'name':x['name']+' · '+runtime.split('.')[-1]} for runtime,rows in data['devices'].items() if 'iOS' in runtime for x in rows if x.get('isAvailable') is True and 'iPhone' in x.get('name','')]}
    if action=='review':
        path=eng.job_dir(home,request.get('id')); row=eng.state(path)
        t.require(row['status']=='awaiting-approval','No current patch to approve')
        p=t.private_file(path/f"plan-{row['iteration']}.json"); digest=t.digest(p); plan=t.read_json(p)
        import difflib
        diffs=[]
        for rel,value in plan['files'].items():
            t.require(rel in row['files'],'Unexpected file in proposal')
            target=eng.source_path(path/'worktree',rel)
            t.require(t.digest(target)==value['sha256'],'Source changed since proposal')
            diffs.extend(difflib.unified_diff(target.read_text().splitlines(keepends=True),value['text'].splitlines(keepends=True),fromfile='a/'+rel,tofile='b/'+rel))
        diff=''.join(diffs)
        t.require(diff and len(diff.encode())<=200000 and digest==t.digest(p),'Proposal too large or changed; no approval')
        return {'ok':True,'diff':diff,'sha256':digest}
    if action=='resume':
        path=eng.job_dir(home,request.get('id'))
        with t.lock(path,'control.lock'):
            row=eng.state(path)
            t.require(not (path/'stop').exists() and row['status'] not in eng.TERMINAL and row['status']!='running' and not row.get('activeRun'),'Job cannot safely resume')
            (path/'pause').unlink(missing_ok=True)
        return {'ok':True}
    workflow=eng.Workflow(home,host,eng.Model(a.Studio(home)))
    if action=='create-job':
        t.require(request.get('authorized')=='yes','Explicit test build and model-data authorization required')
        repo=Path(request['repo']).expanduser()
        files=[x.strip() for x in request['files'].splitlines() if x.strip()]
        route=json.loads(request.get('route') or '[{"name":"launch","taps":[]}]')
        job=workflow.create(repo,request['udid'],request['designer'],request['developer'],request['goal'],files,route,int(request['iterations']))
        return {'ok':True,'jobId':job['id']}
    if action=='approve':
        t.require(request.get('authorized')=='yes','Explicit local approval required')
        workflow.approve(request.get('id'),request.get('sha256'))
        return {'ok':True}
    raise t.SafeError('Unknown local engineering action')

def main():
    os.umask(0o077)
    try:
        t.require(sys.platform=='darwin' and os.getuid()!=0,'Run Kelvin as the ordinary Mac owner')
        home=t.private_dir(HOME); request=json.loads(sys.stdin.read(65536) or '{}'); action=request.get('action')
        if action=='setup': result=setup(home,request)
        elif action=='ack': result=acknowledge(home,request)
        elif action=='worker': result=worker(home)
        elif action in ('devices','review','resume','create-job','approve'): result=engineering_action(home,request)
        else: raise t.SafeError('Unknown local setup action')
    except (t.SafeError,OSError,ValueError,TypeError,KeyError,subprocess.SubprocessError) as e:
        result={'ok':False,'error':str(e) if isinstance(e,t.SafeError) else 'Local setup unavailable; no OpenClaw configuration changed'}
    print(json.dumps(result),flush=True)
if __name__=='__main__': main()
