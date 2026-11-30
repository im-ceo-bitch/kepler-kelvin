import sys,tempfile,unittest,uuid,json
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import kelvin_runtime as k
import intelligence as i
import telegram_account as t
import bridge as b

class RemainingTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.home=Path(self.tmp.name)/'runtime';self.db=k.connect(self.home)
    def tearDown(self): self.db.close();self.tmp.cleanup()
    def test_known_never_uses_model(self):
        i.configure(self.db,['openai=gpt-test'],'adaptive')
        with patch.object(i,'infer') as m:
            self.assertEqual(i.route(self.db,'проверь macbook',True)['state'],'queued');m.assert_not_called()
    def test_private_no_cloud(self):
        i.configure(self.db,['openai=gpt-test'],'adaptive')
        self.assertEqual(i.infer(self.db,'unknown',request=lambda *x:self.fail())['attempted'],[])
        with self.assertRaises(k.RuntimeErrorSafe): i.configure(self.db,['openai=gpt-test'],'private')
    def test_local_first_and_fallback(self):
        i.configure(self.db,['gemini=gemini-test','local=local-test','openai=gpt-test'],'adaptive'); calls=[]
        def request(p,m,text):
            calls.append(p)
            if p!='openai': raise i.Unavailable('429')
            return '{"steps":[["status",[]]]}'
        result=i.infer(self.db,'unknown',True,request=request);self.assertEqual(calls,['local','gemini','openai']);self.assertEqual(result['route'],'proposed_plan');self.assertEqual(self.db.execute('select count(*) from jobs').fetchone()[0],0)
    def test_no_fallback_after_ambiguous_failure(self):
        i.configure(self.db,['openai=gpt-test','gemini=gemini-test'],'adaptive');calls=[]
        def request(p,*_): calls.append(p);raise k.RuntimeErrorSafe('Timeout')
        with self.assertRaises(k.RuntimeErrorSafe): i.infer(self.db,'unknown',True,request=request)
        self.assertEqual(calls,['openai'])
    def test_invalid_model_plan(self):
        i.configure(self.db,['local=test'],'private');r=i.infer(self.db,'x',request=lambda *_:'{"steps":[["shell",["rm"]]]}');self.assertFalse(r['executed']);self.assertEqual(r['route'],'model')
    def test_pause_blocks_models(self):
        k.set_setting(self.db,'paused',True)
        with self.assertRaises(k.RuntimeErrorSafe): i.infer(self.db,'x')
    def test_provider_payload(self):
        with patch.object(k,'secret',return_value='secret-key'),patch.object(k,'http_json',return_value={'choices':[{'finish_reason':'stop','message':{'content':'answer'}}]}) as http:
            self.assertEqual(i.call('openai','gpt-test','hello'),'answer');args=http.call_args.args;self.assertEqual(args[0],'https://api.openai.com/v1/chat/completions');self.assertFalse(json.loads(args[2])['store'])
    def test_telegram_scope_and_dedupe(self):
        k.set_setting(self.db,'telegram_account_uid',1);t.configure(self.db,[12],False,False);cfg=k.setting(self.db,'telegram_account_config')
        t.ingest(self.db,cfg,12,[{'id':1,'out':False,'text':'umrah'}],True)
        rows=[{'id':2,'out':False,'text':'umrah'},{'id':3,'out':True,'text':'sent'},{'id':4,'out':False,'text':'hello'}]
        t.ingest(self.db,cfg,99,rows);t.ingest(self.db,cfg,12,rows);t.ingest(self.db,cfg,12,rows)
        self.assertEqual({r['message'] for r in t.events(self.db)},{2,4});self.assertNotIn('text',t.events(self.db)[0])
        k.set_setting(self.db,'telegram_account_enabled',False);t.ingest(self.db,cfg,12,[{'id':5,'out':False}]);self.assertEqual(len(t.events(self.db)),2)
    def test_telegram_explicit_login_scope(self):
        with self.assertRaises(k.RuntimeErrorSafe):t.configure(self.db,[],True,False)
        k.set_setting(self.db,'telegram_account_uid',1)
        with self.assertRaises(k.RuntimeErrorSafe):t.configure(self.db,[12],True,False)
        t.configure(self.db,[],True,True);self.assertTrue(t.allowed(k.setting(self.db,'telegram_account_config'),123))
    def test_companion_idempotence(self):
        w=str(uuid.uuid4());token=b.pair(self.db,w);conf=b.auth(self.db,token,w);rid=str(uuid.uuid4())
        self.assertIsNone(b.auth(self.db,token,str(uuid.uuid4())))
        self.assertIsNone(b.auth(self.db,'a'*64,w))
        first=b.dispatch(self.db,conf,rid,'/status');self.assertEqual(first,b.dispatch(self.db,conf,rid,'/status'));self.assertEqual(self.db.execute('select count(*) from jobs').fetchone()[0],1)
        with self.assertRaises(k.RuntimeErrorSafe):b.dispatch(self.db,conf,rid,'/open safari')
        self.assertEqual(b.dispatch(self.db,conf,str(uuid.uuid4()),'/job '+str(first['job_id']))['route'],'local')
        with self.assertRaises(k.RuntimeErrorSafe):b.dispatch(self.db,conf,str(uuid.uuid4()),'/job 999')
    def test_companion_no_model_or_native(self):
        w=str(uuid.uuid4());conf=b.auth(self.db,b.pair(self.db,w),w)
        for text in ('unknown','/click safari 0 0','/open safari','/events','/pause','/monitor','/every 60 /status'):
            with self.assertRaises(k.RuntimeErrorSafe):b.dispatch(self.db,conf,str(uuid.uuid4()),text)
        b.pair(self.db,w,True)
        with self.assertRaises(k.RuntimeErrorSafe):b.dispatch(self.db,conf,str(uuid.uuid4()),'/status')
    def test_companion_rowid_reuse(self):
        w=str(uuid.uuid4());conf=b.auth(self.db,b.pair(self.db,w),w);r=b.dispatch(self.db,conf,str(uuid.uuid4()),'/status');jid=r['job_id'];self.db.execute('delete from jobs');k.enqueue(self.db,'status',[])
        with self.assertRaises(k.RuntimeErrorSafe):b.dispatch(self.db,conf,str(uuid.uuid4()),f'/job {jid}')
    def test_companion_http_loopback(self):
        import subprocess,socket,time,urllib.request,urllib.error
        w=str(uuid.uuid4());token=b.pair(self.db,w)
        with socket.socket() as sock: sock.bind(('127.0.0.1',0));port=sock.getsockname()[1]
        p=subprocess.Popen([sys.executable,'-c','import bridge;from pathlib import Path;bridge.serve(Path(__import__("sys").argv[1]),int(__import__("sys").argv[2]))',str(self.home),str(port)],cwd=str(Path(b.__file__).parent),stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        try:
            for _ in range(50):
                try:
                    with socket.create_connection(('127.0.0.1',port),timeout=.1): break
                except OSError: time.sleep(.02)
            else: self.fail('Companion did not start')
            payload=json.dumps({'workspace':w,'id':str(uuid.uuid4()),'text':'/status'}).encode()
            url=f'http://127.0.0.1:{port}/v1/kelvin/command'
            def req(key): return urllib.request.urlopen(urllib.request.Request(url,data=payload,headers={'Content-Type':'application/json','Authorization':'Bearer '+key}),timeout=3)
            with self.assertRaises(urllib.error.HTTPError) as e: req('a'*64)
            self.assertEqual(e.exception.code,403)
            with req(token) as r: first=json.load(r)
            with req(token) as r: self.assertEqual(first,json.load(r))
            self.assertEqual(self.db.execute('select count(*) from jobs').fetchone()[0],1)
        finally: p.terminate();p.wait(timeout=5)
if __name__=='__main__':unittest.main()
