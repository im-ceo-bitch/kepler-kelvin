import json,os,pathlib,sys,tempfile,unittest,uuid
from unittest.mock import patch
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
from kelvin_operator import Queue,Denied,validate_plan,canonical,digest,write_new,strict_json
from kelvin_adapters import AdapterError,MCP,sha
from kelvin_gateway import Gateway,digest_result
from kelvin_telegram import Telegram
from kelvin_local import Schedules,next_due,memory_import

def id():return str(uuid.uuid4())
PLAN={"steps":[{"operation":"mac.activate","bundle":"com.apple.TextEdit"}]}
class Fake:
    calls=[]
    def __init__(self,r,c):pass
    def preflight(self,s,a):pass
    def execute(self,s,d,n,a):self.calls.append(s);return {"requested":True}
class TestOperator(unittest.TestCase):
    def setUp(self):
        self.t=tempfile.TemporaryDirectory();self.root=pathlib.Path(self.t.name).resolve();self.home=patch("pathlib.Path.home",return_value=self.root);self.home.start()
        self.q=Queue(self.root/"q");Fake.calls=[]
    def tearDown(self):self.q.db.close();self.home.stop();self.t.cleanup()
    def approve(self,i):
        r=self.q.review(i);return self.q.approve(i,r["digest"],r["current_config_digest"])
    def test_remote_never_executes_and_local_approval(self):
        i=id();r=self.q.remote({"operation":"operator.request","id":i,"agent":"kelvin","plan":PLAN});self.assertEqual(r["state"],"pending")
        with self.assertRaises(Denied):self.q.execute(i,Fake)
        self.assertEqual(Fake.calls,[])
        self.assertEqual(self.approve(i)["state"],"approved")
        self.assertEqual(self.q.execute(i,Fake)["state"],"completed");self.assertEqual(len(Fake.calls),1)
        self.assertEqual(self.q.remote({"operation":"operator.status","id":i})["state"],"completed")
        with self.assertRaises(Denied):self.q.execute(i,Fake)
        self.assertEqual(len(Fake.calls),1)
    def test_request_identity_conflict(self):
        i=id();self.q.request(i,"kelvin",PLAN);self.q.request(i,"kelvin",PLAN)
        with self.assertRaises(Denied):self.q.request(i,"kelvin-engineer",PLAN)
    def test_remote_cannot_approve(self):
        with self.assertRaises(Denied):self.q.remote({"operation":"operator.approve","id":id()})
    def test_denied_roles_paths_args(self):
        with self.assertRaises(Denied):validate_plan(PLAN,"sales-agency")
        for v in [{"steps":[{"operation":"shell","cmd":"ls"}]},{"steps":[{"operation":"git.status","project":"../secret"}]},{"steps":[{"operation":"script.run","script":"safe","args":["extra"]}]},{"steps":[{"operation":"browser.run","profile":"imported","url":"file:///tmp/secret","steps":[{"action":"snapshot"}]}]},{"steps":[{"operation":"git.push","project":"p","branch":"main"}]}]:
            with self.assertRaises(Denied):validate_plan(v,"kelvin")
    def test_digest_and_config_change(self):
        i=id();self.q.request(i,"kelvin",PLAN);self.approve(i)
        write_new(self.q.root/"operator-config.json",b'{"version":1,"changed":true}')
        with self.assertRaises(Denied):self.q.execute(i,Fake)
        self.assertEqual(Fake.calls,[])
    def test_ambiguous_side_effect_never_repeated(self):
        class Bad(Fake):
            def execute(self,s,d,n,a):self.calls.append(s);raise RuntimeError("lost ACK")
        i=id();self.q.request(i,"kelvin",PLAN);self.approve(i)
        with self.assertRaises(Denied):self.q.execute(i,Bad)
        self.assertEqual(self.q.public(i)["state"],"uncertain")
        with self.assertRaises(Denied):self.q.execute(i,Bad)
        self.assertEqual(len(Fake.calls),1)
    def test_recovery_and_deny(self):
        i=id();self.q.request(i,"kelvin",PLAN);self.approve(i);self.q.db.execute("UPDATE jobs SET state='running' WHERE id=?",(i,));self.q.recover();self.assertEqual(self.q.public(i)["state"],"uncertain")
        j=id();self.q.request(j,"kelvin",PLAN);self.q.deny(j);self.assertEqual(self.q.public(j)["state"],"denied")
    def test_duplicate_json(self):
        with self.assertRaises(Denied):strict_json('{"operation":"x","operation":"y"}')
    def test_schedule_coalesces(self):
        s=Schedules(self.q.root);s.add("daily","kelvin",PLAN,{"kind":"every","seconds":60},1000)
        self.assertEqual(s.tick(999),0);self.assertEqual(s.tick(1300),1);self.assertEqual(s.tick(1300),0)
        r=s.db.execute("SELECT state FROM jobs").fetchone();self.assertEqual(r[0],"pending")
        self.assertEqual(s.db.execute("SELECT next_due FROM operator_schedules").fetchone()[0],1360)
    def test_memory_import_only_local(self):
        p=self.root/"memory.md";write_new(p,b"reviewed fact")
        r=memory_import(self.q.root,"kelvin",p);self.assertTrue(r["not_injected_into_prompts"]);self.assertEqual((self.q.root/"memory"/"kelvin"/(r["id"]+".md")).read_bytes(),b"reviewed fact")

class MockWire:
    def __init__(self):self.c={"publisher":"kelvin-connect-secondary","origin":"https://example.invalid","device_id":id()};self.jobid=id();self.claim=id();self.i=None;self.calls=[];self.receipt=None;self.fail_ack=False
    def post(self,route,b):
        self.calls.append(route)
        if route=="/device/poll":return {"status":"OK","device_transport_protocol":"kelvin-transport-v2","claim_admission_open":True,"eligible_queued_count":1}
        if route.endswith("/claim") or route.endswith("/lookup"):
            self.i=b["request_id"];return {"status":"CLAIMED","publisher":self.c["publisher"],"request_id":self.i,"job":{"id":self.jobid,"claim":self.claim,"attempt_id":self.i,"agent_id":"kelvin","task":"hello"}}
        if route.endswith("/complete"):
            if not self.receipt:self.receipt={"publisher":self.c["publisher"],"job_id":b["job_id"],"claim_id":b["claim_id"],"attempt_id":b["attempt_id"],"result_sha256":digest_result(b["ok"],b["result"]),"terminal_status":"completed" if b["ok"] else "failed","receipt_id":id(),"committed_at":1}
            if self.fail_ack:self.fail_ack=False;raise AdapterError("lost ack")
            return {"status":"ACK","receipt":self.receipt}
        if route.endswith("/confirm"):return {"status":"CONFIRMED","receipt_id":b["receipt_id"]}
        raise AssertionError(route)
class TestGateway(unittest.TestCase):
    def test_lost_ack_replays_completion_only(self):
        with tempfile.TemporaryDirectory() as t:
            w=MockWire();calls=[];g=Gateway(pathlib.Path(t).resolve(),w,lambda j:(calls.append(j) or {"outcome":"completed","text":"тест"}));w.fail_ack=True
            with self.assertRaises(AdapterError):g.step(True)
            self.assertEqual(g.pending()["state"],"result")
            g.step(False);self.assertIsNone(g.pending());self.assertEqual(len(calls),1);self.assertEqual(w.calls.count("/device/v2/claim"),1)
    def test_invalid_receipt_stopped(self):
        with tempfile.TemporaryDirectory() as t:
            w=MockWire();w.receipt={"publisher":"wrong"};g=Gateway(pathlib.Path(t).resolve(),w,lambda j:{"outcome":"completed","text":"x"})
            with self.assertRaises(Denied):g.step(True)
            self.assertEqual(g.pending()["state"],"result")
    def test_drain_never_claims(self):
        with tempfile.TemporaryDirectory() as t:
            w=MockWire();g=Gateway(pathlib.Path(t).resolve(),w);g.step(False);self.assertEqual(w.calls,[])

class TestTelegram(unittest.TestCase):
    def test_owner_filter_durable_offset_and_reply(self):
        with tempfile.TemporaryDirectory() as t:
            calls=[];runs=[]
            def api(m,b):
                calls.append((m,b))
                if m=="getUpdates":
                    return [{"update_id":5,"message":{"chat":{"id":123,"type":"private"},"from":{"id":123},"text":"hello"}},{"update_id":6,"message":{"chat":{"id":456,"type":"private"},"from":{"id":456},"text":"secret"}}] if b["offset"]==0 else []
                if m=="sendMessage":return {"message_id":1}
                raise AssertionError(m)
            a=Telegram(pathlib.Path(t).resolve(),"kelvin",{"allow_poll":True,"agent":"kelvin","owner_chat":123,"bot_id":987,"allow_owner_reply":True},api,lambda i,x:(runs.append(x) or {"text":"answer"}))
            a.tick();a.tick();self.assertEqual(runs,["hello"]);self.assertEqual(a.db.execute("SELECT count(*) FROM inbox").fetchone()[0],1);self.assertEqual([x[1]["offset"] for x in calls if x[0]=="getUpdates"],[0,7])
    def test_lost_send_never_replays(self):
        with tempfile.TemporaryDirectory() as t:
            sends=[]
            def api(m,b):
                if m=="getUpdates":return [{"update_id":1,"message":{"chat":{"id":1,"type":"private"},"from":{"id":1},"text":"x"}}] if b["offset"]==0 else []
                sends.append(b);raise AdapterError("lost")
            a=Telegram(pathlib.Path(t).resolve(),"kelvin",{"allow_poll":True,"agent":"kelvin","owner_chat":1,"bot_id":2,"allow_owner_reply":True},api,lambda i,x:{"text":"reply"})
            with self.assertRaises(AdapterError):a.tick()
            a.tick();self.assertEqual(len(sends),1);self.assertEqual(a.db.execute("SELECT state FROM inbox").fetchone()[0],"uncertain")
class TestMCP(unittest.TestCase):
    def test_real_stdio_list_and_exact_schema_call(self):
        import importlib.util,hashlib
        with tempfile.TemporaryDirectory() as t:
            root=pathlib.Path(t).resolve();server=root/"server.py"
            fixture="""import json,sys
for line in sys.stdin:
 v=json.loads(line);m=v['method'];i=v.get('id')
 if i is None:continue
 if m=='initialize':r={'protocolVersion':'2025-11-25','capabilities':{'tools':{}},'serverInfo':{'name':'fixture','version':'1'}}
 elif m=='tools/list':r={'tools':[{'name':'echo','inputSchema':{'type':'object','properties':{'value':{'type':'string'}},'required':['value'],'additionalProperties':False}}]}
 elif m=='tools/call':r={'content':[{'type':'text','text':v['params']['arguments']['value']}],'isError':False}
 else:r={}
 print(json.dumps({'jsonrpc':'2.0','id':i,'result':r}),flush=True)
"""
            server.write_text("#!"+sys.executable+"\n"+fixture);server.chmod(0o700)
            with patch("kelvin_adapters.HOME",root):
                c={"transport":"stdio","executable":str(server),"sha256":hashlib.sha256(server.read_bytes()).hexdigest(),"allowed_tools":["echo"]}
                with MCP(c,root) as m:
                    tool=m.tools()["echo"]
                    with self.assertRaises(AdapterError):m.call("echo",{"value":"fixture"},"0"*64)
                    if importlib.util.find_spec("jsonschema"):
                        out=m.call("echo",{"value":"fixture"},tool["schema_sha256"]);self.assertEqual(out["content"][0]["text"],"fixture")
if __name__=="__main__":unittest.main()
