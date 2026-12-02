#!/usr/bin/env python3
"""Owner-authorized, loopback-only Kelvin Agents UI facade. No generic upstream proxy."""
import argparse, fcntl, hashlib, hmac, json, mimetypes, os, re, secrets, stat, sys, threading, time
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
        item=select(b,('id','name','title','description','modelSelection','busy','unread','color','mascotBodyColor','chiefOfStaff','threadId','mainThreadId','approvalMode','computer','browser'))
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
    if op=='create': return o.create(b['name'],b['title'],b['instance'],b['model'],b['soul'])
    if op=='model': return o.set_model(b['id'],b['instance'],b['model'])
    if op=='appearance':
        o.bot(b['id']); shape=b['shape']; color=b['color']; t.require(shape in SHAPES and isinstance(color,str) and re.fullmatch(r'#[a-fA-F0-9]{6}',color),'Invalid avatar')
        data=appearance(o.home); data[b['id']]={'shape':shape,'color':color}; t.atomic_json(o.home/'agents-ui-appearance.json',data); return {'ok':True}
    if op=='profile': return o.profile(b['id'],b['title'],b['soul'])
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

def serve(home,dist,port,backend="openmaus"):
    config_path=home/'agents-ui-pair.json'; dist=dist.resolve()
    t.require((dist/'index.html').is_file(),'Build the UI first')
    sessions={}; guard=threading.Lock(); slots=threading.BoundedSemaphore(4); writes=threading.Lock()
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
            if self.path!='/api/agents' and not (desktop and backend=='openclaw'): return self.reply(404,{'error':'Not found'})
            if not slots.acquire(blocking=False): return self.reply(429,{'error':'Busy; refresh later'})
            try:
                conf=config()
                if desktop:
                    raw=self.headers.get('Authorization','').removeprefix('Bearer ')
                    ok=bool(TOKEN.fullmatch(raw) and hmac.compare_digest(hashlib.sha256(raw.encode()).hexdigest(),conf['digest']))
                else: ok,_=self.session(conf)
                if not ok or self.headers.get('Origin')!=conf['origin']: return self.reply(403,{'error':'Pairing or origin denied'})
                size=int(self.headers.get('Content-Length','0'))
                t.require(0<size<=MAX_BODY and not self.headers.get('Transfer-Encoding') and self.headers.get('Content-Type')=='application/json','Invalid request')
                obj=json.loads(self.rfile.read(size)); t.require(isinstance(obj,dict) and set(obj)=={'op','body'} and isinstance(obj['body'],dict),'Invalid request')
                op=obj['op']
                if desktop:
                    allowed={'desktop-snapshot','engineering-details','engineering-start','engineering-pause','engineering-stop'}
                    t.require(isinstance(op,str) and op in allowed,'Desktop operation denied')
                    t.require(set(obj['body'])==(set() if op=='desktop-snapshot' else {'id'}),'Invalid desktop request')
                read=op in ('desktop-snapshot','roster','models','history','skills','memory','engineering-list','engineering-details')
                def invoke():
                    t.require(config()==conf,'Pairing revoked')
                    if backend=='openclaw':
                        from openclaw_adapter import Studio
                        if desktop and op=='desktop-snapshot':
                            import engineering as eng
                            data=Studio(home).run('roster',{})
                            # Native presence never needs prompts, thread IDs or chat transcripts.
                            bots=[select(b,('id','name','title','appearance','busy','state','lastStatus','engineeringJob','modelSelection')) for b in data['bots']]
                            return {'bots':bots,'jobs':eng.list_jobs(home)['jobs'],'backend':'openclaw','workerWatching':worker_watching(home),'unifiedVersion':1}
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
