#!/usr/bin/env python3
"""Owner-authorized, loopback-only Kelvin Agents UI facade. No generic upstream proxy."""
import argparse, fcntl, hashlib, hmac, json, mimetypes, os, re, secrets, stat, sys, threading, time, shutil, subprocess, platform, math
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit
sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
import manage as m
import team as t

MAX_BODY=300000
TOKEN=re.compile(r'[a-f0-9]{64}\Z')

def select(row,keys): return {k:row[k] for k in keys if k in row}
SHAPES={'circle','blob','pebble','squircle','tablet','wedge','hex','cloud','teardrop','square','triangle','hexagon'}
def appearance(home):
    p=home/'agents-ui-appearance.json'; return t.read_json(p) if p.exists() or p.is_symlink() else {}
def roster(o):
    data=o.roster(); manager=o.manager()
    bots=[]
    for b in m.rows(data,'bots'):
        if b.get('hidden'): continue
        item=select(b,('id','name','title','description','soul','modelSelection','busy','unread','color','mascotBodyColor','chiefOfStaff','threadId','mainThreadId','approvalMode','computer','browser'))
        if not isinstance(item.get('soul'),str): item.pop('soul',None)
        item['appearance']=appearance(o.home).get(b.get('id'),{})
        item['manager']=b.get('id')==manager or (b.get('chiefOfStaff') is True and str(b.get('name','')).casefold()=='kelvin')
        item['tasks']=[select(x,('threadId','title','busy','modelSelection')) for x in b.get('tasks',[]) if isinstance(x,dict) and x.get('archivedAt') is None]
        bots.append(item)
    groups=[select(g,('id','name','memberIds','threadId','busy','working','defaultResponder')) for g in m.rows(data,'groups') if not g.get('dm') and manager not in g.get('memberIds',[])]
    return {'bots':bots,'groups':groups,'manager':manager}

def history(o,body):
    result=o.history(body['thread'],**({'group':body['id']} if body.get('group') is True else {'bot':body['id']}))
    out=[]
    for r in m.rows(result,'messages'):
        item=select(r,('id','role','kind','text','content','from','at','botName','createdAt','timestamp','ts','botId','author','sender','streaming','status','turnId'))
        for field in ('from','sender'):
            if isinstance(item.get(field),dict): item[field]=select(item[field],('id','name','botId'))
        # Cards are shown as real requests, never automatically approved. Do not forward tool output or attachments.
        card=r.get('card')
        if isinstance(card,dict): item['card']=select(card,('type','kind','requestId','title','subtitle','requestType','answered','dismissed','expired','stopped','text','question','prompt','description','status','resolved','behavior','reviewedSha256'))
        out.append(item)
    return {'messages':out,'hasMore':result.get('hasMore') is True}

def run(o,op,b):
    if op=='roster': return roster(o)
    if op=='models': return {'models':o.models()}
    if op=='history': return history(o,b)
    if op=='create':
        # Validate appearance before creating, then attach it only to the confirmed new ID.
        custom='shape' in b or 'color' in b
        if custom:
            shape=b.get('shape'); color=b.get('color')
            t.require(shape in SHAPES and isinstance(color,str) and re.fullmatch(r'#[a-fA-F0-9]{6}',color),'Invalid avatar')
        result=o.create(b['name'],b['title'],b['instance'],b['model'],b['soul'])
        if custom:
            try:
                ident=t.checked_id(result['bot']['id']); data=appearance(o.home); data[ident]={'shape':shape,'color':color}; t.atomic_json(o.home/'agents-ui-appearance.json',data)
            except (OSError,KeyError,ValueError,t.SafeError):
                raise t.SafeError('Agent created; appearance not saved. Inspect roster and use Manage, do not create again') from None
        return result
    if op=='model': return o.set_model(b['id'],b['instance'],b['model'])
    if op=='appearance':
        o.bot(b['id']); shape=b['shape']; color=b['color']; t.require(shape in SHAPES and isinstance(color,str) and re.fullmatch(r'#[a-fA-F0-9]{6}',color),'Invalid avatar')
        data=appearance(o.home); data[b['id']]={'shape':shape,'color':color}; t.atomic_json(o.home/'agents-ui-appearance.json',data); return {'ok':True}
    if op=='profile': return o.profile(b['id'],b['title'],b['soul'],name=b.get('name'))
    if op=='archive': return o.archive(b['id'],True)
    if op=='skills': return o.skills(b['id'])
    if op=='skill-toggle':
        t.require(type(b['enabled']) is bool,'Invalid skill status'); return o.skill_toggle(b['id'],b['name'],b['enabled'])
    if op=='memory': return o.memory(b['id'],'MEMORY.md')
    if op=='memory-write': return o.memory_write(b['id'],'MEMORY.md',b['expected'],b['text'])
    if op=='group-create': return o.room_create(b['name'],b['members'])
    if op=='group-members': return o.room_members(b['id'],b['members'])
    if op=='send':
        if b.get('group') is True: return o.room_send(b['id'],b['thread'],b['sendId'],b['mentions'],b['text'])
        return o.send(b['id'],b['thread'],b['sendId'],b['text'])
    if op=='stop': return o.stop('groups' if b.get('group') is True else 'bots',b['id'],b['thread'])
    if op=='respond':
        t.require(b.get('behavior')=='deny','Only denial is supported in this client; approve or answer on Mac')
        return o.respond(b['thread'],b['request'],b['behavior'],b.get('message'),b.get('reviewed'))
    raise t.SafeError('Unknown operation')

# No access token in JavaScript or localStorage. A new dedicated pairing is required.
def origin(value):
    p=urlsplit(value)
    t.require(p.scheme=='https' and p.hostname and not p.username and not p.password and not p.query and not p.fragment and p.path in ('','/') and p.netloc==p.netloc.lower(),'Use a dedicated HTTPS origin, without a path')
    return 'https://'+p.netloc

def pair(home,public_origin):
    token=secrets.token_hex(32)
    t.atomic_json(home/'agents-ui-pair.json',{'origin':origin(public_origin),'digest':hashlib.sha256(token.encode()).hexdigest()})
    return token

def worker_watching(home):
    # Observe the existing watch lock without creating any files or starting a worker.
    path=home/'engineering-jobs'/'watch.lock'
    if not path.exists() and not path.is_symlink(): return False
    t.private_dir(path.parent)
    fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
    try:
        st=os.fstat(fd)
        t.require(stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid() and not st.st_mode&0o077,'Unsafe watch lock')
        try: fcntl.flock(fd,fcntl.LOCK_SH|fcntl.LOCK_NB)
        except BlockingIOError: return True
        return False
    finally: os.close(fd)

# Fixed local commands only; no remote argument interpolation, process arguments, or secrets.
def monitor_command(*args):
    try:
        return subprocess.check_output(args, stderr=subprocess.DEVNULL, timeout=5, env={'PATH':'/usr/bin:/bin:/usr/sbin:/sbin','LC_ALL':'C'}).decode('utf-8',errors='replace')[:250000]
    except (OSError, subprocess.SubprocessError): return ''

def monitor_snapshot(home, backend, command=monitor_command, system=None):
    if (system or platform.system()) != 'Darwin': raise t.SafeError('Mac telemetry requires macOS')
    def integer(text):
        try: return max(0,int(text.strip()))
        except (ValueError,TypeError): return None
    def finite(text):
        try:
            n=float(text); return n if math.isfinite(n) and n>=0 else None
        except (ValueError,TypeError): return None
    def number(pattern,text):
        match=re.search(pattern,text); return finite(match.group(1)) if match else None
    total=integer(command('/usr/sbin/sysctl','-n','hw.memsize'))
    vm=command('/usr/bin/vm_stat'); page=number(r'page size of (\d+) bytes',vm)
    free=number(r'Pages free:\s*(\d+)',vm); spec=number(r'Pages speculative:\s*(\d+)',vm)
    used=max(0,min(total,total-int(page*(free+spec)))) if total and page and free is not None and spec is not None else None
    swap=command('/usr/sbin/sysctl','-n','vm.swapusage'); match=re.search(r'used\s*=\s*([\d.]+)([KMGTP])',swap)
    swap_value=finite(match.group(1)) if match else None
    swap_bytes=int(swap_value*1024**('KMGTP'.index(match.group(2))+1)) if swap_value is not None else None
    boot=number(r'sec\s*=\s*(\d+)',command('/usr/sbin/sysctl','-n','kern.boottime'))
    stamp=time.time(); uptime=int(stamp-boot) if boot is not None and 0<boot<=stamp else None
    top=command('/usr/bin/top','-l','2','-s','1','-n','0'); idle=re.findall(r'([\d.]+)% idle',top)
    idle_value=finite(idle[-1]) if len(idle)>=2 else None
    cpu=round(100-idle_value,1) if idle_value is not None and idle_value<=100 else None
    disk=None
    try:
        d=shutil.disk_usage(str(home)); disk={'total':d.total,'free':d.free,'used':d.used}
    except OSError: pass
    procs=[]
    for line in command('/bin/ps','-axo','pid=,pcpu=,rss=,comm=').splitlines():
        parts=line.strip().split(None,3)
        if len(parts)!=4: continue
        pid=integer(parts[0]); pcpu=finite(parts[1]); rss=integer(parts[2]); name=parts[3].rsplit('/',1)[-1][:80]
        if pid is None or pcpu is None or rss is None or not name: continue
        procs.append({'pid':pid,'cpu':pcpu,'rss':rss*1024,'name':name})
    procs=sorted(procs,key=lambda p:(p['cpu'],p['rss']),reverse=True)[:20]
    network=[]; seen=set(); columns=None
    for line in command('/usr/sbin/netstat','-ibn').splitlines():
        words=line.split()
        if not words: continue
        if words[0]=='Name':
            columns=words; continue
        if not columns or 'Ibytes' not in columns or 'Obytes' not in columns or len(words)<len(columns)-1: continue
        if not words[2].startswith('<Link#'): continue
        name=words[0].rstrip('*')
        if name in seen or not re.fullmatch(r'[A-Za-z0-9]+',name): continue
        # A link row can have a blank Address (e.g. lo0). Numeric fields are right-aligned.
        rx=integer(words[columns.index('Ibytes')-len(columns)]); tx=integer(words[columns.index('Obytes')-len(columns)])
        if rx is None or tx is None: continue
        seen.add(name); network.append({'name':name,'received':rx,'sent':tx})
    worker=None
    try: worker=worker_watching(home)
    except (OSError,t.SafeError): pass
    model=command('/usr/sbin/sysctl','-n','hw.model').strip()[:80]
    return {'version':1,'sampledAt':time.time(),'model':model or None,'cpu':cpu,'memoryTotal':total,'memoryOccupied':used,'swapUsed':swap_bytes,'uptime':uptime,'disk':disk,'processes':procs,'network':network[:32],'backend':backend,'workerWatching':worker}


def serve(home,dist,port,backend="openmaus"):
    config_path=home/'agents-ui-pair.json'; dist=dist.resolve()
    t.require((dist/'index.html').is_file(),'Build the UI first')
    sessions={}; guard=threading.Lock(); slots=threading.BoundedSemaphore(4); writes=threading.Lock()
    monitor_lock=threading.Lock(); monitor_cache=None
    def monitor():
        nonlocal monitor_cache
        if not monitor_lock.acquire(blocking=False): raise t.SafeError('Monitor sampling in progress; refresh later')
        try:
            if monitor_cache is None or time.monotonic()-monitor_cache[0]>=15:
                value=monitor_snapshot(home,backend)
                monitor_cache=(time.monotonic(),value)
            return monitor_cache[1]
        finally: monitor_lock.release()
    def config(): return t.read_json(config_path)
    class Handler(BaseHTTPRequestHandler):
        def setup(self): super().setup(); self.connection.settimeout(15)
        def log_message(self,*args): pass
        def reply(self,code,body,kind='application/json',cookie=None):
            raw=body if isinstance(body,bytes) else json.dumps(body,ensure_ascii=False).encode()
            self.send_response(code); self.send_header('Content-Type',kind); self.send_header('Cache-Control','no-store'); self.send_header('X-Content-Type-Options','nosniff'); self.send_header('Referrer-Policy','no-referrer'); self.send_header('X-Frame-Options','DENY'); self.send_header('Content-Security-Policy',"default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self'; connect-src 'self'; object-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"); self.send_header('Permissions-Policy','camera=(), microphone=(), geolocation=()')
            if cookie: self.send_header('Set-Cookie','__Host-kelvin_agents='+cookie+'; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=28800')
            self.send_header('Content-Length',str(len(raw))); self.end_headers(); self.wfile.write(raw)
        def session(self,conf,allow_new=False):
            digest=conf['digest']; raw=self.headers.get('Authorization','').removeprefix('Bearer ')
            with guard:
                now=time.monotonic()
                for key,val in list(sessions.items()):
                    if val[1]<now or val[0]!=digest: sessions.pop(key,None)
                if allow_new and TOKEN.fullmatch(raw) and hmac.compare_digest(hashlib.sha256(raw.encode()).hexdigest(),digest):
                    if len(sessions)>=32: sessions.pop(next(iter(sessions)))
                    token=secrets.token_hex(32); sessions[token]=(digest,now+28800); return True,token
                cookie=next((x.strip().split('=',1)[1] for x in self.headers.get('Cookie','').split(';') if x.strip().startswith('__Host-kelvin_agents=')),None)
                return cookie in sessions,None
        def do_GET(self):
            try:
                conf=config(); path=urlsplit(self.path).path
                ok,cookie=self.session(conf,path=='/')
                if not ok: return self.reply(403,{'error':'Agents pairing required'})
                if path=='/': target=dist/'index.html'
                else:
                    t.require(re.fullmatch(r'/(?:assets/[A-Za-z0-9_.-]+|grokbot\.js|GBOT-LICENSE\.txt|CHARACTERS-LICENSE\.txt)',path) is not None,'Not found'); target=dist/path[1:]
                t.require(target.is_file() and not target.is_symlink() and target.resolve().is_relative_to(dist),'Not found')
                kind=mimetypes.guess_type(str(target))[0] or 'application/octet-stream'
                if target.suffix=='.js': kind='text/javascript'
                self.reply(200,target.read_bytes(),kind,cookie)
            except (OSError,KeyError,t.SafeError): self.reply(404,{'error':'Agents UI unavailable'})
        def do_POST(self):
            desktop=self.path=='/api/desktop'
            native=self.path=='/api/native-agents'
            if not native and self.path!='/api/agents' and not (desktop and backend=='openclaw'): return self.reply(404,{'error':'Not found'})
            if not slots.acquire(blocking=False): return self.reply(429,{'error':'Busy; refresh later'})
            try:
                conf=config()
                if desktop or native:
                    raw=self.headers.get('Authorization','').removeprefix('Bearer ')
                    ok=bool(TOKEN.fullmatch(raw) and hmac.compare_digest(hashlib.sha256(raw.encode()).hexdigest(),conf['digest']))
                else: ok,_=self.session(conf)
                if not ok or self.headers.get('Origin')!=conf['origin']: return self.reply(403,{'error':'Pairing or origin denied'})
                size=int(self.headers.get('Content-Length','0'))
                t.require(0<size<=MAX_BODY and not self.headers.get('Transfer-Encoding') and self.headers.get('Content-Type')=='application/json','Invalid request')
                obj=json.loads(self.rfile.read(size)); t.require(isinstance(obj,dict) and set(obj)=={'op','body'} and isinstance(obj['body'],dict),'Invalid request')
                op=obj['op']
                t.require(isinstance(op,str),'Invalid operation')
                if native:
                    t.require(op in {'roster','models','history','create','model','profile','appearance','archive','skills','skill-toggle','memory','memory-write','group-create','group-members','send','stop','respond','engineering-list','engineering-details','engineering-start','engineering-pause','engineering-stop','monitor-snapshot'},'Native operation denied')
                if op=='monitor-snapshot':
                    t.require(native and not obj['body'],'Monitor requires native pairing and empty body')
                if desktop:
                    allowed={'desktop-snapshot','engineering-details','engineering-start','engineering-pause','engineering-stop'}
                    t.require(isinstance(op,str) and op in allowed,'Desktop operation denied')
                    t.require(set(obj['body'])==(set() if op=='desktop-snapshot' else {'id'}),'Invalid desktop request')
                read=op in ('monitor-snapshot','desktop-snapshot','roster','models','history','skills','memory','engineering-list','engineering-details')
                def invoke():
                    t.require(config()==conf,'Pairing revoked')
                    if op=='monitor-snapshot':
                        result=monitor(); t.require(config()==conf,'Pairing revoked'); return result
                    if backend=='openclaw':
                        from openclaw_adapter import Studio
                        if desktop and op=='desktop-snapshot':
                            import engineering as eng
                            data=Studio(home).run('roster',{})
                            # Native presence never needs prompts, thread IDs or chat transcripts.
                            bots=[select(b,('id','name','title','appearance','busy','state','lastStatus','engineeringJob','modelSelection')) for b in data['bots']]
                            return {'bots':bots,'jobs':eng.list_jobs(home)['jobs'],'backend':'openclaw','workerWatching':worker_watching(home),'unifiedVersion':1,'monitorVersion':1}
                        if op in ('engineering-list','engineering-details','engineering-start','engineering-pause','engineering-stop'):
                            import engineering as eng
                            if op=='engineering-list': return eng.list_jobs(home)
                            if op=='engineering-details': return eng.details(home,obj['body'].get('id'))
                            return eng.control(home,obj['body'].get('id'),op.removeprefix('engineering-'))
                        return Studio(home).run(op,obj['body'])
                    return run(m.Owner(home),op,obj['body'])
                if read: result=invoke()
                else:
                    if not writes.acquire(blocking=False): return self.reply(409,{'error':'Another owner operation is active; inspect before retrying'})
                    try: result=invoke()
                    finally: writes.release()
                self.reply(200,result)
            except t.SafeError as e: self.reply(409,{'error':str(e)})
            except (ValueError,TypeError,KeyError,AttributeError,OverflowError,OSError): self.reply(400,{'error':'Invalid or unavailable request; no automatic retry'})
            finally: slots.release()
    with ThreadingHTTPServer(('127.0.0.1',port),Handler) as server: server.serve_forever()

def main():
    p=argparse.ArgumentParser(); p.add_argument('--home',type=Path,default=t.DEFAULT_HOME); s=p.add_subparsers(dest='cmd',required=True); a=s.add_parser('pair'); a.add_argument('origin'); s.add_parser('revoke'); a=s.add_parser('serve'); a.add_argument('--port',type=int,default=8789); a.add_argument('--dist',type=Path,required=True); a.add_argument('--backend',choices=('openmaus','openclaw'),default='openmaus'); args=p.parse_args(); home=t.private_dir(args.home)
    if args.cmd=='pair': print(pair(home,args.origin))
    elif args.cmd=='revoke':
        path=home/'agents-ui-pair.json'
        if path.exists(): t.private_file(path).unlink()
    else: serve(home,args.dist,args.port,args.backend)
if __name__=='__main__': main()
