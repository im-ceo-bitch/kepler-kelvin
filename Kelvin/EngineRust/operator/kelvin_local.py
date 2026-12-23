#!/usr/bin/env python3
"""Local-only durable schedule and explicitly selected per-agent memory import."""
import argparse, json, time, uuid, os, pathlib, sqlite3, datetime, stat
import sys
sys.dont_write_bytecode=True
from zoneinfo import ZoneInfo
from kelvin_operator import Queue,private_root,write_new,canonical,validate_plan,AGENTS,valid_id,require,Denied,read_private,digest
def next_due(rule,at):
    if rule["kind"]=="every":
        n=rule["seconds"];require(type(n) is int and 60<=n<=86400*30);return at+n
    require(rule["kind"]=="daily");z=ZoneInfo(rule["timezone"])
    local=datetime.datetime.fromtimestamp(at,z);h,m=rule["hour"],rule["minute"]
    require(type(h) is int and 0<=h<=23 and type(m) is int and 0<=m<=59)
    target=local.replace(hour=h,minute=m,second=0,microsecond=0)
    if target.timestamp()<=at:target+=datetime.timedelta(days=1)
    return int(target.timestamp())
class Schedules:
    def __init__(self,root):
        self.q=Queue(root);self.db=self.q.db
        self.db.executescript("""CREATE TABLE IF NOT EXISTS operator_schedules(id TEXT PRIMARY KEY,agent TEXT,plan TEXT,rule TEXT,next_due INTEGER,enabled INTEGER);
          CREATE TABLE IF NOT EXISTS schedule_occurrences(id TEXT PRIMARY KEY,schedule TEXT,due INTEGER);""")
    def add(self,i,agent,plan,rule,at):
        require(valid_id(i));validate_plan(plan,agent);due=next_due(rule,at)
        with self.q.tx():
            self.db.execute("INSERT INTO operator_schedules VALUES(?,?,?,?,?,1)",(i,agent,canonical(plan),canonical(rule),due))
    def tick(self,at):
        # Coalesce missed occurrences. Scheduled plan stays pending until a human approves.
        with self.q.tx():
            rows=self.db.execute("SELECT * FROM operator_schedules WHERE enabled=1 AND next_due<=? ORDER BY next_due LIMIT 20",(at,)).fetchall()
            for r in rows:
                i=str(uuid.uuid5(uuid.NAMESPACE_URL,f"kelvin-schedule:{r['id']}:{r['next_due']}"))
                plan=json.loads(r["plan"]);d=digest({"agent":r["agent"],"plan":plan})
                require(self.db.execute("SELECT count(*) FROM jobs").fetchone()[0]<1000)
                self.db.execute("INSERT INTO jobs VALUES(?,?,?,?,?,?,?, ?,0)",(i,r["agent"],r["plan"],d,"pending",None,at,at))
                self.db.execute("INSERT INTO schedule_occurrences VALUES(?,?,?)",(i,r["id"],r["next_due"]))
                self.db.execute("UPDATE operator_schedules SET next_due=? WHERE id=?",(next_due(json.loads(r["rule"]),at),r["id"]))
        return len(rows)
def memory_import(root,agent,source):
    require(agent in AGENTS);p=pathlib.Path(source).expanduser()
    require(p.is_absolute() and p.resolve()==p and p.suffix.lower()==".md" and p.name not in ("AGENTS.md","USER.md"),"select reviewed nonsecret memory markdown, not instructions")
    source_data=read_private(p,64*1024);source_data.decode("utf-8")
    dest=private_root(root/"memory"/agent);i=str(uuid.uuid4())
    write_new(dest/(i+".md"),source_data)
    return {"agent":agent,"id":i,"size":len(source_data),"not_injected_into_prompts":True}
def main():
    os.umask(0o077);p=argparse.ArgumentParser();p.add_argument("--root",required=True);s=p.add_subparsers(dest="cmd",required=True)
    a=s.add_parser("schedule-add");a.add_argument("id");a.add_argument("agent");a.add_argument("plan");a.add_argument("rule")
    s.add_parser("schedule-list");a=s.add_parser("schedule-review");a.add_argument("id");s.add_parser("schedule-tick");s.add_parser("schedule-serve")
    a=s.add_parser("schedule-disable");a.add_argument("id")
    a=s.add_parser("schedule-enable-reviewed");a.add_argument("id");a.add_argument("plan_digest")
    a=s.add_parser("memory-import");a.add_argument("agent");a.add_argument("file")
    a=p.parse_args();root=private_root(a.root);q=Schedules(root)
    if a.cmd=="schedule-add":
        q.add(a.id,a.agent,json.loads(read_private(a.plan)),json.loads(read_private(a.rule)),int(time.time()));r={"created":True}
    elif a.cmd=="schedule-disable":
        q.db.execute("UPDATE operator_schedules SET enabled=0 WHERE id=?",(a.id,));r={"disabled":True}
    elif a.cmd=="schedule-review":
        row=q.db.execute("SELECT * FROM operator_schedules WHERE id=?",(a.id,)).fetchone();require(row is not None)
        value={"agent":row["agent"],"plan":json.loads(row["plan"]),"rule":json.loads(row["rule"])}
        r={"review":value,"digest":digest(value),"enabled":bool(row["enabled"])}
    elif a.cmd=="schedule-enable-reviewed":
        with q.q.tx():
            row=q.db.execute("SELECT * FROM operator_schedules WHERE id=?",(a.id,)).fetchone();require(row is not None)
            value={"agent":row["agent"],"plan":json.loads(row["plan"]),"rule":json.loads(row["rule"])}
            require(digest(value)==a.plan_digest,"Review exact imported schedule")
            q.db.execute("UPDATE operator_schedules SET enabled=1,next_due=? WHERE id=?",(next_due(value["rule"],int(time.time())),a.id))
        r={"enabled":True,"requires_local_job_approval":True}
    elif a.cmd=="schedule-list":r=[dict(x) for x in q.db.execute("SELECT id,agent,rule,next_due,enabled FROM operator_schedules")]
    elif a.cmd=="schedule-tick":r={"created":q.tick(int(time.time()))}
    elif a.cmd=="schedule-serve":
        while not (root/"drain").exists():q.tick(int(time.time()));time.sleep(15)
        r={"drained":True}
    else:r=memory_import(root,a.agent,a.file)
    print(canonical(r))
if __name__=="__main__":
    try:main()
    except (Denied,ValueError,KeyError,OSError,sqlite3.Error):
        print("Local schedule or import denied.",file=__import__("sys").stderr);raise SystemExit(1)
