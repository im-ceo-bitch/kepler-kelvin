"""Opt-in narrow adapter to the existing local OpenClaw Gateway. No runtime installs,
provider login, shell execution, credential copying or generic RPC exposed to clients.
Only explicitly managed chat-only specialists are admitted. Unknown contracts fail closed.
"""
import hashlib, json, os, re, shutil, subprocess, time, uuid
from pathlib import Path
import sys
sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
import team as t

MODEL = re.compile(r'openai/gpt-[A-Za-z0-9][A-Za-z0-9._-]{0,100}\Z')
AGENT = re.compile(r'kelvin-studio-[a-f0-9]{16}\Z')
SHAPES = {'circle','blob','pebble','squircle','tablet','wedge','hex','cloud','teardrop','square','triangle','hexagon'}
INSTANCE = 'openclaw-chatgpt'
RPC = {'health','config.get','config.patch','agents.list','models.list','chat.history','chat.send','chat.abort','agent.wait'}

def require(ok, message): t.require(ok,message)
def string(v, n):
    require(isinstance(v,str) and bool(v.strip()) and len(v.encode())<=n and '\x00' not in v,'Invalid text')
    return v.strip()
def model_ok(v): return isinstance(v,str) and MODEL.fullmatch(v) and 'codex' not in v.lower() and not any(x in v.lower() for x in ('audio','realtime','tts','image','embedding','transcribe','moderation'))

def profile_id(data):
    rows=data if isinstance(data,list) else data.get('profiles') if isinstance(data,dict) else None
    require(isinstance(rows,list) and len(rows)==1,'Exactly one existing OpenAI OAuth profile is required; inspect on Mac')
    row=rows[0]; require(isinstance(row,dict),'Unknown auth contract')
    value=row.get('profileId',row.get('id'))
    require(row.get('provider')=='openai' and row.get('type',row.get('credentialType'))=='oauth' and isinstance(value,str) and re.fullmatch(r'openai:[A-Za-z0-9_.@:+-]{1,180}',value),'Existing OAuth not verified; no API-key fallback')
    return value

def confirmed_reply(message,model):
    if not isinstance(message,dict) or message.get('role')!='assistant': return False
    provider=message.get('provider'); actual=message.get('model')
    return provider=='openai' and actual in (model,model.split('/',1)[1])

class CLI:
    def __init__(self, executable=None):
        self.exe=executable or shutil.which('openclaw')
        require(self.exe and Path(self.exe).is_absolute() and os.access(self.exe,os.X_OK),'OpenClaw CLI not found in Mac PATH')
    def call(self,args,timeout=25):
        # Same user, same existing profile. Do not manufacture a HOME or auth store.
        try:
            p=subprocess.run([self.exe,*args],stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=timeout,check=False)
            require(p.returncode==0 and len(p.stdout)<=4*1024*1024,'Gateway/CLI operation refused or unavailable; inspect locally before retry')
            value=json.loads(p.stdout)
            require(isinstance(value,(dict,list)) and not (isinstance(value,dict) and value.get('ok') is False),'Gateway rejected operation')
            return value
        except (OSError,ValueError,subprocess.TimeoutExpired): raise t.SafeError('Gateway/CLI unavailable or incompatible; no automatic retry') from None
    def rpc(self,method,params=None):
        require(method in RPC,'RPC not allowed')
        return self.call(['gateway','call',method,'--params',json.dumps(params or {},ensure_ascii=False),'--json','--timeout','15000'])
    def status(self,agent):
        return self.call(['models','status','--agent',agent,'--json'],timeout=45)
    def auth(self,agent):
        data=self.status(agent)
        rows=data.get('auth',{}).get('oauth',{}).get('profiles') if isinstance(data,dict) else None
        require(isinstance(rows,list),'OpenClaw did not report OAuth status; check existing Dashboard')
        rows=[r for r in rows if isinstance(r,dict) and r.get('provider')=='openai']
        ident=profile_id(rows)
        require(rows[0].get('status') in ('ok','expiring','valid'),'OpenAI OAuth status is not usable; no login or config change performed')
        return ident
    def models(self,agent):
        return self.call(['models','list','--agent',agent,'--provider','openai','--json'],timeout=45)

class Studio:
    def __init__(self,home,cli=None):
        self.home=t.private_dir(home); self.cli=cli or CLI(); self.path=home/'openclaw-studio.json'
    def load(self):
        if not self.path.exists() and not self.path.is_symlink(): return {'agents':{}}
        data=t.read_json(self.path); require(isinstance(data.get('agents'),dict),'Invalid Studio registry'); return data
    def save(self,data): t.atomic_json(self.path,data)
    def config(self,write=False):
        snap=self.cli.rpc('config.get'); config=snap.get('config'); digest=snap.get('hash')
        require(isinstance(config,dict),'Unknown config contract')
        agents=config.get('agents',{}); entries=agents.get('entries')
        if write:
            require(isinstance(digest,str) and digest,'Unknown config revision contract')
            require(isinstance(entries,dict) and entries and agents.get('ownership')=='explicit','Existing OpenClaw is not configured for safe scoped specialist registration. Studio is connected; no automatic migration.')
            require(config.get('gateway',{}).get('reload',{}).get('mode')!='off','Gateway hot reload disabled; no changes made')
        if not isinstance(entries,dict):
            old=agents.get('list',[])
            entries={r['id']:r for r in old if isinstance(r,dict) and isinstance(r.get('id'),str)} if isinstance(old,list) else {}
        return config,entries,digest
    def owner(self,check_auth=True):
        cfg,entries,_=self.config(); defaults=cfg.get('agents',{}).get('defaults',{}); owner=defaults.get('systemAgent',{}).get('agentId')
        original=[x for x in entries if not AGENT.fullmatch(x)]
        if not owner and len(original)==1: owner=original[0]
        if not owner and not original:
            listed=self.cli.rpc('agents.list').get('agents',[])
            original=[x['id'] for x in listed if isinstance(x,dict) and isinstance(x.get('id'),str) and not AGENT.fullmatch(x['id'])]
            if len(original)==1: owner=original[0]
        require(owner in original,'Existing OpenClaw owner is ambiguous; no config changes made')
        if check_auth: self.cli.auth(owner)
        return owner
    def model_rows(self,agent=None):
        data=self.cli.models(agent or self.owner(check_auth=False)); rows=data.get('models')
        require(isinstance(rows,list),'Unknown model catalog contract')
        return rows
    def catalog(self):
        result=[]
        for row in self.model_rows():
            if not isinstance(row,dict): continue
            ident=row.get('key') or row.get('id'); provider=row.get('provider')
            if isinstance(ident,str) and '/' not in ident and provider=='openai': ident='openai/'+ident
            if model_ok(ident) and provider in (None,'openai') and row.get('available') is True: result.append(ident)
        require(result,'OpenClaw reports no available ChatGPT model. Studio remains connected; use the existing Dashboard to inspect availability. No automatic login, probe or fallback.')
        return sorted(set(result))[:80]
    def models(self):
        providers=[]
        try:
            owner=self.owner(check_auth=False)
            if hasattr(self.cli,'status'):
                info=self.cli.status(owner)
                for r in info.get('auth',{}).get('oauth',{}).get('profiles',[]) or []:
                    if isinstance(r,dict) and r.get('provider') in ('openai','anthropic'):
                        providers.append({'provider':r['provider'],'type':r.get('type'),'status':r.get('status')})
        except (t.SafeError,AttributeError,TypeError): pass
        try:
            self.owner(); options=self.catalog(); state='available'; notice=''
        except t.SafeError as e:
            options=[]; state='unavailable'; notice=str(e)
        return {'models':[{'instanceId':INSTANCE,'displayName':'ChatGPT · Existing OpenClaw','snapshot':{'state':state,'authenticated':state=='available'},'models':{'options':[{'id':x} for x in options]}}],'notice':notice,'providers':providers}
    def workspace(self,ident):
        require(isinstance(ident,str) and AGENT.fullmatch(ident),'Invalid specialist ID')
        return t.private_dir(t.private_dir(self.home/'studio-workspaces')/ident)
    def policy(self,row):
        return {'name':row['name'],'workspace':str(self.workspace(row['id'])),'model':{'primary':row['model'],'fallbacks':[]},'modelPolicy':{'allow':[row['model']]},'skills':[], 'tools':{'deny':['*'],'elevated':{'enabled':False}},'subagents':{'allowAgents':[]}}
    def verify(self,row,check_auth=True):
        _,entries,_=self.config(); entry=entries.get(row['id']); expected=self.policy(row)
        require(isinstance(entry,dict) and all(entry.get(k)==v for k,v in expected.items()),'Specialist policy/model changed or not applied; inspect on Mac')
        require(not any(k in entry for k in ('runtime','agentDir','params','utilityModel','models')),'Unexpected specialist runtime override')
        listed=self.cli.rpc('agents.list').get('agents'); require(isinstance(listed,list) and any(isinstance(x,dict) and x.get('id')==row['id'] for x in listed),'Specialist not visible in active Gateway')
        if check_auth: require(self.cli.auth(row['id'])==self.cli.auth(self.owner()),'Specialist OAuth differs from original account')
        soul=t.private_file(self.workspace(row['id'])/'SOUL.md')
        require(soul.stat().st_size<=24001 and soul.read_text()==row['soul']+'\n','Specialist instructions changed outside Studio')
    def patch(self,row,creating=False):
        before,entries,digest=self.config(write=True); ident=row['id']
        require((ident not in entries) if creating else (ident in entries),'Specialist registration conflict')
        update={'agents':{'entries':{ident:self.policy(row)}}}
        params={'raw':json.dumps(update),'baseHash':digest,'note':'Kelvin Studio: scoped specialist only'}
        if not creating and entries[ident].get('modelPolicy',{}).get('allow')!=[row['model']]:
            params['replacePaths']=['agents.entries.'+ident+'.modelPolicy.allow']
        receipt=self.cli.rpc('config.patch',params)
        require(receipt.get('ok') is True and not receipt.get('restartPending'),'Config application not confirmed; inspect on Mac')
        after_config,after,_=self.config()
        require(all(after.get(k)==v for k,v in entries.items() if k!=ident),'Unexpected unrelated agent configuration change; inspect on Mac')
        require(all(after_config.get(k)==before.get(k) for k in set(before)|set(after_config) if k!='agents'),'Unexpected unrelated config change; inspect on Mac')
        require(all(after_config['agents'].get(k)==before['agents'].get(k) for k in set(before['agents'])|set(after_config['agents']) if k!='entries'),'Unexpected global agent configuration change; inspect on Mac')
    def row(self,data,ident):
        require(isinstance(ident,str) and AGENT.fullmatch(ident),'Only Studio specialists allowed')
        row=data['agents'].get(ident); require(isinstance(row,dict) and row.get('state')=='ready' and not row.get('archived'),'Specialist unavailable or needs Mac reconciliation'); return row
    def thread(self,row): return 'agent:'+row['id']+':studio-'+row['session']
    def write_soul(self,row):
        # Write only our own private workspace, never the main agent workspace.
        path=self.workspace(row['id'])/'SOUL.md'
        if path.exists() or path.is_symlink(): t.private_file(path)
        import tempfile
        fd,tmp=tempfile.mkstemp(dir=path.parent,prefix='soul-')
        try:
            with os.fdopen(fd,'w') as f: f.write(row['soul']+'\n'); f.flush(); os.fsync(f.fileno())
            os.replace(tmp,path)
        finally:
            if os.path.exists(tmp): os.unlink(tmp)
    def choose(self,b):
        require(b.get('instance')==INSTANCE and model_ok(b.get('model')) and b['model'] in self.catalog(),'Only an available ChatGPT model is permitted')
        return b['model']
    def view(self,row):
        return {'id':row['id'],'name':row['name'],'title':row['title'],'description':('Needs Mac reconciliation; do not retry creation' if row['state']!='ready' else 'Chat-only · OpenClaw'),'soul':row['soul'],'threadId':self.thread(row),'modelSelection':{'instanceId':INSTANCE,'model':row['model']},'appearance':row['appearance'],'busy':bool(row.get('run')),'state':row['state'],'lastStatus':row.get('lastStatus','')}
    def reconcile(self,data,row):
        run=row.get('run')
        if not run: return
        result=self.cli.rpc('agent.wait',{'runId':run,'timeoutMs':1})
        status=result.get('status')
        if status in ('ok','error','aborted','cancelled'):
            if status=='ok':
                history=self.cli.rpc('chat.history',{'sessionKey':self.thread(row),'limit':50}).get('messages',[])
                last=next((m for m in reversed(history) if isinstance(m,dict) and m.get('role')=='assistant'),None) if isinstance(history,list) else None
                status='ok' if confirmed_reply(last,row['model']) else 'unverified'
            row['run']=None; row['lastStatus']=status; self.save(data)
    def history(self,row):
        data=self.cli.rpc('chat.history',{'sessionKey':self.thread(row),'limit':50}); messages=data.get('messages')
        require(isinstance(messages,list),'Unknown chat history contract')
        out=[]
        for i,m in enumerate(messages):
            if not isinstance(m,dict) or m.get('role') not in ('user','assistant'): continue
            content=m.get('content'); text=content if isinstance(content,str) else '\n'.join(x['text'] for x in content if isinstance(x,dict) and x.get('type')=='text' and isinstance(x.get('text'),str)) if isinstance(content,list) else ''
            if not text.strip(): continue
            if m['role']=='assistant' and not confirmed_reply(m,row['model']):
                text='[Response withheld: OpenClaw did not confirm the selected ChatGPT provider/model.]'
            ident=m.get('id') or m.get('messageId') or hashlib.sha256((str(i)+str(m.get('timestamp'))+text).encode()).hexdigest()
            out.append({'id':str(ident),'role':m['role'],'kind':'text','text':text[:64000],'at':m.get('timestamp')})
        return {'messages':out,'hasMore':len(messages)>=50}
    def run(self,op,b):
        # Serialize reads and mutations across all paired devices, including status reconciliation.
        with t.lock(self.home,'openclaw-studio.lock'):
            data=self.load()
            if op=='models': return self.models()
            if op=='local-reconcile': raise t.SafeError('Reconciliation is Mac-only')
            if op=='roster':
                from engineering import activity
                jobs=activity(self.home)
                bots=[]
                for row in data['agents'].values():
                    if row.get('archived'): continue
                    if row['state']=='ready' and row.get('run'):
                        try: self.reconcile(data,row)
                        except t.SafeError: pass # status remains active/unknown, never falsely finished
                    view=self.view(row)
                    if row['id'] in jobs:
                        view['engineeringJob']=jobs[row['id']]; view['busy']=view['busy'] or jobs[row['id']]['working']
                    bots.append(view)
                return {'bots':bots,'groups':[],'backend':'openclaw','manager':None}
            if op=='create':
                self.config(write=True); self.owner(); model=self.choose(b)
                name=string(b.get('name'),100); title=string(b.get('title'),200); soul=string(b.get('soul'),24000)
                require(len(data['agents'])<20,'Studio agent limit reached')
                require(not any(x['name'].casefold()==name.casefold() and not x.get('archived') for x in data['agents'].values()),'Name already exists; inspect pending agent on Mac')
                ident='kelvin-studio-'+uuid.uuid4().hex[:16]; shape=b.get('shape','circle'); color=b.get('color','#171717')
                require(shape in SHAPES and isinstance(color,str) and re.fullmatch(r'#[0-9a-fA-F]{6}',color),'Invalid avatar')
                row={'id':ident,'name':name,'title':title,'soul':soul,'model':model,'appearance':{'shape':shape,'color':color},'session':uuid.uuid4().hex,'state':'pending','run':None}
                data['agents'][ident]=row; self.save(data)
                self.write_soul(row); self.patch(row,creating=True); self.verify(row)
                row['state']='ready'; self.save(data); return {'bot':self.view(row)}
            if op in ('group-create','group-members','skill-toggle','respond'): raise t.SafeError('Not connected in OpenClaw chat-only mode')
            row=self.row(data,b.get('id'))
            if op in ('send','model','profile','archive'):
                from engineering import reserved
                require(not reserved(self.home,row['id']),'Specialist reserved by engineering job; finish or stop the job first')
            if op in ('history','send','stop'):
                require(b.get('group') is not True and b.get('thread')==self.thread(row),'Session mismatch')
            if op=='history': return self.history(row)
            if op=='stop':
                if not row.get('run'): return {'ok':True,'status':'no-active-run'}
                result=self.cli.rpc('chat.abort',{'sessionKey':self.thread(row),'runId':row['run']})
                if result.get('aborted') is True: row['lastStatus']='stop-requested'; self.save(data)
                return {'ok':True,'status':row.get('lastStatus','unknown')}
            self.reconcile(data,row); require(not row.get('run'),'Agent still working or status unknown; Stop or inspect on Mac')
            if op=='send':
                self.verify(row); text=string(b.get('text'),24000); send=b.get('sendId')
                require(not re.search(r'(?:^|\s)/[A-Za-z]',text),'Slash commands are disabled in Studio; use Manage for model and profile changes')
                require(isinstance(send,str) and re.fullmatch(r'[a-f0-9]{32}',send),'Invalid request identifier')
                # Persist before submission. A timeout is ambiguous; never resubmit automatically.
                row['run']=send; row['lastStatus']='submitting'; self.save(data)
                result=self.cli.rpc('chat.send',{'sessionKey':self.thread(row),'message':text,'idempotencyKey':send,'deliver':False})
                require(isinstance(result.get('runId'),str) and result['runId'],'Gateway did not confirm run; inspect on Mac')
                row['run']=result['runId']; row['lastStatus']='accepted'; self.save(data); return {'ok':True}
            if op=='appearance':
                shape=b.get('shape'); color=b.get('color'); require(shape in SHAPES and isinstance(color,str) and re.fullmatch(r'#[0-9a-fA-F]{6}',color),'Invalid avatar'); row['appearance']={'shape':shape,'color':color}
            elif op=='archive': row['archived']=True # no destructive agent/session deletion
            elif op in ('model','profile'):
                self.verify(row); candidate=dict(row)
                if op=='model': candidate['model']=self.choose(b)
                else:
                    candidate['title']=string(b.get('title'),200); candidate['soul']=string(b.get('soul'),24000)
                    if b.get('name') is not None: candidate['name']=string(b['name'],100)
                candidate['state']='pending'; candidate['session']=uuid.uuid4().hex
                candidate['previousSessions']=row.get('previousSessions',[])+[row['session']]
                data['agents'][row['id']]=candidate; self.save(data)
                self.write_soul(candidate); self.patch(candidate); self.verify(candidate); candidate['state']='ready'; row=candidate
            elif op=='skills': return {'skills':[]}
            elif op=='memory': raise t.SafeError('Memory tools are disabled in chat-only mode')
            else: raise t.SafeError('Operation unavailable in OpenClaw mode')
            self.save(data); return {'bot':self.view(row)}


def main():
    import argparse
    p=argparse.ArgumentParser(description="Existing OpenClaw Studio preflight; never installs or authenticates providers")
    p.add_argument('--home',type=Path,required=True); sub=p.add_subparsers(dest='cmd',required=True)
    sub.add_parser('preflight'); a=sub.add_parser('reconcile'); a.add_argument('id'); sub.add_parser('pending')
    args=p.parse_args()
    try:
        studio=Studio(args.home)
        with t.lock(studio.home,'openclaw-studio.lock'):
            if args.cmd=='preflight':
                studio.cli.rpc('health'); print(json.dumps({'ok':True,'mode':'chat-only','models':studio.models(),'note':'Connection only; model execution not verified'}))
            elif args.cmd=='pending':
                print(json.dumps([{'id':r['id'],'state':r['state'],'runPending':bool(r.get('run'))} for r in studio.load()['agents'].values() if r['state']!='ready' or r.get('run')]))
            else:
                data=studio.load(); row=data['agents'].get(args.id); require(row and row['state']=='pending','No pending specialist')
                studio.verify(row); row['state']='ready'; studio.save(data); print('Verified; specialist ready')
    except t.SafeError as e:
        # Only adapter-authored messages, never raw CLI output.
        raise SystemExit(str(e)) from None
    except (OSError,ValueError,KeyError,TypeError):
        raise SystemExit('Studio check failed. Inspect local Gateway configuration and OAuth; do not retry mutations blindly.') from None
if __name__=='__main__': main()
