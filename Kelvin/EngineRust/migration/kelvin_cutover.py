#!/usr/bin/env python3
"""Explicit Mac user-session cutover. Never purges legacy data or modifies system services."""
import argparse, os, pathlib, plistlib, re, sqlite3, sys, time, stat, json, fcntl
sys.dont_write_bytecode=True
from release_common import *
from kelvin_backup import DiskImage
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/"operator"))
from kelvin_gateway import Wire
from kelvin_operator import load_config
from kelvin_telegram import Telegram
CAPS = tuple("durable_tasks codex_subscription claude_subscription gemini_fallback agent_routing browser_profiles native_mac_control file_project_tools github_cloudflare xcode_simulator telegram_chatplace mcp_skills_plugins schedule_watchdog memory_history sales_agents legacy_connect background_worker backup_restore sleep_reconnect single_executor".split())
PRE = ("signed_build","isolated_workflows","inventory_complete","credentials_enrolled","legacy_local_idle","exclusive_telegram","native_backend_ready","rollback_rehearsal")
LIVE = ("fresh_heartbeats","native_worker_ready","telegram_identity","no_legacy_executor")
KNOWN = {"ai.salesengine.scheduler","ai.kelvin.watchdog","ai.kelvin.connect","ai.salesengine.runtime","ai.kelvin.remote-fallback","ai.openclaw.gateway","ai.kelvin.connect.secondary"}
PREFIX="ac.kelvin.migration."
LABEL=re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,100}$")
def relevant(s):return bool(re.search(r"openclaw|kelvin|salesengine|sellbird",s,re.I))
def drained(x):
    return (x.get("status")=="OK" and x.get("scope")=="this publisher only"
       and all(x.get(k) is True for k in ("claim_pause_supported","claims_paused","stable_snapshot","cloud_claims_drained"))
       and x.get("claim_operation_in_flight") is False
       and all(type(x.get(k)) is int and x[k]==0 for k in ("queued_count","outstanding_count","unconfirmed_receipts_count")))
def overlap(a,b):return a==b or a.is_relative_to(b) or b.is_relative_to(a)
def path(v):return pathlib.Path(v)
def exact_keys(obj,keys):check(isinstance(obj,dict) and set(obj)==set(keys),"Unexpected or missing manifest fields")
def launch_plist(label,args):
    return plistlib.dumps({"Label":label,"ProgramArguments":list(map(str,args)),"RunAtLoad":True,
          "KeepAlive":{"SuccessfulExit":False},"ThrottleInterval":30,"ExitTimeOut":300,
          "LimitLoadToSessionType":"Aqua","ProcessType":"Background",
          "StandardOutPath":"/dev/null","StandardErrorPath":"/dev/null"},sort_keys=True)
class Mac:
    def __init__(self,home):
        self.home=home;self.domain=f"gui/{os.getuid()}";self.agents=home/"Library/LaunchAgents"
        self.ctl("/bin/launchctl","print",self.domain)
    def ctl(self,*a,allow=False):return run(a,timeout=60,allow_failure=allow)
    def loaded(self,label):
        r=self.ctl("/bin/launchctl","print",self.domain+"/"+label,allow=True)
        if r.returncode==0:return True
        check(b"Could not find service" in r.stderr or b"No such process" in r.stderr,"Unknown launchctl state")
        return False
    def running(self,label):
        r=self.ctl("/bin/launchctl","print",self.domain+"/"+label,allow=True)
        if r.returncode:return False
        return bool(re.search(rb"(?m)^\s*state = running\s*$",r.stdout) and re.search(rb"(?m)^\s*pid = [1-9]\d*\s*$",r.stdout))
    def disabled(self,label):
        r=self.ctl("/bin/launchctl","print-disabled",self.domain)
        m=re.search(rb'"'+re.escape(label.encode())+rb'"\s*=>\s*(disabled|enabled|true|false)',r.stdout)
        return bool(m and m.group(1) in (b"disabled",b"true"))
    def disable(self,label):self.ctl("/bin/launchctl","disable",self.domain+"/"+label)
    def enable(self,label):self.ctl("/bin/launchctl","enable",self.domain+"/"+label)
    def stop(self,label):
        if self.loaded(label):self.ctl("/bin/launchctl","bootout",self.domain+"/"+label)
        check(not self.loaded(label),"Service failed to stop")
    def start(self,label,p):
        self.enable(label)
        if not self.loaded(label):self.ctl("/bin/launchctl","bootstrap",self.domain,p)
        check(self.loaded(label),"Service did not load")
    def discover(self):
        found={}
        for folder in (self.agents,path("/Library/LaunchAgents"),path("/Library/LaunchDaemons")):
            if not folder.exists():continue
            for p in folder.glob("*.plist"):
                try:
                    with p.open("rb") as f:d=plistlib.load(f)
                    label=d.get("Label","");match=relevant(label+" "+str(d.get("ProgramArguments",[]))+" "+str(d.get("Program","")))
                except Exception:
                    check(not relevant(p.name),"Unreadable matching service plist");continue
                if not match or label.startswith(PREFIX):continue
                check(folder==self.agents and LABEL.fullmatch(label) and p.name==label+".plist","System or unexpected legacy service; manual review required")
                check(label not in found)
                owned(p,self.home,"file");found[label]=p
        r=self.ctl("/bin/launchctl","list")
        for l in r.stdout.decode(errors="replace").splitlines():
            cols=l.split()
            if len(cols)>=3 and relevant(cols[-1]) and not cols[-1].startswith(PREFIX) and not re.fullmatch(r"application\.com\.kelvin\.ac\.[0-9]+(?:\.[0-9]+)*",cols[-1]):
                check(cols[-1] in found,"Loaded legacy service without reviewed plist")
        return found
    def no_legacy_processes(self,roots):
        r=run(["/bin/ps","-axo","pid=,command="])
        markers=[str(x) for x in roots]+["openclaw-gateway","/openclaw/","openclaw gateway"]
        for line in r.stdout.decode(errors="replace").splitlines():
            check(not any(m in line for m in markers),"Legacy process still running; inspect locally")
    def release(self,app,engine,python):
        check(app.is_absolute() and app.resolve()==app and app.is_dir(),"Canonical app bundle required")
        info=plistlib.loads((app/"Contents/Info.plist").read_bytes())
        desktop=info.get("KelvinDistribution")=="desktop"
        if desktop:
            check(app in (path("/Applications/KelvinMac.app"),self.home/"Applications/KelvinMac.app"),"Install KelvinMac.app in Applications first")
            check(engine==app/"Contents/Resources/KelvinRuntime/bin" and engine.resolve()==engine,"Expected signed embedded runtime")
            check(python==(engine/"python/bin/python3").resolve() and python.is_relative_to(engine),"Expected embedded Python")
        else:
            owned(app,self.home,"dir");owned(engine,self.home,"dir")
            check(engine==self.home/"Library/Application Support/Kelvin/Engine/1.0.0/bin","Unexpected engine version directory")
        check(info.get("CFBundleIdentifier")=="com.kelvin.ac" and info.get("CFBundleExecutable")=="KelvinMac")
        run(["/usr/bin/codesign","--verify","--deep","--strict",app],timeout=120)
        s=run(["/usr/bin/codesign","-dv","--verbose=4",app],allow_failure=True)
        check(re.search(rb"(?m)^TeamIdentifier=[A-Z0-9]{10}$",s.stderr),"A stable signing identity is required for Keychain/TCC")
        if desktop:
            check(re.search(rb"(?m)^TeamIdentifier=HVT4U96286$",s.stderr) and b"Authority=Developer ID Application:" in s.stderr,"Expected Kelvin Developer ID signature")
        arch=os.uname().machine
        for b in (app/"Contents/MacOS/KelvinMac",engine/"kelvin-engine",engine/"kelvin-mac-tools"):
            check(arch in run(["/usr/bin/lipo","-archs",b]).stdout.decode().split(),"Wrong CPU architecture")
        check(python.is_absolute() and python.resolve()==python and python.is_file())
        run([python,"-B","-E","-s","-c","import sys; assert sys.version_info >= (3,10)"])
        return {"app":tree_identity(app),"engine":tree_identity(engine),"python":hash_file(python)}
def sql_count(p,query):
    if not p.exists():return 0
    check(not p.is_symlink(),"Invalid journal path")
    with sqlite3.connect(p.as_uri()+"?mode=ro",uri=True,timeout=3) as db:
        return db.execute(query).fetchone()[0]
def native_idle(home):
    root=home/"Library/Application Support/Kelvin/Engine"
    lockpath=root/"transport-review/executor.lock"
    if lockpath.exists():
        fd=os.open(lockpath,os.O_RDWR|os.O_NOFOLLOW)
        try:fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        finally:os.close(fd)
    for p in (root/"0.3.0/state").glob("*/queue.sqlite"):
        check(sql_count(p,"SELECT count(*) FROM tasks WHERE state IN ('queued','running','uncertain')")==0,"Native tasks require reconciliation")
        check(sql_count(p,"SELECT count(*) FROM receipts WHERE acknowledged_ms IS NULL")==0,"Native receipts remain unconfirmed")
    for p in (root/"0.3.0/state").glob("*/operator/operator.sqlite"):
        check(sql_count(p,"SELECT count(*) FROM jobs WHERE state IN ('pending','approved','running','uncertain')")==0,"Native operator tasks require reconciliation")
def local_idle(root,kind):
    if kind=="gateway":
        check(sql_count(root/"gateway.sqlite","SELECT count(*) FROM attempts WHERE state NOT IN ('confirmed','empty')")==0,"Gateway journal unresolved")
    if kind=="telegram":
        check(sql_count(root/"telegram.sqlite","SELECT count(*) FROM inbox WHERE state NOT IN ('sent','local_only')")==0,"Telegram journal unresolved")
    for p in (root/"engine.sqlite",root/"telegram-engine.sqlite"):
        check(sql_count(p,"SELECT count(*) FROM tasks WHERE state IN ('queued','running','uncertain')")==0,"Engine journal unresolved")
    for p in (root/"operator.sqlite",root/"operator/operator.sqlite"):
        check(sql_count(p,"SELECT count(*) FROM jobs WHERE state IN ('pending','approved','running','uncertain')")==0,"Local operator journal unresolved")
class Migration:
    def __init__(self,root,home,mac,wires=None,image=None):
        self.root=root;self.home=home;self.mac=mac;self.jp=root/"journal.json";self.pp=root/"plan.json"
        self.j=load(self.jp);self.p=load(self.pp)
        check(self.j["digest"]==digest(self.p),"Plan integrity mismatch")
        self.wires=wires or {k:Wire(load(path(v["config"]))) for k,v in self.p["publishers"].items()}
        self.image=image or DiskImage(root)
    def save(self,phase=None):
        if phase:self.j["phase"]=phase
        atomic(self.jp,self.j)
    def phase(self,*states):check(self.j["phase"] in states,"Invalid phase; inspect migration status")
    def verify_release(self):
        check(self.mac.release(path(self.p["app"]),path(self.p["engine"]),path(self.p["python"]))==self.p["release"],"Release files changed")
        for k,v in self.p["publishers"].items():check(hash_file(path(v["config"]))==v["sha256"],"Publisher config changed")
        for v in self.p["bots"].values():check(hash_file(path(v["root"])/"operator-config.json")==v["config_sha256"],"Telegram config changed")
    def statuses(self):return {k:w.owner_tool("claim_drain_status",{}) for k,w in self.wires.items()}
    def require_drained(self):check(all(drained(x) for x in self.statuses().values()),"Both publishers must be paused, stable, empty and fully confirmed")
    def pause(self):
        self.phase("prepared","pausing","paused")
        self.evidence("pre",PRE)
        if "original_pause" not in self.j:
            s=self.statuses()
            check(all(x.get("scope")=="this publisher only" and type(x.get("claims_paused")) is bool and x.get("claim_pause_supported") is True for x in s.values()),"Owner claim-pause authorization unavailable")
            self.j["original_pause"]={k:v["claims_paused"] for k,v in s.items()}
        self.save("pausing")
        for w in self.wires.values():w.owner_tool("set_claim_pause",{"mode":"pause"})
        self.require_drained();self.save("paused")
    def evidence(self,stage,ids):
        values=self.j.get("evidence",{}).get(stage,{})
        check(all(k in values for k in ids),"Missing local acceptance evidence: "+", ".join(k for k in ids if k not in values))
        if stage in ("live","post"):
            check(all(values[k]["at"]>=self.j.get("activated_at",2**63) for k in ids),"Evidence predates activation")
    def record(self,stage,filename):
        if stage=="pre":self.phase("prepared","pausing","paused")
        else:self.phase("active","resuming","live")
        obj=load(filename);exact_keys(obj,("plan_digest","checks"))
        check(obj["plan_digest"]==self.j["digest"] and isinstance(obj["checks"],dict))
        allowed={"pre":PRE,"live":LIVE,"post":CAPS}[stage]
        dest=self.j.setdefault("evidence",{}).setdefault(stage,{})
        for key,v in obj["checks"].items():
            check(key in allowed);exact_keys(v,("result","observed_at","evidence_sha256","note"))
            check(v["result"]=="pass" and type(v["observed_at"]) is int and now()-86400*7<=v["observed_at"]<=now())
            check(re.fullmatch(r"[a-f0-9]{64}",v["evidence_sha256"]) and isinstance(v["note"],str) and 24<=len(v["note"])<=1000)
            if stage!="pre":check(v["observed_at"]>=self.j.get("activated_at",2**63))
            # Only retain local hash and timestamp; no notes, logs or secrets in output.
            dest[key]={"sha256":v["evidence_sha256"],"at":v["observed_at"]}
        self.save()
    def marker(self):
        return self.home/"Library/Application Support/Kelvin/Engine/transport-review/drain"
    def set_marker(self):
        p=self.marker();private_dir(p.parent)
        if not p.exists():
            self.j["marker_owned"]=True;self.save();write_new(p,self.j["digest"].encode())
        else:check(self.j.get("marker_owned") and private_read(p)==self.j["digest"].encode(),"Existing native drain marker; review manually")
    def clear_marker(self):
        p=self.marker()
        if p.exists():
            check(self.j.get("marker_owned") and private_read(p)==self.j["digest"].encode(),"Native drain marker conflict")
            p.unlink();fsync_dir(p.parent)
    def quiesce(self):
        self.phase("paused","quiescing","quiesced");self.require_drained();self.verify_release()
        if self.j["phase"]=="paused":
            check(set(self.mac.discover())==set(self.p["legacy"]),"Legacy service inventory changed")
            for label,v in self.p["legacy"].items():
                check(self.mac.loaded(label)==v["loaded"] and self.mac.disabled(label)==v["disabled"],"Legacy service state changed since preparation")
        self.save("quiescing");self.set_marker();native_idle(self.home)
        for label,v in sorted(self.p["legacy"].items(),key=lambda kv:("watchdog" not in kv[0],kv[0])):
            if v["disposition"]=="keep":continue
            src=path(v["path"]);dst=self.root/"quarantine/plists"/src.name
            if dst.exists():check(not src.exists() and hash_file(dst)==v["sha256"])
            else:
                check(src.exists() and hash_file(src)==v["sha256"],"Legacy service changed")
                self.mac.disable(label);self.mac.stop(label);os.rename(src,dst);fsync_dir(src.parent);fsync_dir(dst.parent)
            check(not self.mac.loaded(label))
        self.mac.no_legacy_processes([path(x) for x in self.p["legacy_roots"].values()])
        self.require_drained();self.save("quiesced")
    def sources(self):
        return {**{k:path(v) for k,v in self.p["legacy_roots"].items()},"legacy-plists":self.root/"quarantine/plists"}
    def backup(self,password):
        self.phase("quiesced","backed_up");self.require_drained();self.mac.no_legacy_processes([path(x) for x in self.p["legacy_roots"].values()])
        receipt=self.image.verify(password) if self.image.path.exists() else self.image.create(self.sources(),password)
        check(receipt["sources"]=={k:tree_identity(v) for k,v in self.sources().items()},"Backup does not match stopped legacy state")
        self.j["backup"]=receipt;self.save("backed_up")
    def check_backup(self,password,compare=True):
        r=self.image.verify(password);old=self.j.get("backup",{})
        check(r["encrypted"] is True and r["readback_verified"] is True and r["sources"]==old.get("sources") and r["manifest_sha256"]==old.get("manifest_sha256"),"Verified encrypted backup required")
        if compare:check(r["sources"]=={k:tree_identity(v) for k,v in self.sources().items()},"Legacy state changed after backup")
    def plist(self,label):
        return self.root/"prepared-plists"/(label+".plist")
    def new_services(self):return self.p["new_services"]
    def activate(self,password):
        self.phase("backed_up","activating");self.require_drained();self.verify_release();self.check_backup(password)
        self.mac.no_legacy_processes([path(x) for x in self.p["legacy_roots"].values()]);native_idle(self.home)
        # Verify exact bot ID and absence of webhook before any poller can be started.
        for alias,v in self.p["bots"].items():
            r=path(v["root"]);Telegram(r,alias,load_config(r)["telegram"][alias]).verify()
        self.save("activating");self.clear_marker()
        for label,v in self.new_services().items():
            if v["kind"] in ("telegram","scheduler"):continue
            self.install(label,v)
        self.j["activated_at"]=now();self.save("active")
    def install(self,label,v):
        src=self.plist(label);dst=self.mac.agents/src.name
        check(hash_file(src)==v["sha256"],"Generated service changed")
        if not dst.exists():
            check(not dst.is_symlink());write_new(dst,src.read_bytes())
        else:check(not dst.is_symlink() and hash_file(dst)==v["sha256"],"Service conflict")
        self.mac.start(label,dst)
    def resume(self):
        self.phase("active","resuming","live");self.evidence("live",LIVE);self.verify_release()
        check(self.j["phase"]!="live","Already live")
        if self.j["phase"]=="active":self.require_drained()
        for label,v in self.new_services().items():
            if v["kind"] in ("gateway","native"):check(self.mac.running(label),"New worker not running")
        self.mac.no_legacy_processes([path(x) for x in self.p["legacy_roots"].values()])
        self.save("resuming")
        try:
            for label,v in self.new_services().items():
                if v["kind"] in ("telegram","scheduler"):self.install(label,v)
            for k,w in self.wires.items():
                if not self.j["original_pause"][k]:
                    w.owner_tool("set_claim_pause",{"mode":"resume"})
                    check(w.owner_tool("claim_drain_status",{}).get("claims_paused") is False,"Resume not confirmed")
            self.save("live")
        except Exception:
            for w in self.wires.values():
                try:w.owner_tool("set_claim_pause",{"mode":"pause"})
                except Exception:pass
            raise
    def new_idle(self):
        native_idle(self.home)
        for v in self.p["publishers"].values():local_idle(path(v["root"]),"gateway")
        for v in self.p["bots"].values():local_idle(path(v["root"]),"telegram")
        local_idle(path(self.p["scheduler"]),"scheduler")
    def rollback(self):
        self.phase("pausing","paused","quiescing","quiesced","backed_up","activating","active","resuming","live","retiring","retired","rolling_back")
        self.save("rolling_back")
        for w in self.wires.values():w.owner_tool("set_claim_pause",{"mode":"pause"})
        self.require_drained()
        # Let current jobs finish normally; never kill an unresolved task to recover.
        if "activated_at" in self.j or any(self.mac.loaded(l) for l in self.new_services()):
            self.set_marker()
            for v in [*self.p["publishers"].values(),*self.p["bots"].values(),{"root":self.p["scheduler"]}]:
                m=path(v["root"])/"drain"
                if not m.exists():write_new(m,self.j["digest"].encode())
                else:check(private_read(m)==self.j["digest"].encode())
            check(not any(self.mac.running(l) for l in self.new_services()),"Wait for new workers to finish; retry rollback")
            self.new_idle()
        for label,v in self.new_services().items():
            dst=self.mac.agents/(label+".plist")
            if dst.exists():
                check(not dst.is_symlink() and hash_file(dst)==v["sha256"],"New service modified; review manually")
                self.mac.stop(label);self.mac.disable(label)
                moved=self.root/"quarantine/new-plists"/dst.name
                check(not moved.exists());os.rename(dst,moved);fsync_dir(dst.parent)
            else:check(not self.mac.loaded(label),"Unexpected new service")
        for k,v in self.p["legacy_roots"].items():
            src=path(v);q=self.root/"quarantine/legacy-state"/k
            if q.exists():
                check(not src.exists() and tree_identity(q)==self.j["backup"]["sources"][k],"Legacy restore conflict")
                os.rename(q,src);fsync_dir(src.parent)
            else:check(src.exists(),"Missing legacy source")
        for label,v in self.p["legacy"].items():
            if v["disposition"]=="keep":continue
            src=path(v["path"]);q=self.root/"quarantine/plists"/src.name
            if q.exists():
                check(not src.exists() and hash_file(q)==v["sha256"],"Legacy plist restore conflict")
                os.rename(q,src);fsync_dir(src.parent)
            else:check(src.exists() and hash_file(src)==v["sha256"])
            if v["loaded"]:self.mac.start(label,src)
            else:self.mac.stop(label)
            (self.mac.disable if v["disabled"] else self.mac.enable)(label)
        if self.j.get("marker_owned"):self.clear_marker()
        for k,w in self.wires.items():
            if not self.j["original_pause"][k]:
                w.owner_tool("set_claim_pause",{"mode":"resume"});check(w.owner_tool("claim_drain_status",{}).get("claims_paused") is False,"Legacy resume not confirmed")
        self.save("rolled_back")
    def retire(self,password):
        self.phase("live","retiring");self.evidence("post",CAPS);self.verify_release()
        check(now()-self.j["activated_at"]>=86400,"At least 24 hours of observation required")
        for k,v in self.p["legacy_roots"].items():
            src=path(v);q=self.root/"quarantine/legacy-state"/k
            check(src.exists()!=q.exists(),"Legacy path conflict")
        self.check_backup(password,False)
        self.mac.no_legacy_processes([path(x) for x in self.p["legacy_roots"].values()])
        check(all(not self.mac.loaded(k) for k,v in self.p["legacy"].items() if v["disposition"]!="keep"))
        self.save("retiring")
        for k,v in self.p["legacy_roots"].items():
            src=path(v);q=self.root/"quarantine/legacy-state"/k
            existing=q if q.exists() else src
            check(tree_identity(existing)==self.j["backup"]["sources"][k],"Legacy tree changed; need reviewed fresh backup")
            if not q.exists():os.rename(src,q);fsync_dir(src.parent);fsync_dir(q.parent)
        self.save("retired")
    def status(self):
        return {"phase":self.j["phase"],"plan_digest":self.j["digest"],"legacy_services":len(self.p["legacy"]),"new_services":len(self.new_services()),"backup_verified":self.j.get("backup",{}).get("readback_verified",False),"evidence":{s:sorted(v) for s,v in self.j.get("evidence",{}).items()},"missing_post":[x for x in CAPS if x not in self.j.get("evidence",{}).get("post",{})],"legacy_purged":False}

def prepare(root,home,mac,manifest):
    check(not (root/"plan.json").exists() and not (root/"journal.json").exists(),"Transaction already exists")
    obj=load(manifest);exact_keys(obj,("app","engine","python","publishers","bots","scheduler","legacy_services","legacy_roots"))
    app,engine,python=map(path,(obj["app"],obj["engine"],obj["python"]))
    release=mac.release(app,engine,python)
    check(not overlap(root,app) and not overlap(root,engine),"Release cannot live inside transaction")
    for p in ("configs","prepared-plists","quarantine","quarantine/plists","quarantine/new-plists","quarantine/legacy-state"):
        private_dir(root/p)
    found=mac.discover();check(set(found)==set(obj["legacy_services"]),"Every discovered legacy service must have a disposition")
    legacy={}
    for label,p in found.items():
        disposition=obj["legacy_services"][label]
        check(disposition in ("retire","keep"))
        if disposition=="keep":
            # Only explicitly independent sales services can remain. Manual acceptance also required.
            check(label.startswith("ai.salesengine."),"Only independently reviewed SalesEngine services can remain")
            d=plistlib.loads(p.read_bytes())
            check(".openclaw" not in str(d) and "openclaw" not in str(d).lower(),"SalesEngine still depends on OpenClaw")
        legacy[label]={"path":str(p),"sha256":hash_file(p),"loaded":mac.loaded(label),"disabled":mac.disabled(label),"disposition":disposition}
    original=obj["legacy_roots"];check(isinstance(original,dict) and "openclaw" in original and path(original["openclaw"])==home/".openclaw")
    roots={}
    for k,v in original.items():
        check(re.fullmatch(r"[a-z0-9-]{1,60}",k) and k!="legacy-plists")
        p=owned(v,home,"dir")
        # Limit rename scope to conventional legacy directories, explicit reviewed adapter paths.
        check(p==home/".openclaw" or p.is_relative_to(home/".local/share") or p.is_relative_to(home/"Library/Application Support"),"Legacy path outside permitted data roots")
        check(p not in [home/".local/share",home/"Library/Application Support"] and not overlap(p,home/"Library/Application Support/Kelvin"),"Never quarantine Kelvin or a shared data parent")
        check(not overlap(p,root) and not overlap(p,app) and not overlap(p,engine) and all(not overlap(p,path(x)) for x in roots.values()))
        roots[k]=str(p)
    for p in (home/".local/share/kelvin-connect",home/".local/share/kelvin-connect-secondary"):
        if p.exists():check(str(p) in roots.values(),"Existing adapter data missing from plan")
    check(set(obj["publishers"])=={"primary","secondary"},"Both independent publishers required")
    new_roots=[root, app,engine,*map(path,roots.values())]
    publishers={};bots={};services={}
    def enrolled_root(v):
        p=private_dir(v,False);owned(p,home,"dir")
        check(all(not overlap(p,x) for x in new_roots),"Worker roots must be independent and outside legacy")
        check(not (p/"drain").exists(),"Worker already drained")
        new_roots.append(p);return p
    def service(alias,kind,args):
        label=PREFIX+alias;p=root/"prepared-plists"/(label+".plist")
        check(not mac.loaded(label) and not (mac.agents/p.name).exists(),"New service already present")
        write_new(p,launch_plist(label,args));services[label]={"kind":kind,"sha256":hash_file(p)}
    service("native","native",[app/"Contents/MacOS/KelvinMac","--kelvin-background-worker"])
    for alias,v in obj["publishers"].items():
        exact_keys(v,("config","publisher","root"))
        check(v["publisher"] in (("kelvin-connect","kelvin-connect-primary") if alias=="primary" else ("kelvin-connect-secondary",)))
        r=enrolled_root(v["root"]);raw=load(path(v["config"]))
        selected={k:raw[k] for k in ("site","origin","site_bearer","site_bearer_file","device_id","device_key") if k in raw}
        selected["publisher"]=v["publisher"];w=Wire(selected)
        check(not any(x["origin"]==w.origin for x in publishers.values()),"Independent publisher origins required")
        if "site_bearer_file" in selected:
            credential=owned(selected["site_bearer_file"],home,"file")
            check(not any(overlap(credential,path(x)) for x in roots.values()))
            private_read(credential)
        dest=root/"configs"/(alias+".json");write_new(dest,canonical(selected).encode())
        publishers[alias]={"root":str(r),"config":str(dest),"sha256":hash_file(dest),"origin":w.origin}
        service("gateway."+alias,"gateway",[python,"-B","-E","-s",engine/"operator/kelvin_gateway.py","--root",r,"--config",dest,"--serve","--admit","--confirm-exclusive"])
    check(set(obj["bots"])=={"primary","secondary"},"Explicit two-bot wiring required")
    ids=set()
    for alias,v in obj["bots"].items():
        exact_keys(v,("root",));r=enrolled_root(v["root"]);cfg=load_config(r)["telegram"][alias]
        check(cfg.get("allow_poll") is True and type(cfg.get("bot_id")) is int and cfg["bot_id"] not in ids)
        ids.add(cfg["bot_id"])
        token=owned(cfg["token_file"],home,"file");private_read(token)
        check(not any(overlap(token,path(x)) for x in roots.values()),"Telegram token file inside legacy storage")
        bots[alias]={"root":str(r),"config_sha256":hash_file(r/"operator-config.json")}
        service("telegram."+alias,"telegram",[python,"-B","-E","-s",engine/"operator/kelvin_telegram.py","--root",r,"--bot",alias,"--confirm-exclusive","--serve"])
    scheduler=enrolled_root(obj["scheduler"]);load_config(scheduler)
    service("scheduler","scheduler",[python,"-B","-E","-s",engine/"operator/kelvin_local.py","--root",scheduler,"schedule-serve"])
    plan={"version":1,"app":str(app),"engine":str(engine),"python":str(python),"release":release,"publishers":publishers,"bots":bots,"scheduler":str(scheduler),"legacy":legacy,"legacy_roots":roots,"new_services":services}
    write_new(root/"plan.json",canonical(plan).encode());write_new(root/"journal.json",canonical({"digest":digest(plan),"phase":"prepared","created_at":now(),"evidence":{}}).encode())
    return {"phase":"prepared","plan_digest":digest(plan),"services":len(services),"required_pre":PRE,"required_live":LIVE,"required_post":CAPS}
def main():
    os.umask(0o077);p=argparse.ArgumentParser(description=__doc__);p.add_argument("--root",required=True);p.add_argument("--confirm");s=p.add_subparsers(dest="cmd",required=True)
    a=s.add_parser("prepare");a.add_argument("manifest")
    a=s.add_parser("record");a.add_argument("stage",choices=("pre","live","post"));a.add_argument("evidence")
    for k in ("status","pause","quiesce","backup","activate","resume","rollback","retire"):s.add_parser(k)
    a=s.add_parser("restore-copy");a.add_argument("name");a.add_argument("destination")
    args=p.parse_args()
    check(sys.platform=="darwin" and os.getuid()!=0,"Run as signed-in macOS owner, never sudo")
    home=pathlib.Path.home().resolve();root=private_dir(args.root);base=home/"Library/Application Support/Kelvin/Migration"
    check(root.is_relative_to(base) and root!=base,"Transaction must be in Kelvin/Migration/<release-id>")
    mac=Mac(home)
    with lock(root):
        if args.cmd=="prepare":r=prepare(root,home,mac,path(args.manifest))
        else:
            m=Migration(root,home,mac)
            if args.cmd!="status":check(args.confirm==m.j["digest"],"Exact plan digest confirmation required")
            if args.cmd=="record":m.record(args.stage,path(args.evidence))
            elif args.cmd=="restore-copy":
                d=path(args.destination)
                check(d.is_absolute() and d.resolve()==d and d.is_relative_to(root/"restores") and d.parent==root/"restores","Restore into a new transaction restores directory")
                private_dir(d.parent);print(canonical(m.image.restore_copy(get_password("Backup passphrase: "),args.name,d)));return
            elif args.cmd in ("backup","activate","retire"):getattr(m,args.cmd)(get_password("Backup passphrase: "))
            elif args.cmd!="status":getattr(m,args.cmd)()
            r=m.status()
        print(canonical(r))
if __name__=="__main__":
    try:main()
    except Exception as e:
        # Never print command lines, paths or upstream bodies containing credentials.
        print("Migration stopped safely. "+(str(e) if isinstance(e,Blocked) else "Review local state and journal before retrying."),file=sys.stderr)
        raise SystemExit(1)
