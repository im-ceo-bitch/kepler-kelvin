"""Local UI bridge. All sensitive input comes from stdin; no generic command dispatch."""
import os, pathlib, sys, json, re, uuid, tempfile, stat
sys.dont_write_bytecode=True
BIN=pathlib.Path(__file__).resolve().parents[1]
sys.path[:0]=[str(BIN/"migration"),str(BIN/"operator")]
from release_common import *
from kelvin_cutover import Mac, Migration, prepare, PRE, LIVE, CAPS, KNOWN, relevant
from kelvin_gateway import Wire
from kelvin_operator import AGENTS
from kelvin_import import inspect as inspect_import, apply as apply_import
from kelvin_local import Schedules, next_due

def read_input():
    data=sys.stdin.buffer.read(512*1024+1)
    check(len(data)<=512*1024,"Setup request too large")
    obj=json.loads(data);check(isinstance(obj,dict));return obj
def exact(o,keys):check(set(o)==set(keys),"Unexpected setup request fields")
def paths(home):
    zero=private_dir(home/"Library/Application Support/Kelvin/ZeroSetup")
    return zero,home/"Library/Application Support/Kelvin/Migration"
def app_path():
    app=BIN.parents[3]
    check(BIN==app/"Contents/Resources/KelvinRuntime/bin" and app.name=="KelvinMac.app","Installed Desktop app required")
    return app
def ptr(zero,base):
    p=zero/"active.json"
    if not p.exists():
        check(not p.is_symlink(),"Invalid migration pointer");return None
    obj=load(p);exact(obj,("transaction",));r=pathlib.Path(obj["transaction"])
    check(r.parent==base and re.fullmatch(r"zero-setup-[a-f0-9-]{36}",r.name),"Wrong migration pointer")
    return private_dir(r,False)
def current(zero,base,home):
    r=ptr(zero,base);check(r is not None,"Prepare an actual migration first")
    return r,Migration(r,home,Mac(home))
def folder_roots(home):
    result={}
    for k,p in (("openclaw",home/".openclaw"),("connect-primary",home/".local/share/kelvin-connect"),("connect-secondary",home/".local/share/kelvin-connect-secondary")):
        if p.exists() or p.is_symlink():result[k]=str(owned(p,home,"dir"))
    return result
def inventory(home):
    mac=Mac(home);found=mac.discover();roots=folder_roots(home)
    candidates={}
    for alias,folder in (("primary",home/".local/share/kelvin-connect"),("secondary",home/".local/share/kelvin-connect-secondary")):
        candidate=folder/"device.json"
        if candidate.is_file() and not candidate.is_symlink():candidates[alias]=str(candidate)
    return {"services":[{"label":k,"known":k in KNOWN,"loaded":mac.loaded(k),"proposed":"keep" if k.startswith("ai.salesengine.") else "retire"} for k in sorted(found)],
            "legacy_roots":roots,"publisher_candidates":candidates,"required_pre":PRE,"required_live":LIVE,"required_post":CAPS}
def validate_password(value):
    check(isinstance(value,str) and 12<=len(value)<=256 and "\0" not in value and "\n" not in value,"Backup password: at least 12 characters")
    return value.encode()+b"\0"
def clean_config():
    obj=json.loads((BIN/"operator/operator-config.example.json").read_text());check(obj["version"]==1)
    return obj
def private_source(p,home,allow_public=False):
    path=owned(p,home,"file")
    if not allow_public: return private_read(path,256*1024)
    # Only explicitly selected, owned, non-writable-by-others config file.
    # Do not read arbitrary selected files into diagnostics.
    check(path.stat().st_size<=256*1024,"Config exceeds limit")
    return path.read_bytes()
def reviewed_config(filename,home):
    if not filename:return clean_config()
    obj=json.loads(private_source(filename,home))
    check(isinstance(obj,dict) and obj.get("version")==1,"Expected reviewed Kelvin config v1")
    return obj
def copy_publisher(source,destination,publisher,home):
    raw=json.loads(private_source(source,home))
    selected={k:raw[k] for k in ("site","origin","site_bearer","site_bearer_file","device_id","device_key") if k in raw}
    selected["publisher"]=publisher
    # A local file credential may be moved out of legacy storage only with the owner's
    # explicit selection of this device config. Never transfer unknown config keys.
    if "site_bearer_file" in selected:
        check("site_bearer" not in selected,"Ambiguous publisher credential")
        selected["site_bearer"]=private_source(selected.pop("site_bearer_file"),home).decode().strip()
    wire=Wire(selected)
    dest=destination/"device.json";write_new(dest,canonical(selected).encode())
    return str(dest),wire.origin
def bot_config(record,alias,root):
    exact(record,("token","owner","agent"))
    m=re.fullmatch(r"([1-9][0-9]{4,15}):[A-Za-z0-9_-]{20,100}",record["token"])
    check(m is not None,"Enter the existing Telegram bot token locally")
    check(isinstance(record["owner"],str) and re.fullmatch(r"[1-9][0-9]{3,15}",record["owner"]),"Enter the actual numeric owner chat ID")
    check(record["agent"] in AGENTS,"Unknown bot agent")
    p=root/"telegram-token";write_new(p,record["token"].encode())
    return {"token_file":str(p),"bot_id":int(m.group(1)),"owner_chat":int(record["owner"]),"agent":record["agent"],"agents":[record["agent"]],"allow_poll":True,"allow_owner_reply":True}
def make_manifest(request,home,mac,zero,base,trans,work):
    exact(request,("primary_config","secondary_config","primary_publisher","primary_bot","secondary_bot","operator_config","services","extra_roots"))
    check(request["primary_publisher"] in ("kelvin-connect","kelvin-connect-primary"),"Explicit publisher contract required")
    check(set(request["services"])==set(mac.discover()),"Service inventory changed; refresh first")
    check(all(v in ("retire","keep") for v in request["services"].values()))
    roots=folder_roots(home);extra=request["extra_roots"]
    check(isinstance(extra,list) and len(extra)<=8)
    for i,p in enumerate(extra):roots["extra-"+str(i)]=str(owned(p,home,"dir"))
    check("openclaw" in roots,"No conventional legacy installation; use fresh setup")
    config=reviewed_config(request["operator_config"],home)
    # Only explicit bot settings will be enabled in these new isolated roots.
    # Keep other imported operator settings for explicit local approvals.
    config=dict(config);config["telegram"]={}
    publishers={};bots={};origins=set();ids=set()
    for alias,kind in (("primary",request["primary_publisher"]),("secondary","kelvin-connect-secondary")):
        pubroot=private_dir(work/("gateway-"+alias))
        source,origin=copy_publisher(request[alias+"_config"],pubroot,kind,home)
        check(origin not in origins,"Both publishers must be distinct");origins.add(origin)
        op=private_dir(pubroot/"operator");write_new(op/"operator-config.json",canonical(config).encode())
        publishers[alias]={"config":source,"publisher":kind,"root":str(pubroot)}
        broot=private_dir(work/("bot-"+alias));b=bot_config(request[alias+"_bot"],alias,broot)
        check(b["bot_id"] not in ids,"Both Telegram bot identities must be distinct");ids.add(b["bot_id"])
        bc={**config,"telegram":{alias:b}}
        write_new(broot/"operator-config.json",canonical(bc).encode())
        bop=private_dir(broot/"operator");write_new(bop/"operator-config.json",canonical(bc).encode())
        bots[alias]={"root":str(broot)}
    sched=private_dir(work/"scheduler");write_new(sched/"operator-config.json",canonical(config).encode())
    manifest={"app":str(app_path()),"engine":str(BIN),"python":str((BIN/"python/bin/python3").resolve()),"publishers":publishers,"bots":bots,"scheduler":str(sched),"legacy_services":request["services"],"legacy_roots":roots}
    dest=trans/"manifest.json";write_new(dest,canonical(manifest).encode());return dest
def create_migration(req,home,zero,base):
    app=app_path();mac=Mac(home)
    # Fail before storing selected credentials if the runtime or signature is invalid.
    mac.release(app,BIN,(BIN/"python/bin/python3").resolve())
    with lock(zero):
        prev=ptr(zero,base)
        if prev is not None:
            check(load(prev/"journal.json")["phase"]=="rolled_back","An existing migration must be resolved first")
        base=private_dir(base);ident="zero-setup-"+str(uuid.uuid4())
        trans=private_dir(base/ident);work=private_dir(zero/ident)
        with lock(trans):
            dest=make_manifest(req,home,mac,zero,base,trans,work)
            result=prepare(trans,home,mac,dest)
        atomic(zero/"active.json",{"transaction":str(trans)})
        return result
def evidence_status(m):
    r=m.status();r["required_pre"]=PRE;r["required_live"]=LIVE;r["required_post"]=CAPS
    return r
def record_evidence(m,req,home):
    exact(req,("stage","check","evidence_file","note","plan_digest"))
    stage=req["stage"];check(stage in ("pre","live","post"))
    check(req["plan_digest"]==m.j["digest"],"Plan changed")
    allowed={"pre":PRE,"live":LIVE,"post":CAPS}[stage];check(req["check"] in allowed)
    evidence=owned(req["evidence_file"],home,"file")
    check(evidence.stat().st_size<=512*1024*1024,"Evidence exceeds limit")
    note=req["note"];check(isinstance(note,str) and 24<=len(note)<=1000,"Describe the actual observed result")
    # Do not collect evidence contents or send anything out of the Mac.
    value={"plan_digest":m.j["digest"],"checks":{req["check"]:{"result":"pass","observed_at":now(),"evidence_sha256":hash_file(evidence),"note":note}}}
    p=m.root/("evidence-"+str(uuid.uuid4())+".json");write_new(p,canonical(value).encode())
    m.record(stage,p);return evidence_status(m)
def action(m,req):
    exact(req,("command","plan_digest","password"))
    check(req["plan_digest"]==m.j["digest"],"Plan changed")
    cmd=req["command"]
    # No command string, extra arguments, shell, user-supplied executable, or remote routing.
    if cmd in ("pause","quiesce","resume","rollback"):getattr(m,cmd)()
    elif cmd in ("backup","activate","retire"):getattr(m,cmd)(validate_password(req["password"]))
    elif cmd=="restore-copy":
        m.phase("backed_up","active","live","retired","rolled_back")
        m.check_backup(validate_password(req["password"]),compare=False)
        dest=private_dir(m.root/"restored-copies")/("openclaw-"+str(uuid.uuid4()))
        m.image.restore_copy(validate_password(req["password"]),"openclaw",dest)
        return {**evidence_status(m),"restored_path":str(dest)}
    else:raise Blocked("Unsupported migration operation")
    return evidence_status(m)
def native_root(home,device):
    check(str(uuid.UUID(device)).lower()==device.lower(),"Expected paired device UUID")
    return private_dir(home/"Library/Application Support/Kelvin/Engine/0.3.0/state"/device/"operator")
def setup_operator(req,home):
    exact(req,("device","config"))
    root=native_root(home,req["device"]);data=reviewed_config(req["config"],home)
    dest=root/"operator-config.json"
    # Any configuration change invalidates previous approvals. Never overwrite.
    if dest.exists():check(load(dest)==data,"Operator config exists; review it locally before replacing")
    else:write_new(dest,canonical(data).encode())
    return {"configured":True,"approval_required":True}
def import_reviewed(req,home,apply=False):
    exact(req,("device","manifest","digest"))
    root=native_root(home,req["device"]);manifest=pathlib.Path(req["manifest"])
    h,mem,sched=inspect_import(manifest)
    if not apply:return {"digest":h,"memory_count":len(mem),"schedule_count":len(sched),"no_changes":True}
    check(h==req["digest"],"Review the exact import digest");return apply_import(root,manifest,h)
def schedules(req,home,op):
    fields={"schedule-list":("device",),"schedule-review":("device","id"),"schedule-enable":("device","id","digest"),"schedule-disable":("device","id"),"schedule-tick":("device",)}
    exact(req,fields[op])
    q=Schedules(native_root(home,req["device"]))
    if op=="schedule-tick":return {"created":q.tick(now())}
    if op=="schedule-list":return {"schedules":[dict(r) for r in q.db.execute("SELECT id,agent,rule,next_due,enabled FROM operator_schedules ORDER BY id")]}
    with q.q.tx():
        r=q.db.execute("SELECT * FROM operator_schedules WHERE id=?",(req["id"],)).fetchone()
        check(r is not None,"Schedule not found")
        review={"agent":r["agent"],"plan":json.loads(r["plan"]),"rule":json.loads(r["rule"])}
        d=digest(review)
        if op=="schedule-review":return {"review":review,"digest":d,"enabled":bool(r["enabled"])}
        if op=="schedule-enable":
            check(d==req["digest"],"Review the exact schedule")
            q.db.execute("UPDATE operator_schedules SET enabled=1,next_due=? WHERE id=?",(next_due(review["rule"],now()),req["id"]))
        else:q.db.execute("UPDATE operator_schedules SET enabled=0 WHERE id=?",(req["id"],))
    return {"enabled":op=="schedule-enable","requires_local_job_approval":True}
def remote_fixture(binary,db,tool):
    rid=str(uuid.uuid4());body={"id":rid,"mode":"tool","text":tool,"mayExecute":True}
    r=run([binary,"--db",db,"remote-task"],timeout=45,input_bytes=canonical(body).encode())
    data=json.loads(r.stdout);check(data["id"]==rid and data["outcome"]=="completed","Embedded engine self-check failed")
    return json.loads(data["text"])
def probe():
    app=app_path()
    run(["/usr/bin/codesign","--verify","--deep","--strict",app],timeout=120)
    sig=run(["/usr/bin/codesign","-dv","--verbose=4",app],allow_failure=True)
    check(re.search(rb"(?m)^TeamIdentifier=HVT4U96286$",sig.stderr) and b"Authority=Developer ID Application:" in sig.stderr,"Expected signed Kelvin Desktop build")
    with tempfile.TemporaryDirectory(prefix="kelvin-setup-check-") as td:
        d=pathlib.Path(td)
        actual=remote_fixture(BIN/"kelvin-engine",d/"queue.sqlite","system.health")
        perms=remote_fixture(BIN/"kelvin-engine",d/"queue.sqlite","mac.permissions")
        providers=remote_fixture(BIN/"kelvin-engine",d/"queue.sqlite","provider.status")
        browser=remote_fixture(BIN/"kelvin-engine",d/"queue.sqlite","browser.apps")
        return {"engine":actual,"permissions":perms,"providers":providers,"browser":browser,"signature_verified":True,"remote_actions_verified":False}
def self_test():
    import ssl,sqlite3,certifi,jsonschema,playwright
    ssl.create_default_context(cafile=certifi.where())
    with tempfile.TemporaryDirectory(prefix="kelvin-build-test-") as td:
        d=pathlib.Path(td)
        r=remote_fixture(BIN/"kelvin-engine",d/"queue.sqlite","system.health")
        check(r["engine"]=="1.0.0","Unexpected embedded engine version")
        # Validate the actual packaged Python operator and schema without network actions.
        q=run([sys.executable,"-B","-E","-s",BIN/"operator/kelvin_operator.py","--root",d/"operator","catalog"],timeout=30)
        check(json.loads(q.stdout)["remote_execution"] is False,"Operator must require local review")
    return {"embedded_runtime":True}
def main():
    os.umask(0o077)
    if sys.argv[1:]==["--self-test"]:print(canonical(self_test()));return
    check(sys.platform=="darwin" and os.getuid()!=0,"Use the installed Mac application")
    check(len(sys.argv)==1,"Setup accepts typed requests only on stdin")
    req=read_input();exact(req,("operation","payload"));operation=req["operation"];v=req["payload"];check(isinstance(v,dict))
    home=pathlib.Path.home().resolve();zero,base=paths(home)
    if operation=="probe":exact(v,());result=probe()
    elif operation=="inventory":exact(v,());result=inventory(home)
    elif operation=="prepare":result=create_migration(v,home,zero,base)
    elif operation=="operator-config":result=setup_operator(v,home)
    elif operation=="import-preview":result=import_reviewed(v,home)
    elif operation=="import-apply":result=import_reviewed(v,home,True)
    elif operation in ("schedule-list","schedule-review","schedule-enable","schedule-disable","schedule-tick"):result=schedules(v,home,operation)
    elif operation in ("status","attest","action"):
        r=ptr(zero,base)
        if operation=="status" and r is None:result={"phase":"not_started","required_pre":PRE,"required_live":LIVE,"required_post":CAPS}
        else:
            check(r is not None,"No active migration")
            with lock(r):
                m=Migration(r,home,Mac(home))
                if operation=="status":exact(v,());result=evidence_status(m)
                elif operation=="attest":result=record_evidence(m,v,home)
                else:result=action(m,v)
    else:raise Blocked("Unsupported local setup operation")
    print(canonical(result))
if __name__=="__main__":
    try:main()
    except Exception as e:
        # User sees a fixed safe category, never an exception containing a token or command.
        print(canonical({"error":str(e) if isinstance(e,Blocked) else "Setup blocked. Check local configuration, credentials and journal."}))
        raise SystemExit(1)
