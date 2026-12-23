#!/usr/bin/env python3
"""Import only explicitly reviewed memory and schedule exports, not OpenClaw credentials or history."""
import argparse, os, pathlib, re, sys, hashlib
sys.dont_write_bytecode=True
from release_common import *
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/"operator"))
from kelvin_local import Schedules,next_due
from kelvin_operator import AGENTS,validate_plan,valid_id

def inspect(manifest):
    obj=load(manifest);check(isinstance(obj,dict) and set(obj)=={"memory","schedules"})
    check(isinstance(obj["memory"],list) and isinstance(obj["schedules"],list) and len(obj["memory"])<=200 and len(obj["schedules"])<=100)
    memories=[];schedules=[];ids=set()
    for m in obj["memory"]:
        check(set(m)=={"agent","source","sha256"} and m["agent"] in AGENTS)
        p=pathlib.Path(m["source"]);check(p.suffix.lower()==".md" and p.name not in ("AGENTS.md","USER.md","SOUL.md","TOOLS.md","IDENTITY.md"))
        b=private_read(p,65536);b.decode("utf-8")
        h=hashlib.sha256(b).hexdigest();check(h==m["sha256"],"Reviewed memory SHA changed")
        memories.append((m["agent"],h,b))
    for m in obj["schedules"]:
        check(set(m)=={"id","agent","plan","rule"} and valid_id(m["id"]) and m["id"] not in ids)
        ids.add(m["id"]);validate_plan(m["plan"],m["agent"])
        rule=m["rule"];check(isinstance(rule,dict))
        check(set(rule)==({"kind","seconds"} if rule.get("kind")=="every" else {"kind","timezone","hour","minute"}))
        next_due(rule,now());schedules.append(m)
    return digest(obj),memories,schedules
def apply(root,manifest,confirm):
    h,mem,sched=inspect(manifest);check(h==confirm,"Confirm the exact reviewed import")
    root=private_dir(root,False)
    q=Schedules(root)
    for agent,sha,b in mem:
        d=private_dir(root/"memory"/agent);p=d/(sha+".md")
        if p.exists():check(private_read(p,65536)==b,"Existing imported memory conflict")
        else:write_new(p,b)
    for m in sched:
        with q.q.tx():
            row=q.db.execute("SELECT agent,plan,rule FROM operator_schedules WHERE id=?",(m["id"],)).fetchone()
            values=(m["agent"],canonical(m["plan"]),canonical(m["rule"]))
            if row:check(tuple(row)==values,"Schedule ID conflict; no overwrite")
            else:q.db.execute("INSERT INTO operator_schedules VALUES(?,?,?,?,?,0)",(m["id"],*values,next_due(m["rule"],now())))
    return {"imported_memory":len(mem),"reviewed_schedules":len(sched),"new_schedules_disabled":True,"import_digest":h}
def main():
    os.umask(0o077);p=argparse.ArgumentParser(description=__doc__);p.add_argument("--root",required=True);p.add_argument("--manifest",required=True);p.add_argument("--confirm")
    a=p.parse_args();h,mem,sched=inspect(pathlib.Path(a.manifest))
    if a.confirm:print(canonical(apply(pathlib.Path(a.root),pathlib.Path(a.manifest),a.confirm)))
    else:print(canonical({"import_digest":h,"memory":len(mem),"schedules":len(sched),"no_changes":True}))
if __name__=="__main__":
    try:main()
    except Exception:print("Import blocked; review private manifest and paths.",file=sys.stderr);raise SystemExit(1)
