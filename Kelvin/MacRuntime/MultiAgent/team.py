#!/usr/bin/env python3
"""Kelvin Block 01: install and connect the original OpenMausBot OSS runtime.
No provider authentication, job scheduler, model driver or agent engine is reimplemented.
"""
import argparse
import contextlib
import fcntl
import hashlib
import http.client
import json
import os
import plistlib
import re
import secrets
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path, PurePosixPath
from urllib.parse import urlencode

VERSION = '0.1.191'
MANIFEST_HASH = '40e6ca1133b861ce86f0695592d2b2c9f0a8e693279d1d3cc2cd55baa3eed3fd'
SOURCE = Path(__file__).resolve().parent
DEFAULT_HOME = Path.home()/'Library'/'Application Support'/'Kelvin'/'MultiAgent'
ID = re.compile(r'[A-Za-z0-9_-]{1,128}\Z')
TOKEN = re.compile(r'[a-f0-9]{64}\Z')
LIMIT = 8*1024*1024

class SafeError(Exception): pass

def require(condition, text):
    if not condition: raise SafeError(text)

def digest(path):
    h=hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda:f.read(1024*1024),b''): h.update(chunk)
    return h.hexdigest()

def private_dir(path):
    path.mkdir(mode=0o700,parents=True,exist_ok=True)
    require(not path.is_symlink() and path.is_dir() and path.stat().st_uid==os.getuid() and not path.stat().st_mode&0o077,'Unsafe private directory: '+str(path))
    return path

def private_file(path):
    require(not path.is_symlink() and path.is_file() and path.stat().st_uid==os.getuid() and not path.stat().st_mode&0o077,'Unsafe private file: '+str(path))
    return path

def read_json(path):
    p=private_file(path)
    require(p.stat().st_size<=LIMIT,'Private JSON too large')
    try: return json.loads(p.read_text())
    except (ValueError,UnicodeError): raise SafeError('Invalid private JSON') from None

def atomic_json(path,value):
    if path.exists() or path.is_symlink(): private_file(path)
    fd,tmp=tempfile.mkstemp(dir=path.parent,prefix='kelvin-')
    try:
        with os.fdopen(fd,'w') as f:
            json.dump(value,f,ensure_ascii=False); f.write('\n'); f.flush(); os.fsync(f.fileno())
        os.replace(tmp,path)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)

@contextlib.contextmanager
def lock(home,name):
    p=home/name
    fd=os.open(p,os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    try:
        st=os.fstat(fd)
        require(stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid() and not st.st_mode&0o077,'Unsafe lock')
        try: fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError: raise SafeError('Another Kelvin team operation is already running') from None
        yield
    finally: os.close(fd)

def manifest(source=SOURCE):
    path=source/'upstream-manifest.json'
    require(digest(path)==MANIFEST_HASH,'Upstream manifest checksum mismatch')
    m=json.loads(path.read_text())
    require(m['version']==VERSION and m['name']=='OpenMausBot','Wrong upstream release')
    return m

@contextlib.contextmanager
def source_bundle(source, m):
    """Use the original bundle or reconstruct the two transport parts privately."""
    original=source/'upstream-source.tar.gz'
    if original.exists() or original.is_symlink():
        require(original.is_file() and not original.is_symlink(),'Invalid upstream bundle')
        require(digest(original)==m['bundleSHA256'],'Upstream source archive checksum mismatch')
        yield original
        return
    parts=[source/('upstream-source.tar.gz.part%02d'%i) for i in (1,2)]
    expected=(18000000,16735460)
    for part,size in zip(parts,expected):
        require(part.is_file() and not part.is_symlink() and part.stat().st_size==size,
                'Missing or invalid source part; apply both update ZIPs: '+part.name)
    with tempfile.TemporaryDirectory(prefix='kelvin-upstream-') as tmp:
        bundle=Path(tmp)/'upstream-source.tar.gz'
        with bundle.open('xb') as out:
            for part in parts:
                with part.open('rb') as inp: shutil.copyfileobj(inp,out)
        require(digest(bundle)==m['bundleSHA256'],'Reassembled upstream source checksum mismatch')
        yield bundle

def safe_member(name):
    p=PurePosixPath(name)
    require(not p.is_absolute() and '\\' not in name and all(x not in ('','.','..') for x in name.split('/')) and p.parts[0]!='enterprise','Unsafe upstream path')
    return p

def extract_source(bundle,destination,m):
    require(digest(bundle)==m['bundleSHA256'],'Upstream source archive checksum mismatch')
    destination.mkdir(mode=0o700)
    seen=set(); total=0
    with tarfile.open(bundle,'r:gz') as tar:
        for item in tar:
            p=safe_member(item.name)
            require(item.isfile() and item.name in m['files'] and item.name not in seen,'Unexpected upstream member')
            total+=item.size
            require(total<=250*1024*1024 and item.size>=0,'Upstream archive size limit exceeded')
            out=destination.joinpath(*p.parts); out.parent.mkdir(mode=0o700,parents=True,exist_ok=True)
            with tar.extractfile(item) as src, out.open('xb') as dst: shutil.copyfileobj(src,dst)
            out.chmod(0o700 if item.mode&0o111 else 0o600)
            require(digest(out)==m['files'][item.name],'Upstream file checksum mismatch: '+item.name)
            seen.add(item.name)
    require(seen==set(m['files']),'Upstream file inventory mismatch')

def verify_source(path,m):
    require(path.is_dir() and not path.is_symlink() and not (path/'enterprise').exists() and not (path/'enterprise').is_symlink(),'Invalid OSS source')
    for name,sha in m['files'].items():
        parts=safe_member(name).parts
        p=path.joinpath(*parts)
        # Check only the source tree, including its root. macOS temporary
        # directories may have a system symlink ancestor (/var -> /private/var).
        parents=p.parents[:len(parts)]
        require(not p.is_symlink() and all(not parent.is_symlink() for parent in parents) and p.is_file() and digest(p)==sha,'Changed upstream file: '+name)

def binary(path):
    p=Path(path).expanduser().resolve(strict=True)
    require(p.is_file() and os.access(p,os.X_OK),'Executable unavailable')
    return str(p)

def env_for(node,home,port):
    # Never inherit OMB cloud, test or provider tokens, or NODE_OPTIONS. CLI sign-ins remain provider-managed.
    env={k:os.environ[k] for k in ('HOME','USER','LOGNAME','LANG','LC_ALL','TMPDIR','TZ') if k in os.environ}
    env['PATH']=os.pathsep.join(dict.fromkeys([str(Path(node).parent),'/opt/homebrew/bin','/usr/local/bin','/usr/bin','/bin','/usr/sbin','/sbin']))
    env.update(OMB_DATA_DIR=str(home/'data'),OMB_PORT=str(port),OMB_WEBHOOK_PORT=str(port+1),OMB_LAN='0',OMB_LOOPBACK_TRUST='service',OMB_DEV_TRUST_LOCAL_BROWSER='0',OMB_SAFETY_FLOOR='1',OMB_TURNS_MAX_RUNNING='1',OMB_ENGINE_PRESTART='0',OMB_AI_CHECKS='0',OMB_HELPER_INSTANCE='',OMB_WARM_SUMMARY='0',OMB_HOOKS='0',OMB_SKIP_HOOKS='1')
    return env

def call(port,path,method='GET',body=None,token=None,headers=None,timeout=8):
    require(path.startswith('/api/') and not path.startswith('//'),'Invalid local API path')
    conn=http.client.HTTPConnection('127.0.0.1',port,timeout=timeout)
    hdr={'Accept':'application/json','Content-Type':'application/json','Origin':f'http://127.0.0.1:{port}'}
    if token: hdr['Authorization']='Bearer '+token
    if headers: hdr.update(headers)
    try:
        conn.request(method,path,body=None if body is None else json.dumps(body,ensure_ascii=False).encode(),headers=hdr)
        r=conn.getresponse(); raw=r.read(LIMIT+1)
        require(len(raw)<=LIMIT,'Upstream response too large')
        require(200<=r.status<300,f'Upstream HTTP {r.status}; no retry (a POST may already have been accepted)')
        result=json.loads(raw)
        require(isinstance(result,dict),'Unexpected upstream response')
        return result
    except (OSError,http.client.HTTPException,ValueError): raise SafeError('Local upstream unavailable or response invalid; no automatic retry') from None
    finally: conn.close()

def settings(home):
    v=read_json(home/'install.json')
    require(isinstance(v,dict) and v.get('version')==VERSION and isinstance(v.get('port'),int) and 1024<=v['port']<=65534 and isinstance(v.get('node'),str) and Path(v['node']).is_absolute(),'Invalid installation metadata')
    return v

def version_cmd(exe,env):
    return subprocess.check_output([exe,'--version'],env=env,timeout=30,text=True).strip()

def install(home,node,pnpm,port):
    require(sys.platform=='darwin' and os.getuid()!=0,'Install as a regular macOS user, without sudo')
    require(1024<=port<=65534,'Port outside safe range')
    node,pnpm=binary(node),binary(pnpm)
    env=env_for(node,home,port)
    require(re.match(r'^v24\.',version_cmd(node,env)),'Node.js 24 required for this release')
    env['PATH']=str(Path(pnpm).parent)+os.pathsep+env['PATH']
    require(version_cmd(pnpm,env)=='10.33.0','pnpm 10.33.0 required by upstream lockfile')
    with lock(home,'install.lock'):
        require(not any(p.exists() or p.is_symlink() for p in (home/'source',home/'install.json',home/'team.py',home/'upstream-manifest.json',home/'data')),'Installation already exists; no overwrite or migration')
        m=manifest(); temp=Path(tempfile.mkdtemp(dir=home,prefix='stage-'))
        created=[]
        try:
            source=temp/'source'
            with source_bundle(SOURCE,m) as bundle: extract_source(bundle,source,m)
            # Upstream lockfile is used unchanged; install the root workspace dependencies (including provider-side dev imports).
            env.update(CI='1',ELECTRON_SKIP_BINARY_DOWNLOAD='1',COREPACK_ENABLE_AUTO_PIN='0')
            subprocess.run([pnpm,'--filter','openmausbot','install','--frozen-lockfile','--ignore-scripts'],cwd=source,env=env,check=True)
            verify_source(source,m)
            require((source/'node_modules'/'zod').exists(),'Dependencies not installed')
            os.rename(source,home/'source'); created.append(home/'source')
            for name in ('team.py','upstream-manifest.json'):
                dst=home/name
                with dst.open('xb') as f: f.write((SOURCE/name).read_bytes())
                dst.chmod(0o600); created.append(dst)
            data=private_dir(home/'data'); created.append(data)
            # Original configuration schema; ask-by-default, no automated local computer tools or implicit model helper.
            atomic_json(data/'config.json',{'newBotDefaults':{'profile':{'approvalMode':'ask','computer':'off','browser':False,'composio':False,'alwaysAllow':[],'helperModel':False}},'safetyFloor':{'enabled':True},'features':{'browser':False,'sharedComputers':False}})
            atomic_json(home/'install.json',{'version':VERSION,'node':node,'port':port}); created.append(home/'install.json')
        except BaseException:
            for p in reversed(created):
                if p.is_dir(): shutil.rmtree(p)
                else: p.unlink(missing_ok=True)
            raise
        finally: shutil.rmtree(temp,ignore_errors=True)
    return {'state':'installed','version':VERSION,'port':port,'runtimeStarted':False}

def occupied(port):
    with socket.socket(socket.AF_INET,socket.SOCK_STREAM) as s:
        s.settimeout(0.3)
        return s.connect_ex(('127.0.0.1',port))==0

def health(home):
    c=settings(home); port=c['port']; state=read_json(home/'process.json')
    require(isinstance(state,dict) and type(state.get('pid')) is int and state['pid']>0,'Invalid runtime process identity')
    h=call(port,'/api/health'); edition=call(port,'/api/edition')
    require(h.get('app')=='openmausbot' and h.get('version')==VERSION and h.get('pid')==state.get('pid') and edition.get('edition')=='oss','Unexpected server identity or edition')
    return {'state':'ready','version':VERSION,'edition':'oss','port':port,'pid':h['pid']}

def serve(home,pair_owner=False):
    c=settings(home); node=binary(c['node']); port=c['port']; data=private_dir(home/'data')
    with lock(home,'serve.lock'):
        verify_source(home/'source',manifest(home))
        require(not occupied(port) and not occupied(port+1),'Configured ports are occupied; no process was stopped')
        env=env_for(node,home,port); token=secrets.token_urlsafe(32)
        env['OMB_CLI_OWNER_STDIN']='1'
        child=subprocess.Popen([node,'--experimental-strip-types','server/index.ts'],cwd=home/'source',env=env,stdin=subprocess.PIPE,start_new_session=True)
        stop=[False]
        def stopping(*_): stop[0]=True
        old={sig:signal.signal(sig,stopping) for sig in (signal.SIGTERM,signal.SIGINT)}
        try:
            child.stdin.write((token+'\n').encode()); child.stdin.flush(); child.stdin.close()
            atomic_json(home/'process.json',{'pid':child.pid})
            deadline=time.monotonic()+90
            while not stop[0] and child.poll() is None:
                try:
                    h=health(home); break
                except SafeError:
                    if time.monotonic()>=deadline: raise SafeError('Upstream failed readiness checks')
                    time.sleep(0.5)
            else: raise SafeError('Upstream exited before readiness')
            if pair_owner:
                owner=home/'owner-session.json'
                require(not owner.exists() and not owner.is_symlink(),'Owner session already exists; no new pairing')
                opened=call(port,'/api/auth/pairing','POST',{'scopes':['admin','client']},headers={'x-openmausbot-cli-owner':token})
                require(isinstance(opened.get('code'),str),'Pairing code missing')
                paired=call(port,'/api/auth/pair','POST',{'code':opened['code'],'label':'Kelvin local owner'})
                require(isinstance(paired.get('token'),str) and paired['token'] and {'admin','client'}.issubset(set(paired.get('session',{}).get('scopes',[]))),'Owner session was not issued with expected scopes')
                atomic_json(owner,{'token':paired['token'],'sessionId':paired['session'].get('id')})
            del token
            print(json.dumps(h),flush=True)
            while not stop[0] and child.poll() is None: time.sleep(0.5)
            if not stop[0]: raise SafeError('Upstream exited; inspect local logs before restarting')
        finally:
            if child.poll() is None:
                with contextlib.suppress(ProcessLookupError): os.killpg(child.pid,signal.SIGTERM)
                try: child.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    with contextlib.suppress(ProcessLookupError): os.killpg(child.pid,signal.SIGKILL)
                    child.wait()
            (home/'process.json').unlink(missing_ok=True)
            for sig,handler in old.items(): signal.signal(sig,handler)

def owner_revoke(home):
    health(home); path=home/'owner-session.json'; session=read_json(path)
    require(isinstance(session,dict) and isinstance(session.get('token'),str) and session['token'].startswith('omb_sess_'),'Invalid owner session')
    result=call(settings(home)['port'],'/api/auth/logout','POST',{},token=session['token'])
    require(result.get('ok') is True,'Owner logout not confirmed')
    path.unlink(); return {'state':'owner-revoked'}

LABEL='ac.kelvin.multi-agent'

def launch_agent(home,enable):
    require(sys.platform=='darwin' and os.getuid()!=0,'Run as a regular macOS user')
    settings(home); agents=Path.home()/'Library'/'LaunchAgents'
    agents.mkdir(mode=0o700,parents=True,exist_ok=True)
    require(not agents.is_symlink() and agents.stat().st_uid==os.getuid(),'Unsafe LaunchAgents directory')
    file=agents/(LABEL+'.plist'); domain='gui/'+str(os.getuid()); target=domain+'/'+LABEL
    expected=[str(Path(sys.executable).resolve()),'-u',str(home/'team.py'),'--home',str(home),'serve']
    if enable:
        require(not file.exists() and not file.is_symlink(),'Service definition exists; no overwrite')
        require(not occupied(settings(home)['port']) and not occupied(settings(home)['port']+1),'Stop the foreground team runtime first')
        require(subprocess.run(['/bin/launchctl','print',target],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode!=0,'Service already loaded')
        private_file(home/'team.py')
        config={'Label':LABEL,'ProgramArguments':expected,'RunAtLoad':True,'KeepAlive':False,'ProcessType':'Background','StandardOutPath':str(home/'team.out.log'),'StandardErrorPath':str(home/'team.err.log'),'ThrottleInterval':30}
        for name in ('team.out.log','team.err.log'):
            path=home/name
            if path.exists() or path.is_symlink(): private_file(path)
            else:
                with path.open('xb'): pass
        with file.open('xb') as f: plistlib.dump(config,f)
        try: subprocess.run(['/bin/launchctl','bootstrap',domain,str(file)],check=True)
        except BaseException:
            # The file is ours; do not remove an existing unrelated service or process.
            file.unlink(missing_ok=True); raise
        return {'state':'registered','ready':False,'label':LABEL}
    private_file(file)
    with file.open('rb') as f: config=plistlib.load(f)
    require(config.get('Label')==LABEL and config.get('ProgramArguments')==expected,'Service does not match Kelvin team installation')
    if subprocess.run(['/bin/launchctl','print',target],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode==0:
        subprocess.run(['/bin/launchctl','bootout',target],check=True)
    file.unlink(); return {'state':'service-disabled','dataRetained':True}

def roster(home):
    health(home); result=call(settings(home)['port'],'/api/bots?messages=0')
    require(isinstance(result.get('bots'),list),'Upstream roster unavailable')
    return result['bots']

def registrations(home):
    f=private_dir(home/'data')/'external-runtimes.json'
    if not f.exists() and not f.is_symlink(): return f,{}
    r=read_json(f); require(isinstance(r,dict),'Invalid external registration file')
    return f,r

def checked_id(value):
    require(isinstance(value,str) and ID.fullmatch(value),'Invalid bot or thread ID'); return value

def bind(home,bot,thread):
    checked_id(bot); checked_id(thread)
    row=next((x for x in roster(home) if x.get('id')==bot),None)
    require(row and not row.get('hidden') and any(t.get('threadId')==thread and t.get('archivedAt') is None for t in row.get('tasks',[])),'Choose an existing visible bot and its active thread')
    with lock(home,'binding.lock'):
        f,r=registrations(home)
        require(not r,'Existing external registrations; refusing to overwrite. Explicitly revoke Kelvin binding first.')
        require(not (home/'binding.json').exists() and not (home/'binding.json').is_symlink(),'Kelvin binding already exists')
        token=secrets.token_hex(32)
        atomic_json(f,{bot:{'token':token,'threadId':thread}})
        try:
            call(settings(home)['port'],'/api/internal/agents',token=token)
            atomic_json(home/'binding.json',{'botId':bot,'threadId':thread})
        except BaseException:
            atomic_json(f,{})
            raise
    return {'state':'bound','botId':bot,'threadId':thread}

def bound(home):
    b=read_json(home/'binding.json'); bot,thread=checked_id(b.get('botId')),checked_id(b.get('threadId'))
    _,r=registrations(home); e=r.get(bot)
    require(isinstance(e,dict) and e.get('threadId')==thread and isinstance(e.get('token'),str) and TOKEN.fullmatch(e['token']),'Kelvin capability revoked or changed')
    return bot,thread,e['token']

def revoke(home):
    with lock(home,'binding.lock'):
        b=read_json(home/'binding.json'); bot=checked_id(b.get('botId')); thread=checked_id(b.get('threadId'))
        f,r=registrations(home)
        if bot in r:
            require(r[bot].get('threadId')==thread,'Binding differs; refusing to revoke another runtime')
            del r[bot]; atomic_json(f,r)
        (home/'binding.json').unlink()
    return {'state':'revoked'}

def peer_call(home,path,method='GET',body=None):
    health(home); _,_,token=bound(home)
    return call(settings(home)['port'],path,method,body,token,timeout=30)

def coordinate(home,ids,message):
    require(1<=len(ids)<=4 and len(set(ids))==len(ids),'Choose 1–4 distinct agents')
    for x in ids: checked_id(x)
    message=message.strip(); require(1<=len(message)<=8000,'Task must contain 1–8000 characters')
    peers=peer_call(home,'/api/internal/agents')
    require(isinstance(peers.get('bots'),list),'Invalid peer roster')
    visible={r.get('id') for r in peers['bots'] if isinstance(r,dict)}
    require(set(ids)<=visible,'One or more agents are unavailable to Kelvin')
    return peer_call(home,'/api/internal/coordinate-bots','POST',{'botIds':ids,'message':message,'thread':'standing','reply':'resume'})

def mcp(home):
    health(home); bot,thread,token=bound(home); c=settings(home)
    call(c['port'],'/api/internal/agents',token=token)
    source=home/'source'; m=manifest(home)
    verify_source(source,m)
    proxy=source/'server'/'drivers'/'agents-proxy.ts'
    require(digest(proxy)==m['files']['server/drivers/agents-proxy.ts'],'Original MCP proxy changed')
    env=env_for(c['node'],home,c['port']); env.update(OMB_HARNESS_URL=f"http://127.0.0.1:{c['port']}",OMB_BOT_ID=bot,OMB_THREAD_ID=thread,OMB_COMMS_TOKEN=token,OMB_EXTERNAL_RUNTIME='1',OMB_SKILL_BURGER='0',OMB_MEMORY_ENABLED='0',OMB_TEAMMATE_SKILLS='0',OMB_LOCAL_VM='0')
    os.chdir(source); os.execve(c['node'],[c['node'],'--experimental-strip-types',str(proxy)],env)

def main(argv=None):
    os.umask(0o077)
    p=argparse.ArgumentParser(description=__doc__); p.add_argument('--home',type=Path,default=DEFAULT_HOME)
    sub=p.add_subparsers(dest='command',required=True)
    i=sub.add_parser('install'); i.add_argument('--node',required=True); i.add_argument('--pnpm',required=True); i.add_argument('--port',type=int,default=18879); i.add_argument('--confirm',action='store_true',required=True)
    s=sub.add_parser('serve'); s.add_argument('--pair-owner',action='store_true')
    sub.add_parser('status'); sub.add_parser('roster'); sub.add_parser('peers'); sub.add_parser('mcp'); sub.add_parser('verify')
    for cmd in ('owner-revoke','service-enable','service-disable'):
        q=sub.add_parser(cmd); q.add_argument('--confirm',action='store_true',required=True)
    b=sub.add_parser('bind'); b.add_argument('bot'); b.add_argument('thread'); b.add_argument('--confirm',action='store_true',required=True)
    r=sub.add_parser('revoke'); r.add_argument('--confirm',action='store_true',required=True)
    d=sub.add_parser('delegate'); d.add_argument('bots',nargs='+'); d.add_argument('--confirm',action='store_true',required=True)
    a=sub.add_parser('assignment'); a.add_argument('id',nargs='?')
    args=p.parse_args(argv)
    try:
        require(not args.home.expanduser().is_symlink(),'Unsafe runtime directory')
        home=private_dir(args.home.expanduser().absolute())
        cmd=args.command
        if cmd=='install': result=install(home,args.node,args.pnpm,args.port)
        elif cmd=='serve': serve(home,args.pair_owner); return 0
        elif cmd=='status': result=health(home)
        elif cmd=='verify':
            m=manifest(home); verify_source(home/'source',m); result={'state':'verified','files':len(m['files']),'version':VERSION}
        elif cmd=='owner-revoke': result=owner_revoke(home)
        elif cmd=='service-enable': result=launch_agent(home,True)
        elif cmd=='service-disable': result=launch_agent(home,False)
        elif cmd=='roster':
            result={'bots':[{'id':b.get('id'),'name':b.get('name'),'modelSelection':b.get('modelSelection'),'threads':[{'id':t.get('threadId'),'archived':t.get('archivedAt') is not None} for t in b.get('tasks',[])]} for b in roster(home)]}
        elif cmd=='bind': result=bind(home,args.bot,args.thread)
        elif cmd=='revoke': result=revoke(home)
        elif cmd=='peers': result=peer_call(home,'/api/internal/agents')
        elif cmd=='delegate': result=coordinate(home,args.bots,sys.stdin.read(8001))
        elif cmd=='assignment': result=peer_call(home,'/api/internal/assignment-status'+('?' + urlencode({'id':checked_id(args.id)}) if args.id else ''))
        else: mcp(home); return 0
        print(json.dumps(result,ensure_ascii=False)); return 0
    except (SafeError,OSError,subprocess.SubprocessError,ValueError,KeyError,TypeError) as e:
        # No upstream response bodies or process environments in errors.
        msg=str(e) if isinstance(e,SafeError) else 'Operation failed; inspect local runtime or install output. No automatic retry.'
        print(json.dumps({'state':'error','error':msg},ensure_ascii=False),file=sys.stderr); return 1

if __name__=='__main__': sys.exit(main())
