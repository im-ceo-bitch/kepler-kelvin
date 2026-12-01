"""Opt-in, isolated subscription-only OpenClaw adapter. No shell, no OAuth token handling.
The installed CLI owns the OAuth flow and credential lifecycle. Unknown contracts fail closed.
"""
import contextlib, json, os, pathlib, re, signal, subprocess, threading, time, pty, select, errno, uuid, argparse, shutil

DEVICE_URL = 'https://auth.openai.com/codex/device'
CODE = re.compile(r'\b[A-Z0-9]{4,5}-[A-Z0-9]{4,5}\b')
MODEL = re.compile(r'openai/[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}\Z')
ANSI = re.compile(r'\x1b\[[0-?]*[ -/]*[@-~]')
MAX_OUTPUT = 512_000

class SafeError(Exception):
    pass

def classify(text):
    s = text.lower()
    if 'device' in s and any(x in s for x in ('disabled','not enabled','turn on','enable device')): return 'DEVICE_AUTH_DISABLED'
    if any(x in s for x in ('429','rate limit','quota','usage limit')): return 'USAGE_LIMIT'
    if any(x in s for x in ('billing','payment required','402')): return 'BILLING_UNAVAILABLE'
    if any(x in s for x in ('401','refresh_failed','unauthorized','invalid_grant')): return 'AUTH_EXPIRED'
    if any(x in s for x in ('403','forbidden','access denied','not eligible')): return 'ACCESS_DENIED'
    if any(x in s for x in ('unknown option','unknown command','invalid choice','unknown method')): return 'CLI_INCOMPATIBLE'
    if any(x in s for x in ('unknown model','no_model','model not found','model unavailable')): return 'MODEL_UNAVAILABLE'
    if any(x in s for x in ('timeout','timed out','econn','enotfound','network')): return 'NETWORK_FAILURE'
    if 'lock' in s or 'ownership' in s: return 'STATE_BUSY'
    return 'CLI_FAILED'

def private_dir(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    if path.is_symlink() or not path.is_dir() or path.stat().st_uid != os.getuid() or path.stat().st_mode & 0o077: raise SafeError('UNSAFE_STORAGE')
    return path

def cli_config(home):
    p=home/'chatgpt-cli.json'
    if not p.exists(): raise SafeError('HOST_OPT_IN_REQUIRED')
    if p.is_symlink() or p.stat().st_uid!=os.getuid() or p.stat().st_mode & 0o077 or p.stat().st_size>8192: raise SafeError('UNSAFE_STORAGE')
    try:
        v=json.loads(p.read_text()); exe=pathlib.Path(v['executable'])
        if not exe.is_absolute() or not exe.is_file() or not os.access(exe,os.X_OK): raise ValueError()
        node=v.get('nodeDirectory')
        if node is not None and (not isinstance(node,str) or not pathlib.Path(node).is_absolute() or ':' in node or not (pathlib.Path(node)/'node').is_file()): raise ValueError()
        return str(exe),node
    except (OSError,KeyError,ValueError,TypeError): raise SafeError('CLI_NOT_FOUND') from None

def oauth_profile(obj):
    rows=obj if isinstance(obj,list) else obj.get('profiles') if isinstance(obj,dict) else None
    if not isinstance(rows,list): raise SafeError('CLI_CONTRACT_UNKNOWN')
    if not rows: raise SafeError('NOT_CONNECTED')
    # Deliberately refuse multiple/ambiguous or API-key profiles. Never return credentials.
    if len(rows)!=1 or not isinstance(rows[0],dict): raise SafeError('PROFILE_AMBIGUOUS')
    row=rows[0]; ident=row.get('profileId',row.get('id')); kind=row.get('type',row.get('credentialType'))
    if not isinstance(ident,str) or not re.fullmatch(r'openai:[A-Za-z0-9_.@:+-]{1,180}',ident) or kind!='oauth': raise SafeError('SUBSCRIPTION_NOT_VERIFIED')
    if row.get('provider','openai')!='openai': raise SafeError('SUBSCRIPTION_NOT_VERIFIED')
    return ident

def models_from(obj):
    rows=obj.get('models') if isinstance(obj,dict) else obj
    if not isinstance(rows,list): raise SafeError('CLI_CONTRACT_UNKNOWN')
    result=[]
    for row in rows:
        if not isinstance(row,dict): continue
        ref=row.get('key',row.get('id',''))
        if isinstance(ref,str) and MODEL.fullmatch(ref) and not any(w in ref.lower() for w in ('image','audio','realtime','tts','embedding','moderation','transcribe','video','live')) and row.get('available') is not False:
            result.append(ref)
    if not result: raise SafeError('MODEL_UNAVAILABLE')
    return list(dict.fromkeys(result))[:80]

def inference_text(obj,model):
    if not isinstance(obj,dict) or obj.get('ok') is not True or obj.get('capability')!='model.run' or obj.get('transport')!='local' or obj.get('provider')!='openai' or obj.get('model') not in (model,model.split('/',1)[1]): raise SafeError('CLI_CONTRACT_UNKNOWN')
    rows=obj.get('outputs')
    if not isinstance(rows,list): raise SafeError('CLI_CONTRACT_UNKNOWN')
    text='\n'.join(x['text'] for x in rows if isinstance(x,dict) and x.get('type') in (None,'text') and isinstance(x.get('text'),str)).strip()
    if not text or len(text.encode())>64_000: raise SafeError('INVALID_MODEL_RESPONSE')
    return text

class Account:
    def __init__(self, home, conf, authorized):
        self.home=home; self.conf=conf; self.authorized=authorized; self.lock=threading.RLock(); self.cancel=threading.Event(); self.thread=None
        self.value={'state':'unknown','code':'NOT_CHECKED','models':[]}; self.proc=None; self.seen=set()
    def update(self, **kw):
        with self.lock: self.value.update(kw)
    def snapshot(self, operation=None):
        with self.lock:
            result=dict(self.value)
            if operation is None or result.get("operation")!=operation: result.pop("reply",None)
            return result
    def storage(self):
        root=private_dir(private_dir(self.home/'chatgpt-accounts')/self.conf['digest']); state=private_dir(root/'state'); user=private_dir(root/'home')
        # Use a fresh HOME plus explicit state/config, not the personal OpenClaw installation.
        return root,state,user
    def env(self):
        (exe,node)=cli_config(self.home); root,state,user=self.storage()
        path=':'.join(dict.fromkeys([str(pathlib.Path(exe).parent),*([node] if node else []),'/opt/homebrew/bin','/usr/local/bin','/usr/bin','/bin','/usr/sbin','/sbin']))
        return exe,root,{'HOME':str(user),'OPENCLAW_HOME':str(user),'OPENCLAW_STATE_DIR':str(state),'OPENCLAW_CONFIG_PATH':str(state/'openclaw.json'),'CODEX_HOME':str(user/'.codex'),'PATH':path,'TERM':'xterm-256color','LANG':'en_US.UTF-8','NO_COLOR':'1'}
    def check(self):
        if self.cancel.is_set() or not self.authorized(): raise SafeError('CANCELLED')
    def stop_process(self,p):
        if p.poll() is None:
            with contextlib.suppress(ProcessLookupError): os.killpg(p.pid,signal.SIGTERM)
            try: p.wait(timeout=3)
            except subprocess.TimeoutExpired:
                with contextlib.suppress(ProcessLookupError): os.killpg(p.pid,signal.SIGKILL)
                p.wait(timeout=3)
    def execute(self,args,timeout=45,prompt=None,interactive=False):
        self.check(); exe,root,env=self.env(); master=slave=None; p=None
        try:
            if interactive:
                master,slave=pty.openpty(); p=subprocess.Popen([exe,*args],cwd=root,env=env,stdin=slave,stdout=slave,stderr=slave,start_new_session=True); os.close(slave);slave=None; fd=master
            else:
                # Separate stderr so JSON stdout is never reconstructed from noisy logs.
                p=subprocess.Popen([exe,*args],cwd=root,env=env,stdin=subprocess.PIPE if prompt is not None else subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.PIPE,start_new_session=True)
                if prompt is not None: p.stdin.write(prompt.encode());p.stdin.close()
                fd=p.stdout.fileno()
            with self.lock:self.proc=p
            end=time.monotonic()+timeout; next_auth=0; out=bytearray(); err=bytearray(); fds={fd:out}
            if not interactive: fds[p.stderr.fileno()]=err
            while fds:
                if self.cancel.is_set(): raise SafeError('CANCELLED')
                if time.monotonic()>=next_auth:
                    self.check(); next_auth=time.monotonic()+2
                if time.monotonic()>=end: raise SafeError('AUTH_TIMEOUT' if interactive else 'NETWORK_FAILURE')
                for source in select.select(list(fds),[],[],0.25)[0]:
                    try: chunk=os.read(source,8192)
                    except OSError as e:
                        if interactive and e.errno==errno.EIO: chunk=b''
                        else: raise
                    if not chunk: fds.pop(source);continue
                    fds[source].extend(chunk)
                    if len(out)+len(err)>MAX_OUTPUT: raise SafeError('CLI_OUTPUT_LIMIT')
                if interactive:
                    clean=ANSI.sub('',out.decode('utf-8','replace'))
                    # Only publish a known device URL and a nearby short code. No raw terminal output/callback.
                    index=clean.find(DEVICE_URL)
                    if index>=0 and self.snapshot().get('state')=='starting':
                        near=clean[max(0,index-160):index+len(DEVICE_URL)+300]; match=CODE.search(near)
                        if match: self.update(state='awaiting',code='DEVICE_AUTH_REQUIRED',deviceCode=match.group(),url=DEVICE_URL)
                    if 'localhost:' in clean.lower() or '127.0.0.1:' in clean or 'paste the redirect' in clean.lower() or 'code#state' in clean.lower():
                        raise SafeError('BROWSER_CALLBACK_REQUIRED')
            p.wait(timeout=3); self.check()
            if p.returncode: raise SafeError(classify((out+err).decode('utf-8','replace')))
            if interactive: return None
            try: return json.loads(out)
            except (ValueError,UnicodeError): raise SafeError('CLI_CONTRACT_UNKNOWN') from None
        finally:
            if p is not None:
                self.stop_process(p)
                for stream in (p.stdin,p.stdout,p.stderr):
                    if stream is not None: stream.close()
            for handle in (master,slave):
                if handle is not None: os.close(handle)
            with self.lock:self.proc=None
    def profile(self):
        obj=self.execute(['models','auth','list','--provider','openai','--json']); ident=oauth_profile(obj)
        row=(obj if isinstance(obj,list) else obj['profiles'])[0]
        email=row.get('email')
        masked=None
        if isinstance(email,str) and re.fullmatch(r'[A-Za-z0-9._%+\-]{1,128}@[A-Za-z0-9.\-]{1,128}',email):
            local,domain=email.split('@'); masked=local[0]+'•••@'+domain
        self.update(account=masked)
        return ident
    def discover(self):
        self.profile()
        models=models_from(self.execute(['models','list','--provider','openai','--json']))
        self.update(state='unverified',code='TEST_REQUIRED',models=models,deviceCode=None,url=None,model=None)
    def test(self,model,prompt=None):
        self.profile()
        if model not in models_from(self.execute(['models','list','--provider','openai','--json'])): raise SafeError('MODEL_UNAVAILABLE')
        result=self.execute(['infer','model','run','--local','--model',model,'--prompt-stdin','--json'],timeout=95,prompt=prompt or 'Reply with exactly: KELVIN_OK')
        reply=inference_text(result,model)
        if prompt is None and reply.strip()!='KELVIN_OK': raise SafeError('INVALID_MODEL_RESPONSE')
        self.update(state='connected',code='VERIFIED',model=model,verifiedAt=time.time(),reply=reply if prompt is not None else None)
    def work(self,action,model,prompt):
        try:
            cli_config(self.home)
            if action=='start':
                # Do not force/overwrite an existing account; explicitly disconnect before switching.
                try: self.profile()
                except SafeError as e:
                    if str(e)!='NOT_CONNECTED': raise
                else: self.discover();return
                self.execute(['models','auth','login','--provider','openai','--method','oauth'],timeout=900,interactive=True)
                self.discover()
            elif action=='inspect': self.discover()
            elif action in ('test','ask'): self.test(model,prompt if action=='ask' else None)
            elif action=='disconnect':
                ident=self.profile()
                self.execute(['models','auth','logout',ident,'--yes'],timeout=45,interactive=True)
                try: self.profile()
                except SafeError as e:
                    if str(e)!='NOT_CONNECTED': raise
                else: raise SafeError('LOGOUT_NOT_VERIFIED')
                self.update(state='disconnected',code='DISCONNECTED',models=[],model=None,verifiedAt=None,account=None)
        except SafeError as e: self.update(state='error' if str(e) not in ('NOT_CONNECTED','CANCELLED') else 'disconnected',code=str(e),reply=None)
        except Exception: self.update(state='error',code='CLI_FAILED',reply=None)
        finally: self.update(deviceCode=None,url=None)
    def request(self,action,model=None,prompt=None,operation=None):
        with self.lock:
            busy=self.thread is not None and self.thread.is_alive()
            if action=='status':
                if not busy:
                    try: cli_config(self.home)
                    except SafeError as e: self.update(state='error',code=str(e),reply=None,deviceCode=None,url=None)
                return self.snapshot(operation)
            if action=='cancel':
                if busy and (operation is None or self.value.get('operation')==operation): self.cancel.set(); self.update(state='cancelling',code='CANCELLING',deviceCode=None,url=None)
                return self.snapshot()
            if busy: raise SafeError('STATE_BUSY')
            if action not in ('start','inspect','test','disconnect','ask'): raise SafeError('INVALID_ACTION')
            if action in ('test','ask') and (not isinstance(model,str) or not MODEL.fullmatch(model)): raise SafeError('MODEL_UNAVAILABLE')
            if action=='ask' and (self.value.get('state')!='connected' or model!=self.value.get('model') or not isinstance(prompt,str) or not prompt.strip() or len(prompt.encode())>4000): raise SafeError('TEST_REQUIRED')
            if action=='ask':
                try: operation=str(uuid.UUID(operation))
                except (ValueError,TypeError,AttributeError): raise SafeError('INVALID_ACTION') from None
                if operation in self.seen: raise SafeError('REQUEST_ALREADY_USED')
                if len(self.seen)>=10000: raise SafeError('REQUEST_LIMIT')
                self.seen.add(operation)
            self.cancel=threading.Event(); self.update(operation=operation,state='starting' if action=='start' else 'checking',code='WORKING',reply=None,deviceCode=None,url=None)
            self.thread=threading.Thread(target=self.work,args=(action,model,prompt),daemon=True); self.thread.start();return self.snapshot(operation)

class Manager:
    def __init__(self,home):self.home=home;self.accounts={}
    def request(self,conf,obj,authorized):
        if not isinstance(obj,dict) or not set(obj)<= {'workspace','action','model','prompt','operation'} or 'action' not in obj: raise SafeError('INVALID_ACTION')
        if not isinstance(obj['action'],str): raise SafeError('INVALID_ACTION')
        scope=conf['digest']
        for old in list(self.accounts):
            if old!=scope: self.accounts[old].cancel.set(); del self.accounts[old]
        if scope not in self.accounts:self.accounts[scope]=Account(self.home,conf,authorized)
        return self.accounts[scope].request(obj['action'],obj.get('model'),obj.get('prompt'),obj.get('operation'))

if __name__=='__main__':
    import kelvin_runtime as k
    parser=argparse.ArgumentParser(description='Explicitly enable the isolated personal ChatGPT adapter on the trusted Mac.')
    parser.add_argument('--executable',required=True);parser.add_argument('--confirm',required=True,action='store_true');args=parser.parse_args()
    exe=pathlib.Path(args.executable).expanduser().resolve(strict=True)
    if not exe.is_file() or not os.access(exe,os.X_OK): raise SystemExit('Invalid OpenClaw executable')
    os.umask(0o077);home=private_dir(k.default_home());p=home/'chatgpt-cli.json'
    if p.exists() or p.is_symlink():raise SystemExit('Already configured; remove the private opt-in file locally before changing executable.')
    node=shutil.which('node')
    with p.open('x') as f:json.dump({'executable':str(exe),'nodeDirectory':str(pathlib.Path(node).resolve().parent) if node else None},f)
    print('Personal ChatGPT subscription adapter enabled. No account has been connected.')
