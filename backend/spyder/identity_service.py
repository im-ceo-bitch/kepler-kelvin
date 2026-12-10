#!/usr/bin/env python3
"""Identity-only gateway and independently verifying Kelvin authentication service.
Run behind TLS on loopback. Operator trust pins are never fetched from RPC.
The local checkpoint file and config must be protected against host rollback.
"""
import argparse, fcntl, hmac, http.client, json, os, re, subprocess, tempfile, threading, time
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

CHAIN = 'spider-names-devnet-1'
HASH = re.compile(r'[0-9a-f]{64}\Z')
EVIDENCE = re.compile(r'/v1/identity/evidence/([1-9][0-9]{0,18})\Z')
SNAPSHOT = '/v1/identity/snapshot'
SUBMIT = '/v1/identity/operations'
VERIFY = '/v1/identity/verify-device'
MAX_SNAPSHOT = 36*1024*1024
MAX_EVIDENCE = 4*1024*1024
class Rejected(Exception): pass
class Unavailable(Exception): pass

def valid_hash(x): return isinstance(x, str) and HASH.fullmatch(x) is not None

def integer(x): return type(x) is int and 0 <= x < 2**53

def decode(data):
    def pairs(items):
        result = {}
        for key, val in items:
            if key in result: raise ValueError('duplicate JSON member')
            result[key] = val
        return result
    return json.loads(data, object_pairs_hook=pairs)

def atomic_write(path, value):
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix='.checkpoint-')
    try:
        with os.fdopen(fd, 'w') as f:
            json.dump(value, f, separators=(',', ':')); f.flush(); os.fsync(f.fileno())
        os.replace(tmp, path)
        fd = os.open(path.parent, os.O_DIRECTORY)
        try: os.fsync(fd)
        finally: os.close(fd)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)

class Verifier:
    def __init__(self, config, checkpoint_path, binary, fetch, clock=None):
        self.config = config; self.path = Path(checkpoint_path); self.binary = binary; self.fetch = fetch
        self.clock = clock or (lambda: int(time.time()*1000)); self.lock = threading.Lock()
        self.anchor = config['anchor']; self.validators = config['validators']
        self.floor = config['minimum_height']; self.age = config['max_age_ms']; self.future = config['max_future_ms']
        if config.get('enabled') is not True or self.anchor['chain_id'] != CHAIN or not all(valid_hash(self.anchor[k]) for k in ('genesis_hash','validator_set_hash')): raise ValueError('invalid operator trust configuration')
        if self.validators['chain_id'] != CHAIN or self.validators['genesis_hash'] != self.anchor['genesis_hash']: raise ValueError('validator network mismatch')
        if not integer(self.floor) or not integer(self.age) or not 1 <= self.age <= 120000 or not integer(self.future) or self.future > 30000: raise ValueError('invalid freshness policy')
        self.bootstrap = config.get('bootstrap_checkpoint')
        if not self.bootstrap: raise ValueError('operator-approved bootstrap checkpoint required')
        self.check(self.bootstrap, None, self.bootstrap['height'])
        if self.path.exists(): self.check(decode(self.path.read_bytes()), self.bootstrap, None)
        else:
            if self.path.with_suffix('.initialized').exists(): raise ValueError('checkpoint missing after initialization')
            cp = self.native(self.bootstrap, [], None, None)['checkpoint']; self.check(cp, self.bootstrap, self.bootstrap['height'])
            atomic_write(self.path, cp); atomic_write(self.path.with_suffix('.initialized'), {'initialized': True})
    def check(self, cp, prev, expected):
        if cp['anchor'] != self.anchor or not integer(cp['height']) or cp['height'] < max(1,self.floor) or not integer(cp['timestamp_ms']) or not all(valid_hash(cp[k]) for k in ('block_hash','balance_root','identity_root')): raise Unavailable('checkpoint invalid')
        if expected is not None and cp['height'] != expected: raise Unavailable('checkpoint height mismatch')
        if prev and (cp['height'] < prev['height'] or cp['timestamp_ms'] < prev['timestamp_ms'] or (cp['height'] == prev['height'] and cp != prev)): raise Unavailable('checkpoint rollback/conflict')
    def native(self, cp, evidence, snapshot, query):
        host = dict(anchor=self.anchor, validators=self.validators, local_checkpoint=cp, now_ms=self.clock(), max_age_ms=self.age, max_future_ms=self.future, min_height=max(self.floor, cp['height'] if cp else 0), query=query)
        data = json.dumps(dict(trusted=host, proof=dict(evidence=evidence,snapshot=snapshot)), separators=(',',':'), ensure_ascii=False).encode()
        if len(data)>48*1024*1024: raise Unavailable('proof envelope exceeds limit')
        try:
            result = subprocess.run([self.binary], input=data, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=12, check=True)
            if len(result.stdout)>128*1024: raise Unavailable('native response exceeds limit')
            out = decode(result.stdout)
        except (OSError, subprocess.SubprocessError, ValueError) as e: raise Unavailable('native verifier unavailable') from e
        if not isinstance(out,dict) or out.get('ok') is not True or not isinstance(out.get('checkpoint'),dict): raise Unavailable('proof rejected')
        return out
    def verify(self, request):
        if set(request) != {'chain_id','genesis_hash','identity_id','device_key','role'} or request['chain_id'] != CHAIN or request['genesis_hash'] != self.anchor['genesis_hash'] or request['role'] != 'kelvin' or not all(valid_hash(request[k]) for k in ('identity_id','device_key')) or request['identity_id']==request['device_key']: raise Rejected('invalid request')
        if not self.lock.acquire(blocking=False): raise Unavailable('verifier busy')
        try:
            cp=decode(self.path.read_bytes()); self.check(cp,self.bootstrap,None)
            status, raw=self.fetch('GET',SNAPSHOT,None,MAX_SNAPSHOT)
            if status!=200: raise Unavailable('snapshot unavailable')
            snap=decode(raw); target=snap['height']
            if not integer(target) or target<cp['height'] or snap.get('proof_required') is not True or not isinstance(snap.get('snapshot'),str) or len(snap['snapshot'].encode())>16*1024*1024: raise Unavailable('snapshot invalid')
            # Bounded resumable batches; a retry can continue from verified state.
            deadline=time.monotonic()+18; count=0; total=0
            while cp['height']<target and count<64 and total<32*1024*1024 and time.monotonic()<deadline:
                batch=[]; size=0; expected=cp['height']
                while expected<target and len(batch)<16 and count<64 and time.monotonic()<deadline:
                    status, data=self.fetch('GET',f'/v1/identity/evidence/{expected+1}',None,MAX_EVIDENCE); count+=1; total+=len(data)
                    if status!=200 or not data: raise Unavailable('evidence unavailable')
                    if size+len(data)>8*1024*1024 or total>32*1024*1024: break
                    batch.append(data.decode('utf-8')); size+=len(data); expected+=1
                if not batch: break
                next_cp=self.native(cp,batch,None,None)['checkpoint']; self.check(next_cp,cp,expected)
                atomic_write(self.path,next_cp); cp=next_cp
            if cp['height']!=target: raise Unavailable('synchronization required; retry')
            q=dict(kind='device',identity_id=request['identity_id'],device_key=request['device_key'],role='kelvin')
            out=self.native(cp,[],snap['snapshot'],q); self.check(out['checkpoint'],cp,target)
            r=out.get('result') or {}; now=self.clock()
            if out.get('within_freshness_policy') is not True or not now-self.age<=cp['timestamp_ms']<=now+self.future or r.get('kind')!='device' or r.get('enrollment_verified_at_checkpoint') is not True or r.get('height')!=target or any(r.get(k)!=request[k] for k in ('identity_id','device_key','role')): raise Unavailable('device not verified')
            return dict(request,active=True,height=target,timestamp_ms=cp['timestamp_ms'])
        finally: self.lock.release()

class Gateway(ThreadingHTTPServer):
    daemon_threads=True
    def __init__(self, port, upstream_port, upstream_token, verifier_token, config, checkpoint, binary):
        self.upstream_port=upstream_port; self.upstream_token=upstream_token; self.verifier_token=verifier_token
        self.limits=threading.Lock(); self.windows={k:deque() for k in ('read','submit','verify')}; self.slots=threading.BoundedSemaphore(8)
        self.state_lock=open(str(checkpoint)+".lock", "a")
        fcntl.flock(self.state_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.verifier=Verifier(config,checkpoint,binary,self.fetch)
        self.connection_slots=threading.BoundedSemaphore(16)
        super().__init__(('127.0.0.1',port),Handler)
    def process_request(self, request, client_address):
        if not self.connection_slots.acquire(blocking=False):
            self.shutdown_request(request); return
        try: super().process_request(request,client_address)
        except BaseException:
            self.connection_slots.release(); raise
    def process_request_thread(self, request, client_address):
        try: super().process_request_thread(request,client_address)
        finally: self.connection_slots.release()
    def server_close(self):
        super().server_close(); self.state_lock.close()
    def admit(self, kind):
        with self.limits:
            now=time.monotonic(); q=self.windows[kind]
            while q and q[0]<=now-1: q.popleft()
            if len(q)>={'read':24,'submit':2,'verify':4}[kind]: return False
            q.append(now); return True
    def fetch(self, method, path, body, limit):
        conn=http.client.HTTPConnection('127.0.0.1', self.upstream_port, timeout=5)
        try:
            conn.request(method,path,body=body,headers={'Authorization':'Bearer '+self.upstream_token,'Content-Type':'application/json','Accept':'application/json'})
            r=conn.getresponse(); data=r.read(limit+1)
            if len(data)>limit or 300<=r.status<400: raise Unavailable('upstream response rejected')
            return r.status,data
        finally: conn.close()
class Handler(BaseHTTPRequestHandler):
    def setup(self): self.request.settimeout(8); super().setup()
    def log_message(self,*args): pass
    def output(self,status,data):
        self.send_response(status); self.send_header('Content-Type','application/json'); self.send_header('Cache-Control','no-store'); self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data)
    def error_json(self,status,error): self.output(status,json.dumps({'error':error}).encode())
    def do_GET(self): self.handle_route(False)
    def do_POST(self): self.handle_route(True)
    def handle_route(self,post):
        path=self.path
        if post and path==VERIFY:
            if not hmac.compare_digest(self.headers.get('Authorization','').encode(),('Bearer '+self.server.verifier_token).encode()): return self.error_json(401,'unauthorized')
            kind='verify'
        elif post and path==SUBMIT: kind='submit'
        elif not post and (path==SNAPSHOT or EVIDENCE.fullmatch(path)): kind='read'
        else: return self.error_json(404,'identity route only')
        if not self.server.admit(kind) or not self.server.slots.acquire(blocking=False): return self.error_json(429,'retry later')
        try:
            data=None
            if post:
                if self.headers.get('Transfer-Encoding') or len(self.headers.get_all('Content-Length',[]))!=1 or self.headers.get_content_type()!='application/json': return self.error_json(400,'invalid framing')
                size=int(self.headers['Content-Length'])
                if not 1<=size<=4096: return self.error_json(413,'request too large')
                data=self.rfile.read(size)
                if len(data)!=size: return self.error_json(400,'truncated request')
                request=decode(data)
                if not isinstance(request,dict): return self.error_json(400,'invalid body')
            if kind=='verify': return self.output(200,json.dumps(self.server.verifier.verify(request)).encode())
            if kind=='submit':
                # Limit the public ingress to nonfinancial operations. Consensus verifies signatures.
                payload=request.get('payload') or {}; op=payload.get('operation') or {}
                if payload.get('chain_id')!=CHAIN or payload.get('genesis_hash')!=self.server.verifier.anchor['genesis_hash'] or op.get('kind') not in ('identity_register','device_enroll','name_claim'):
                    return self.error_json(400,'identity operation only')
                if op.get('kind')=='device_enroll' and op.get('role')!='kelvin': return self.error_json(400,'Kelvin role required')
            status,raw=self.server.fetch('POST' if post else 'GET',path,data,4096 if post else MAX_SNAPSHOT if path==SNAPSHOT else MAX_EVIDENCE)
            self.output(status,raw)
        except Rejected: self.error_json(400,'invalid verification request')
        except (Unavailable,OSError,ValueError,KeyError,TypeError,AttributeError,http.client.HTTPException): self.error_json(503,'identity network unavailable or proof rejected')
        finally: self.server.slots.release()

def main():
    p=argparse.ArgumentParser(); p.add_argument('--config',type=Path,required=True); p.add_argument('--checkpoint',type=Path,required=True); p.add_argument('--binary',required=True); p.add_argument('--port',type=int,default=29400); p.add_argument('--upstream-port',type=int,default=29330); p.add_argument('--upstream-token-file',type=Path,required=True); p.add_argument('--verifier-token-file',type=Path,required=True); a=p.parse_args()
    os.umask(0o077); upstream=a.upstream_token_file.read_text().strip(); token=a.verifier_token_file.read_text().strip()
    if len(token)<32 or len(upstream)<32 or token==upstream or not 1024<=a.port<=65535 or not 1024<=a.upstream_port<=65535 or a.port==a.upstream_port: p.error('invalid service configuration')
    with Gateway(a.port,a.upstream_port,upstream,token,decode(a.config.read_bytes()),a.checkpoint,a.binary) as server: server.serve_forever()
if __name__=='__main__': main()
