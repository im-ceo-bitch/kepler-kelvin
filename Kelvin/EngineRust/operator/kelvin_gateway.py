#!/usr/bin/env python3
"""Existing Kelvin Connect v2 device wire, reimplemented without OpenClaw.
Use only after owner-approved publisher drain. No automatic cutover or legacy poll.
"""
import argparse, fcntl, hashlib, json, os, pathlib, re, sqlite3, time, uuid
import sys
sys.dont_write_bytecode=True
from urllib.parse import urlsplit
from kelvin_operator import AGENTS,Queue,private_root,read_private,write_new,canonical,uid,require,Denied,digest
from kelvin_adapters import http_json,proc,AdapterError,credential
RECEIPT_KEYS={"publisher","job_id","claim_id","attempt_id","result_sha256","terminal_status","receipt_id","committed_at"}
SKILLS=["build-and-launch-ios","kelvin-eng","mac-computer-control","mac-health-report","sales-bridge"]
def digest_result(ok,text):return hashlib.sha256(json.dumps([ok,text],ensure_ascii=False,separators=(",",":")).encode()).hexdigest()
class Wire:
    def __init__(self,config):
        c=dict(config);origin=c.get("origin",c.get("site"));require(isinstance(origin,str))
        u=urlsplit(origin)
        require(u.scheme=="https" and u.hostname and not u.username and not u.password and u.path in ("","/") and not u.query and not u.fragment and u.port in (None,443))
        if "site" in c:require(c["site"].rstrip("/")==origin.rstrip("/"))
        require(uid(c["device_id"]) and isinstance(c["device_key"],str) and re.fullmatch(r"[a-f0-9]{64}",c["device_key"]))
        require(c["publisher"] in ("kelvin-connect","kelvin-connect-primary","kelvin-connect-secondary"))
        bearer=c.get("site_bearer")
        if "site_bearer_file" in c:
            require(bearer is None);bearer=credential(c["site_bearer_file"])
        # Existing private Sites transport requires its local service credential.
        require(isinstance(bearer,str) and 10<len(bearer)<=16384 and not any(ord(x)<33 or ord(x)>126 for x in bearer))
        self.site_bearer=bearer;self.c=c;self.c["origin"]=origin.rstrip("/");self.origin=origin.rstrip("/")
    def post(self,route,body):
        return http_json(self.origin+route,body,{"OAI-Sites-Authorization":"Bearer "+self.site_bearer,"X-Kelvin-Id":self.c["device_id"],"X-Kelvin-Device":self.c["device_key"]},timeout=35)
    def owner_tool(self,name,args):
        require(name in ("claim_drain_status","set_claim_pause","capabilities","health"))
        if name=="set_claim_pause":require(args in ({"mode":"pause"},{"mode":"resume"}))
        else:require(args=={})
        i=str(uuid.uuid4());body={"jsonrpc":"2.0","id":i,"method":"tools/call","params":{"name":"kelvin_"+name,"arguments":args}}
        # Do not fabricate an owner identity header. Hosting must authorize this request.
        r=http_json(self.origin+"/mcp",body,{"OAI-Sites-Authorization":"Bearer "+self.site_bearer},timeout=35)
        require(r.get("jsonrpc")=="2.0" and r.get("id")==i and "error" not in r)
        result=r.get("result",{});require(result.get("isError") is not True and len(result.get("content",[]))==1)
        data=json.loads(result["content"][0]["text"]);require(isinstance(data,dict) and data.get("status")=="OK" and "error" not in data)
        return data
class Gateway:
    def __init__(self,root,wire,runner=None):
        self.root=private_root(root);self.wire=wire;self.runner=runner or self.run_engine
        p=self.root/"gateway.sqlite"
        if not p.exists():
            try:write_new(p,b"")
            except FileExistsError:pass
        read_private(p,64*1024*1024)
        self.db=sqlite3.connect(p,isolation_level=None);self.db.row_factory=sqlite3.Row
        self.db.executescript("""PRAGMA journal_mode=WAL;PRAGMA synchronous=FULL;
        CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS attempts(id TEXT PRIMARY KEY,state TEXT NOT NULL,job TEXT,result TEXT,receipt TEXT);
        CREATE UNIQUE INDEX IF NOT EXISTS one_gateway_job ON attempts(json_extract(job,'$.id')) WHERE job IS NOT NULL;""")
        ident=digest({k:wire.c[k] for k in ("publisher","origin","device_id")})
        self.db.execute("INSERT OR IGNORE INTO meta VALUES('identity',?)",(ident,))
        require(self.db.execute("SELECT value FROM meta WHERE key='identity'").fetchone()[0]==ident,"publisher identity changed")
    def heartbeat(self):
        # Report exactly which roles are implemented; readiness means protocol support, not model auth.
        return self.wire.post("/device/poll",{"device_transport_protocol":"kelvin-transport-v2","meta":{
            "version":"Kelvin Engine 1.0.0 candidate","gateway_status":"OK","routing_protocol":"kelvin-gateway-v2",
            "agents":[{"id":a,"name":a} for a in AGENTS],"skills":[{"id":x,"name":x,"eligible":False} for x in SKILLS]}})
    def pending(self):return self.db.execute("SELECT * FROM attempts WHERE state NOT IN ('confirmed','empty') ORDER BY rowid LIMIT 1").fetchone()
    def run_engine(self,job):
        task=job["task"];agent=job["agent_id"];require(agent in AGENTS)
        binpath=pathlib.Path(__file__).resolve().parent.parent/"kelvin-engine"
        if task=="maintenance:diagnose":
            mode,text="tool","system.health"
        elif task.startswith("operator:"):
            # Exact JSON typed request; Python queue will validate every step and require local approval.
            plan=json.loads(task[len("operator:"):]);return Queue(self.root/"operator").request(job["id"],agent,plan)
        elif task.startswith("operator-status:"):
            return Queue(self.root/"operator").public(task.split(":",1)[1])
        elif task.startswith("maintenance:"):
            return {"outcome":"unsupported_maintenance"}
        else:mode,text="answer",task
        b={"id":job["id"],"mode":mode,"text":text,"mayExecute":True,"protocolVersion":2,"agent":agent,"providerPreference":"auto"}
        r=json.loads(proc([str(binpath),"--db",str(self.root/"engine.sqlite"),"remote-task"],self.root,300,canonical(b)))
        require(r["id"]==job["id"]);return r
    def set(self,i,state,job=None,result=None,receipt=None):
        self.db.execute("UPDATE attempts SET state=?,job=COALESCE(?,job),result=COALESCE(?,result),receipt=COALESCE(?,receipt) WHERE id=?",
        (state,canonical(job) if job is not None else None,canonical(result) if result is not None else None,canonical(receipt) if receipt is not None else None,i))
    def completion(self,row):
        i=row["id"];job=json.loads(row["job"]);body=json.loads(row["result"])
        ack=self.wire.post("/device/v2/complete",body);r=ack.get("receipt",{});require(ack.get("status")=="ACK" and set(r)==RECEIPT_KEYS)
        require(r["publisher"]==self.wire.c["publisher"] and r["job_id"]==job["id"] and r["claim_id"]==job["claim"] and r["attempt_id"]==i and uid(r["receipt_id"]))
        require(r["result_sha256"]==digest_result(body["ok"],body["result"]) and type(r["committed_at"]) is int and r["committed_at"]>0)
        require(r["terminal_status"] in (("completed","cancel_requested_finished") if body["ok"] else ("failed","cancel_requested_finished")))
        self.set(i,"ack",receipt=r);self.confirm(self.pending())
    def confirm(self,row):
        r=json.loads(row["receipt"]);x=self.wire.post("/device/v2/receipt/confirm",r)
        require(x.get("status")=="CONFIRMED" and x.get("receipt_id")==r["receipt_id"]);self.set(row["id"],"confirmed")
    def finish(self,i,job,ok,result):
        body={"job_id":job["id"],"claim_id":job["claim"],"attempt_id":i,"ok":ok,"result":result[:12000]}
        self.set(i,"result",result=body);self.completion(self.pending())
    def step(self,admit=False):
        row=self.pending()
        if row:
            i,state=row["id"],row["state"]
            if state=="ack":self.confirm(row);return
            if state=="result":self.completion(row);return
            if state=="running":
                # Process may have committed, do not redispatch. Preserve ambiguity on gateway too.
                self.finish(i,json.loads(row["job"]),False,"Execution interrupted; outcome uncertain. Verify locally before retry.");return
            # An ambiguous send uses LOOKUP only, never a fresh identity or a blind retry.
            x=self.wire.post("/device/v2/claim/lookup",{"request_id":i})
        else:
            if not admit:return
            h=self.heartbeat()
            require(h.get("status")=="OK" and h.get("device_transport_protocol")=="kelvin-transport-v2")
            if not h.get("claim_admission_open") or not h.get("eligible_queued_count"):return
            i=str(uuid.uuid4());self.db.execute("INSERT INTO attempts VALUES(?,'reserved',NULL,NULL,NULL)",(i,))
            x=self.wire.post("/device/v2/claim",{"request_id":i})
        require(x.get("request_id")==i)
        if x.get("status")=="NO_JOB":self.set(i,"empty");return
        # Unknown/reserved/terminal without local receipt is a review blocker, not a new claim.
        require(x.get("status") in ("CLAIMED","CANCEL_REQUESTED") and x.get("publisher")==self.wire.c["publisher"],"claim reconciliation required")
        if x.get("status")=="CANCEL_REQUESTED":
            j={"id":x["job_id"],"claim":x["claim_id"],"attempt_id":x["attempt_id"]}
            require(uid(j["id"]) and uid(j["claim"]) and j["attempt_id"]==i);self.set(i,"running",job=j)
            self.finish(i,j,False,"Cancelled before local dispatch");return
        j=x["job"];require(uid(j["id"]) and uid(j["claim"]) and j["attempt_id"]==i and j["agent_id"] in AGENTS and isinstance(j["task"],str) and 0<len(j["task"].encode())<=12000)
        if not admit:
            # Drain mode never starts a previously undispatched job.
            self.set(i,"running",job=j);self.finish(i,j,False,"Claim held during maintenance; not dispatched");return
        self.set(i,"running",job=j)
        try:
            r=self.runner(j)
            ok=r.get("outcome")=="completed" or r.get("state") in ("pending","approved","completed","denied","uncertain","running");result=r.get("text") if isinstance(r.get("text"),str) else canonical(r)
        except Exception:ok=False;result="Local executor failed or uncertain; inspect local queue; no automatic retry."
        self.finish(i,j,ok,result)

def main():
    os.umask(0o077);p=argparse.ArgumentParser();p.add_argument("--root",required=True);p.add_argument("--config",required=True);p.add_argument("--serve",action="store_true");p.add_argument("--admit",action="store_true");p.add_argument("--confirm-exclusive",action="store_true")
    a=p.parse_args();require(not a.admit or a.confirm_exclusive,"legacy publisher must be drained")
    root=private_root(a.root);w=Wire(json.loads(read_private(a.config)));g=Gateway(root,w)
    fd=os.open(root/"gateway.lock",os.O_WRONLY|os.O_CREAT|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"wb") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        while True:
            draining=(root/"drain").exists()
            g.step(admit=a.admit and not draining)
            if draining and g.pending() is None:break
            if not a.serve:break
            time.sleep(7)
if __name__=="__main__":
    try:main()
    except (Denied,AdapterError,ValueError,OSError,KeyError,sqlite3.Error):
        print("Kelvin Connect stopped safely; verify private custody and publisher before restarting.",file=__import__("sys").stderr);raise SystemExit(1)
