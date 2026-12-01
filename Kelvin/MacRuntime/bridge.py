"""Optional loopback-only companion endpoint. Requires private HTTPS proxy; no public listener."""
import contextlib,hashlib,hmac,json,re,secrets,time,uuid
from http.server import BaseHTTPRequestHandler,HTTPServer
import kelvin_runtime as k
import autonomy as a
import chatgpt_account as cg

def pair(conn,workspace,allow_launch=False):
    try: workspace=str(uuid.UUID(workspace))
    except ValueError: raise k.RuntimeErrorSafe('Invalid workspace UUID.') from None
    token=secrets.token_hex(32)
    k.set_setting(conn,'bridge_pair',{'workspace':workspace,'digest':hashlib.sha256(token.encode()).hexdigest(),'launch':allow_launch})
    return token

def auth(conn,token,workspace):
    conf=k.setting(conn,'bridge_pair',{})
    return conf if conf and conf['workspace']==workspace and re.fullmatch(r'[a-f0-9]{64}',token) and hmac.compare_digest(conf['digest'],hashlib.sha256(token.encode()).hexdigest()) else None

def dispatch(conn,conf,request_id,text):
    if not isinstance(text,str) or not 1<=len(text)<=1000: raise k.RuntimeErrorSafe('Invalid companion command.')
    try: request_id=str(uuid.UUID(request_id))
    except (ValueError,TypeError,AttributeError): raise k.RuntimeErrorSafe('Invalid request ID.') from None
    kind,value=a.parse(text)
    if kind=='query' and value in ('runtime','account-status'): pass
    elif kind=='skill' and (value[0] in a.READ_ONLY or (conf['launch'] and value[0] in ('open','site'))): pass
    elif kind=='job': pass
    else: raise k.RuntimeErrorSafe('Companion accepts only approved local skills, runtime status and its own job IDs.')
    conn.execute('CREATE TABLE IF NOT EXISTS bridge_requests(scope TEXT NOT NULL,id TEXT NOT NULL,command_hash TEXT NOT NULL,response TEXT,job INTEGER,job_created REAL,created REAL NOT NULL,PRIMARY KEY(scope,id))')
    scope=conf['digest']; fingerprint=hashlib.sha256(text.encode()).hexdigest()
    with k.transaction(conn):
        if k.setting(conn,'bridge_pair')!=conf: raise k.RuntimeErrorSafe('Pairing revoked.')
        old=conn.execute('SELECT * FROM bridge_requests WHERE scope=? AND id=?',(scope,request_id)).fetchone()
        if old:
            if old['command_hash']!=fingerprint: raise k.RuntimeErrorSafe('Request ID already used.')
            if old['response'] is None: raise k.RuntimeErrorSafe('Previous request outcome uncertain; do not replay automatically.')
            return json.loads(old['response'])
        if conn.execute('SELECT count(*) FROM bridge_requests WHERE scope=?',(scope,)).fetchone()[0]>=10000: raise k.RuntimeErrorSafe('Companion request limit; rotate pairing locally.')
        conn.execute('INSERT INTO bridge_requests VALUES(?,?,?,NULL,NULL,NULL,?)',(scope,request_id,fingerprint,time.time()))
    # Durable reservation before action: on crash no replay, even if enqueue completed.
    if kind=='job' and not conn.execute('SELECT 1 FROM bridge_requests b JOIN jobs j ON j.id=b.job AND j.created=b.job_created WHERE b.scope=? AND b.job=?',(scope,value)).fetchone(): raise k.RuntimeErrorSafe('Job not owned by this pairing.')
    if k.setting(conn,'bridge_pair')!=conf: raise k.RuntimeErrorSafe('Pairing revoked.')
    result=a.chat(conn,text)
    if kind=='query' and value=='runtime': result['result'].pop('telegram_error',None)
    job=result.get('job_id'); created=conn.execute('SELECT created FROM jobs WHERE id=?',(job,)).fetchone() if job else None
    conn.execute('UPDATE bridge_requests SET response=?,job=?,job_created=? WHERE scope=? AND id=?',(json.dumps(result),job,created[0] if created else None,scope,request_id))
    return result

def serve(home,port=8765):
    accounts=cg.Manager(home)
    class Handler(BaseHTTPRequestHandler):
        def setup(self): super().setup();self.connection.settimeout(8)
        def log_message(self,*_): pass
        def reply(self,status,result):
            data=json.dumps(result,ensure_ascii=False).encode();self.send_response(status);self.send_header('Content-Type','application/json');self.send_header('Cache-Control','no-store');self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data)
        def do_POST(self):
            if self.path not in ('/v1/kelvin/command','/v1/kelvin/chatgpt'): return self.reply(404,{'error':'Not found'})
            try:
                size=int(self.headers.get('Content-Length','0'))
                if not 1<=size<=8192 or self.headers.get('Transfer-Encoding') or self.headers.get('Content-Type')!='application/json': raise ValueError()
                obj=json.loads(self.rfile.read(size)); token=self.headers.get('Authorization','').removeprefix('Bearer ')
                if not isinstance(obj,dict) or not isinstance(obj.get('workspace'),str): raise ValueError()
                if self.path=='/v1/kelvin/command' and set(obj)!={'workspace','id','text'}: raise ValueError()
                with contextlib.closing(k.connect(home)) as conn:
                    conf=auth(conn,token,obj['workspace'])
                    if not conf: return self.reply(403,{'error':'Pairing denied'})
                    if self.path=='/v1/kelvin/chatgpt':
                        def authorized():
                            with contextlib.closing(k.connect(home)) as check:
                                return k.setting(check,'bridge_pair')==conf
                        result=accounts.request(conf,obj,authorized)
                    else: result=dispatch(conn,conf,obj['id'],obj['text'])
                self.reply(200,result)
            except cg.SafeError as e: self.reply(409,{'state':'error','code':str(e),'models':[]})
            except k.RuntimeErrorSafe as e: self.reply(409,{'error':str(e)})
            except Exception: self.reply(400,{'error':'Invalid or unavailable companion request'})
        def do_GET(self): self.reply(405,{'error':'POST required'})
    with HTTPServer(('127.0.0.1',port),Handler) as server: server.serve_forever()
