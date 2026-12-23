#!/usr/bin/env python3
"""Exclusive, owner-only Telegram ingress. Never toggles webhook or copies legacy secrets."""
import argparse, fcntl, json, os, pathlib, re, sqlite3, time, uuid
import sys
sys.dont_write_bytecode=True
from kelvin_operator import Queue,private_root,read_private,write_new,canonical,load_config,require,Denied,AGENTS
from kelvin_adapters import http_json,credential,proc,AdapterError
class Telegram:
    def __init__(self,root,bot,config,post=None,runner=None):
        self.root=private_root(root);self.bot=bot;self.c=config
        require(config.get("allow_poll") is True and config.get("agent") in AGENTS and type(config.get("owner_chat")) is int and config["owner_chat"]>0 and type(config.get("bot_id")) is int)
        self.api=post or self.post;self.runner=runner or self.run_engine
        p=self.root/"telegram.sqlite"
        if not p.exists():
            try:write_new(p,b"")
            except FileExistsError:pass
        read_private(p,64*1024*1024)
        self.db=sqlite3.connect(p,isolation_level=None);self.db.row_factory=sqlite3.Row
        self.db.executescript("""PRAGMA journal_mode=WAL;PRAGMA synchronous=FULL;
        CREATE TABLE IF NOT EXISTS binding(bot TEXT PRIMARY KEY,id INTEGER,owner INTEGER,agent TEXT,offset INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS inbox(bot TEXT,update_id INTEGER,text TEXT,state TEXT,result TEXT,PRIMARY KEY(bot,update_id));""")
        self.db.execute("INSERT OR IGNORE INTO binding VALUES(?,?,?,?,0)",(bot,config["bot_id"],config["owner_chat"],config["agent"]))
        r=self.db.execute("SELECT * FROM binding WHERE bot=?",(bot,)).fetchone()
        require(r["id"]==config["bot_id"] and r["owner"]==config["owner_chat"] and r["agent"]==config["agent"])
    def post(self,method,body):
        token=credential(self.c["token_file"]);require(re.fullmatch(r"\d+:[A-Za-z0-9_-]{20,100}",token))
        r=http_json("https://api.telegram.org/bot"+token+"/"+method,body,timeout=45);require(r.get("ok") is True);return r["result"]
    def verify(self):
        require(self.api("getMe",{}).get("id")==self.c["bot_id"])
        require(not self.api("getWebhookInfo",{}).get("url"),"webhook active; never delete automatically")
    def ingest(self):
        offset=self.db.execute("SELECT offset FROM binding WHERE bot=?",(self.bot,)).fetchone()[0]
        r=self.api("getUpdates",{"offset":offset,"limit":50,"timeout":20,"allowed_updates":["message"]})
        require(isinstance(r,list) and len(r)<=50)
        self.db.execute("BEGIN IMMEDIATE")
        try:
            for u in r:
                i=u.get("update_id");require(type(i) is int and i>=offset)
                m=u.get("message",{});chat=m.get("chat",{});sender=m.get("from",{});text=m.get("text")
                # Ignore non-owner events without storing text, attachments or personal data.
                allowed=chat.get("type")=="private" and chat.get("id")==self.c["owner_chat"] and sender.get("id")==self.c["owner_chat"] and not sender.get("is_bot")
                if allowed and isinstance(text,str) and 0<len(text.encode())<=12000:
                    require(self.db.execute("SELECT count(*) FROM inbox").fetchone()[0]<5000,"inbox limit")
                    self.db.execute("INSERT OR IGNORE INTO inbox VALUES(?,?,?,'queued',NULL)",(self.bot,i,text))
                self.db.execute("UPDATE binding SET offset=MAX(offset,?) WHERE bot=?",(i+1,self.bot))
            self.db.execute("COMMIT")
        except BaseException:self.db.execute("ROLLBACK");raise
    def run_engine(self,i,text):
        identifier=str(uuid.uuid5(uuid.NAMESPACE_URL,f"kelvin-telegram:{self.c['bot_id']}:{i}"))
        if text.startswith("operator:"):
            return Queue(self.root/"operator").request(identifier,self.c["agent"],json.loads(text[len("operator:"):]))
        if text.startswith("operator-status:"):return Queue(self.root/"operator").public(text.split(":",1)[1])
        b={"id":identifier,"mode":"answer","text":text,"mayExecute":True,"protocolVersion":2,"agent":self.c["agent"],"providerPreference":"auto"}
        binary=pathlib.Path(__file__).resolve().parent.parent/"kelvin-engine"
        return json.loads(proc([str(binary),"--db",str(self.root/"telegram-engine.sqlite"),"remote-task"],self.root,300,canonical(b)))
    def process(self):
        # A previous started inference or send is never repeated by automatic recovery.
        self.db.execute("UPDATE inbox SET state='uncertain' WHERE bot=? AND state IN ('running','sending')",(self.bot,))
        row=self.db.execute("SELECT * FROM inbox WHERE bot=? AND state IN ('queued','ready') ORDER BY update_id LIMIT 1",(self.bot,)).fetchone()
        if not row:return
        key=(self.bot,row["update_id"])
        if row["state"]=="queued":
            self.db.execute("UPDATE inbox SET state='running' WHERE bot=? AND update_id=?",key)
            try:r=self.runner(row["update_id"],row["text"]);result=r.get("text") if isinstance(r.get("text"),str) else canonical(r)
            except Exception:result="Kelvin execution unavailable or uncertain. Check local status."
            self.db.execute("UPDATE inbox SET state='ready',result=? WHERE bot=? AND update_id=?",(result[:3800],*key))
        else:result=row["result"]
        if not self.c.get("allow_owner_reply"):
            self.db.execute("UPDATE inbox SET state='local_only' WHERE bot=? AND update_id=?",key);return
        self.db.execute("UPDATE inbox SET state='sending' WHERE bot=? AND update_id=?",key)
        self.api("sendMessage",{"chat_id":self.c["owner_chat"],"text":result[:3800]})
        self.db.execute("UPDATE inbox SET state='sent' WHERE bot=? AND update_id=?",key)
    def tick(self):self.ingest();self.process()
def main():
    os.umask(0o077);p=argparse.ArgumentParser();p.add_argument("--root",required=True);p.add_argument("--bot",required=True);p.add_argument("--confirm-exclusive",action="store_true",required=True);p.add_argument("--serve",action="store_true");a=p.parse_args()
    root=private_root(a.root);c=load_config(root)["telegram"][a.bot];fd=os.open(root/"telegram.lock",os.O_WRONLY|os.O_CREAT|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"wb") as f:
        fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB);t=Telegram(root,a.bot,c);t.verify()
        while True:
            if (root/"drain").exists():break
            t.tick()
            if not a.serve or (root/"drain").exists():break
if __name__=="__main__":
    try:main()
    except (Denied,AdapterError,ValueError,OSError,KeyError,sqlite3.Error):
        print("Telegram ingress stopped; check exclusive ownership and local state.",file=__import__("sys").stderr);raise SystemExit(1)
