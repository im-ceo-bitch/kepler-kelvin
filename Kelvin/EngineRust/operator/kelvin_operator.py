#!/usr/bin/env python3
"""Local Kelvin operator: validated plans, explicit approval, durable per-step custody.
This process does not listen on the network. Remote callers can only request/status/catalog.
"""
import argparse, contextlib, hashlib, json, os, pathlib, re, sqlite3, stat, sys, time, uuid, fcntl
import sys
sys.dont_write_bytecode=True
from urllib.parse import urlsplit
from kelvin_adapters import Adapter, AdapterError

AGENTS=("kelvin","kelvin-engineer","sales-agency","sales-freelance","sales-linkedin")
PROFILES=("imported","sales-agency","sales-freelance","sales-linkedin")
MAX_BYTES=12000
RULES={
 "mac.activate":("bundle",), "mac.click":("bundle","x","y"),"mac.key":("bundle","key"),
 "mac.type":("bundle","text"),"mac.scroll":("bundle","delta"),"mac.clipboard":("text",),
 "mac.screenshot":(), "mac.inspect":("bundle",),"mac.clipboard_read":(),
 "browser.run":("profile","url","steps"),
 "git.status":("project",),"git.diff":("project",),"git.fetch":("project",),"git.apply":("project","artifact","commit"),"git.commit":("project","tree","text"),"git.push":("project","branch","commit"),
 "github.runs":("project",),"github.workflow":("project","workflow","ref"),
 "cloudflare.deployments":("project",),"cloudflare.deploy":("project","commit"),
 "xcode.list":("project",),"xcode.build":("project",),"xcode.test":("project",),"xcode.launch":("project",),"xcode.build_install_launch":("project",),
 "mcp.list":("server",),"mcp.call":("server","tool","arguments","schema_sha256"),
 "telegram.send":("bot","text"),"telegram.document":("bot","artifact"),
 "agent.batch":("queries",),"model.gemini":("text",),"memory.search":("text",),"memory.digest":(),"script.run":("script",)
}
SALES={"browser.run","mcp.list","mcp.call","telegram.send","telegram.document","agent.batch","script.run","memory.search","memory.digest"}
ID=re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$")
BUNDLE=re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9.-]{0,199}$")
HEX=re.compile(r"^[a-f0-9]{64}$")
class Denied(Exception):pass
def require(x,msg="invalid or unauthorized request"):
    if not x:raise Denied(msg)
def canonical(v):return json.dumps(v,sort_keys=True,separators=(",",":"),ensure_ascii=False,allow_nan=False)
def strict_json(v):
    def pairs(xs):
        d={}
        for k,x in xs:
            require(k not in d,"duplicate JSON key");d[k]=x
        return d
    def bad(_):raise Denied("nonfinite number")
    return json.loads(v,object_pairs_hook=pairs,parse_constant=bad)
def digest(v):return hashlib.sha256(canonical(v).encode()).hexdigest()
def valid_id(x):return isinstance(x,str) and ID.fullmatch(x) is not None
def textval(x,n=4000):return isinstance(x,str) and bool(x.strip()) and len(x.encode())<=n and "\x00" not in x
def uid(x): 
    try:return str(uuid.UUID(x))==x
    except (ValueError,TypeError,AttributeError):return False
def exact(v,keys):require(isinstance(v,dict) and set(v)==set(keys))
def url_ok(x):
    if not textval(x,1500):return False
    try:
        u=urlsplit(x);return u.scheme=="https" and bool(u.hostname) and not u.username and not u.password and u.port in (None,443) and not u.fragment
    except ValueError:return False
def validate_plan(plan,agent):
    require(agent in AGENTS)
    exact(plan,["steps"]); steps=plan["steps"];require(isinstance(steps,list) and 1<=len(steps)<=8)
    require(len(canonical(plan).encode())<=MAX_BYTES)
    for s in steps:
        require(isinstance(s,dict) and s.get("operation") in RULES)
        op=s["operation"];exact(s,("operation",)+RULES[op])
        require(agent in AGENTS[:2] or op in SALES)
        for k in ("project","profile","server","tool","bot","artifact","script"):
            if k in s:require(valid_id(s[k]))
        if "bundle" in s:require(isinstance(s["bundle"],str) and BUNDLE.fullmatch(s["bundle"]))
        if "text" in s:require(textval(s["text"]))
        if "branch" in s or "ref" in s:
            for k in ("branch","ref"):
                if k in s:require(valid_id(s[k]) and ".." not in s[k] and s[k]!="HEAD")
        for field in ("commit","tree"):
            if field in s:require(isinstance(s[field],str) and re.fullmatch(r"[a-f0-9]{40}",s[field]))
        if "workflow" in s:require(valid_id(s["workflow"]) and s["workflow"].endswith((".yml",".yaml")))
        if op=="mac.click":require(all(type(s[k]) is int and 0<=s[k]<=16384 for k in ("x","y")))
        if op=="mac.scroll":require(type(s["delta"]) is int and 0<abs(s["delta"])<=30)
        if op=="mac.key":require(s["key"] in ("return","escape","tab","left","right","down","up","delete"))
        if op=="mcp.call":
            require(isinstance(s["arguments"],dict) and isinstance(s["schema_sha256"],str) and HEX.fullmatch(s["schema_sha256"]))
        if op=="browser.run":
            require(s["profile"] in PROFILES and url_ok(s["url"]) and isinstance(s["steps"],list) and 1<=len(s["steps"])<=12)
            for b in s["steps"]:
                require(isinstance(b,dict) and b.get("action") in ("snapshot","click","fill","upload","assert_text","goto","scroll"))
                act=b["action"];fields={"snapshot":(),"click":("role","name"),"fill":("label","text"),"upload":("label","artifact"),"assert_text":("text",),"goto":("url",),"scroll":("delta",)}[act]
                exact(b,("action",)+fields)
                for k in ("name","label","text"):
                    if k in b: require(textval(b[k]))
                if act=="click":require(b["role"] in ("button","link","menuitem","tab","checkbox","radio"))
                if act=="upload":require(valid_id(b["artifact"]))
                if act=="goto":require(url_ok(b["url"]))
                if act=="scroll":require(type(b["delta"]) is int and abs(b["delta"])<=2000)
        if op=="agent.batch":
            qs=s["queries"];require(isinstance(qs,list) and 1<=len(qs)<=2)
            for q in qs:
                exact(q,["agent","text"]);require(q["agent"] in AGENTS and textval(q["text"],3000) and (agent in AGENTS[:2] or q["agent"]==agent))
    return plan

def private_root(p):
    p=pathlib.Path(p).expanduser()
    require(p.is_absolute() and ".openclaw" not in p.parts and p!=pathlib.Path.home())
    p.mkdir(mode=0o700,parents=True,exist_ok=True)
    st=p.lstat()
    require(p.resolve()==p and stat.S_ISDIR(st.st_mode) and st.st_uid==os.getuid() and not st.st_mode & 0o077,"private root required")
    return p
def read_private(p,limit=256*1024):
    p=pathlib.Path(p);fd=os.open(p,os.O_RDONLY|os.O_NOFOLLOW)
    with os.fdopen(fd,"rb") as f:
        s=os.fstat(f.fileno());require(stat.S_ISREG(s.st_mode) and s.st_uid==os.getuid() and not s.st_mode&0o077 and s.st_size<=limit,"private file required")
        b=f.read(limit+1);require(len(b)<=limit);return b
def write_new(p,b):
    fd=os.open(p,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"wb") as f:f.write(b);f.flush();os.fsync(f.fileno())
def load_config(root):
    p=root/"operator-config.json"
    if not p.exists():return {"version":1}
    c=json.loads(read_private(p));require(isinstance(c,dict) and c.get("version")==1);return c
def now():return int(time.time())
def catalog():return {"version":1,"operations":RULES,"profiles":PROFILES,"remote_execution":False,"approval":"exact plan + local configuration digest","outputs":"local only"}
class Queue:
    def __init__(self,root):
        self.root=private_root(root);p=self.root/"operator.sqlite"
        if not p.exists():
            try:write_new(p,b"")
            except FileExistsError:pass
        read_private(p,64*1024*1024)
        self.db=sqlite3.connect(p,timeout=10,isolation_level=None)
        self.db.row_factory=sqlite3.Row
        self.db.executescript("""PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;
        CREATE TABLE IF NOT EXISTS jobs(id TEXT PRIMARY KEY,agent TEXT NOT NULL,plan TEXT NOT NULL,digest TEXT NOT NULL,
          state TEXT NOT NULL,config_digest TEXT,created INTEGER NOT NULL,updated INTEGER NOT NULL,next_step INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS steps(job TEXT NOT NULL,number INTEGER NOT NULL,state TEXT NOT NULL,artifact TEXT,
          PRIMARY KEY(job,number));""")
    @contextlib.contextmanager
    def tx(self):
        self.db.execute("BEGIN IMMEDIATE")
        try:yield
        except BaseException:self.db.execute("ROLLBACK");raise
        else:self.db.execute("COMMIT")
    def row(self,i):
        require(uid(i));r=self.db.execute("SELECT * FROM jobs WHERE id=?",(i,)).fetchone();require(r is not None,"unknown workflow");return r
    def public(self,i):
        r=self.row(i);return {k:r[k] for k in ("id","agent","digest","state","created","updated","next_step")}
    def request(self,i,agent,plan):
        require(uid(i));validate_plan(plan,agent);p=canonical(plan);d=digest({"agent":agent,"plan":plan})
        with self.tx():
            r=self.db.execute("SELECT digest FROM jobs WHERE id=?",(i,)).fetchone()
            if r:require(r["digest"]==d,"workflow identity conflict")
            else:
                require(self.db.execute("SELECT count(*) FROM jobs").fetchone()[0]<1000,"workflow journal full")
                self.db.execute("INSERT INTO jobs VALUES(?,?,?,?,?,?,?, ?,0)",(i,agent,p,d,"pending",None,now(),now()))
        return self.public(i)
    def review(self,i):
        r=dict(self.row(i));r["plan"]=json.loads(r["plan"])
        r["current_config_digest"]=digest(load_config(self.root))
        return r
    def approve(self,i,expected,config_digest):
        with self.tx():
            r=self.row(i);require(r["state"]=="pending" and r["digest"]==expected and digest(load_config(self.root))==config_digest,"approval changed")
            require(now()-r["created"]<=86400,"request expired")
            self.db.execute("UPDATE jobs SET state='approved',config_digest=?,updated=? WHERE id=?",(config_digest,now(),i))
        return self.public(i)
    def deny(self,i):
        with self.tx():
            r=self.row(i);require(r["state"] in ("pending","approved"))
            self.db.execute("UPDATE jobs SET state='denied',updated=? WHERE id=?",(now(),i))
        return self.public(i)
    def execute(self,i,adapter_cls=Adapter):
        # Single desktop/workflow lock shared by all paired devices and legacy replacement publishers.
        global_root=private_root(pathlib.Path.home()/"Library/Application Support/Kelvin/Engine/operator-global")
        lockp=global_root/"operator.lock";fd=os.open(lockp,os.O_WRONLY|os.O_CREAT|os.O_NOFOLLOW,0o600)
        with os.fdopen(fd,"wb") as lock:
            st=os.fstat(lock.fileno());require(stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid() and not st.st_mode&0o077)
            try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError:raise Denied("operator busy")
            r=self.row(i);require(r["state"]=="approved" and now()-r["updated"]<=900,"exact fresh approval required")
            config=load_config(self.root);require(r["config_digest"]==digest(config),"configuration changed")
            plan=validate_plan(json.loads(r["plan"]),r["agent"])
            adapter=adapter_cls(self.root,config)
            # Preflight all local scope/config bindings before reserving any side effects.
            for s in plan["steps"]:adapter.preflight(s,r["agent"])
            with self.tx():
                require(self.row(i)["state"]=="approved")
                self.db.execute("UPDATE jobs SET state='running',updated=? WHERE id=?",(now(),i))
            dest=private_root(self.root/"results"/i)
            for n,s in enumerate(plan["steps"]):
                with self.tx():
                    self.db.execute("INSERT INTO steps VALUES(?,?,?,NULL)",(i,n,"running"))
                try:
                    out=adapter.execute(s,dest,n,r["agent"])
                    path=dest/f"step-{n}.json";write_new(path,canonical(out).encode())
                    with self.tx():
                        self.db.execute("UPDATE steps SET state='completed',artifact=? WHERE job=? AND number=?",(path.name,i,n))
                        self.db.execute("UPDATE jobs SET next_step=?,updated=? WHERE id=?",(n+1,now(),i))
                except BaseException:
                    # An external service may have committed before losing its response.
                    with self.tx():
                        self.db.execute("UPDATE steps SET state='uncertain' WHERE job=? AND number=?",(i,n))
                        self.db.execute("UPDATE jobs SET state='uncertain',updated=? WHERE id=?",(now(),i))
                    raise Denied("step uncertain; inspect target and local artifacts; never auto-retry")
            with self.tx():self.db.execute("UPDATE jobs SET state='completed',updated=? WHERE id=?",(now(),i))
            return self.public(i)
    def recover(self):
        global_root=private_root(pathlib.Path.home()/"Library/Application Support/Kelvin/Engine/operator-global")
        fd=os.open(global_root/"operator.lock",os.O_WRONLY|os.O_CREAT|os.O_NOFOLLOW,0o600)
        with os.fdopen(fd,"wb") as f:
            fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)
            with self.tx():
                self.db.execute("UPDATE steps SET state='uncertain' WHERE state='running'")
                self.db.execute("UPDATE jobs SET state='uncertain',updated=? WHERE state='running'",(now(),))
    def remote(self,request):
        require(isinstance(request,dict))
        op=request.get("operation")
        if op=="operator.catalog":exact(request,["operation"]);return catalog()
        if op=="operator.status":exact(request,["operation","id"]);return self.public(request["id"])
        if op=="operator.request":
            exact(request,["operation","id","agent","plan"]);return self.request(request["id"],request["agent"],request["plan"])
        raise Denied("remote operation denied")
def main():
    os.umask(0o077)
    p=argparse.ArgumentParser();p.add_argument("--root",required=True);sub=p.add_subparsers(dest="cmd",required=True)
    sub.add_parser("remote");sub.add_parser("list");sub.add_parser("recover");sub.add_parser("catalog")
    for name in ("review","deny","execute"):
        s=sub.add_parser(name);s.add_argument("id")
    s=sub.add_parser("approve");s.add_argument("id");s.add_argument("digest");s.add_argument("config_digest")
    s=sub.add_parser("request-local");s.add_argument("agent",choices=AGENTS);s.add_argument("plan")
    a=p.parse_args();q=Queue(a.root)
    if a.cmd=="remote":
        b=sys.stdin.buffer.read(MAX_BYTES+513);require(len(b)<=MAX_BYTES+512);r=q.remote(strict_json(b))
    elif a.cmd=="catalog":r=catalog()
    elif a.cmd=="list":r=[q.public(x[0]) for x in q.db.execute("SELECT id FROM jobs ORDER BY created DESC LIMIT 100")]
    elif a.cmd=="recover":q.recover();r={"recovered":"uncertain"}
    elif a.cmd=="review":r=q.review(a.id)
    elif a.cmd=="approve":r=q.approve(a.id,a.digest,a.config_digest)
    elif a.cmd=="deny":r=q.deny(a.id)
    elif a.cmd=="execute":r=q.execute(a.id)
    elif a.cmd=="request-local":r=q.request(str(uuid.uuid4()),a.agent,json.loads(read_private(a.plan,MAX_BYTES)))
    print(canonical(r))
if __name__=="__main__":
    try:main()
    except (Denied,AdapterError,ValueError,OSError,sqlite3.Error,TypeError,KeyError):
        print("Kelvin operator denied, unavailable or uncertain. Inspect local status.",file=sys.stderr);sys.exit(1)
