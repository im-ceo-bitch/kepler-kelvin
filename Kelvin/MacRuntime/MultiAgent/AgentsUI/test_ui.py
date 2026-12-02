import contextlib, hashlib, http.client, json, os, pathlib, sys, tempfile, threading, unittest
from unittest.mock import patch
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parent.parent))
import server as ui
import manage as m
import team as t
from test_manage import API

class Facade(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup); self.home=pathlib.Path(self.tmp.name)
        self.api=API(); t.atomic_json(self.home/'owner-session.json',{'token':self.api.token,'sessionId':'owner'})
        p=patch.object(t,'health',return_value={'port':12345}); p.start(); self.addCleanup(p.stop)
        p=patch.object(t,'call',side_effect=self.api.request); p.start(); self.addCleanup(p.stop)
        self.o=m.Owner(self.home)
    def test_roster_no_secrets(self):
        r=ui.roster(self.o); self.assertEqual(r['bots'][0]['id'],'dev'); self.assertTrue(r['bots'][1]['manager']); self.assertNotIn(self.api.token,json.dumps(r))
    def test_real_model(self):
        self.assertEqual(ui.run(self.o,'models',{})['models'][0]['instanceId'],'claude')
        self.assertEqual(ui.run(self.o,'model',{'id':'dev','instance':'claude','model':'sonnet'})['modelSelection']['model'],'sonnet')
    def test_create_no_fallback(self):
        with self.assertRaises(t.SafeError): ui.run(self.o,'create',dict(name='Agent',title='Role',instance='claude',model='unknown',soul='Work'))
        self.assertFalse(self.api.writes())
    def test_create_ask(self):
        ui.run(self.o,'create',dict(name='Agent',title='Role',instance='claude',model='opus',soul='Work'))
        self.assertEqual(self.api.writes()[0][2]['settings']['approvalMode'],'ask')
    def test_send_owned(self):
        ui.run(self.o,'send',{'id':'dev','thread':'dev-thread','sendId':'a'*32,'text':'hello'})
        self.assertEqual(self.api.writes()[0][2]['text'],'hello')
    def test_manager_send_denied(self):
        with self.assertRaises(t.SafeError): ui.run(self.o,'send',{'id':'manager','thread':'manager-thread','sendId':'a'*32,'text':'hello'})
        self.assertFalse(self.api.writes())
    def test_group_mention(self):
        ui.run(self.o,'send',{'id':'room','thread':'room-thread','group':True,'sendId':'a'*32,'text':'@Developer hi','mentions':['dev']}); self.assertEqual(self.api.writes()[0][2]['mentions'],['dev'])
    def test_no_raw_proxy(self):
        with self.assertRaises(t.SafeError): ui.run(self.o,'/api/auth/session',{})
    def test_history_reduces_sensitive_payload(self):
        with patch.object(self.o,'history',return_value={'messages':[{'id':'m','role':'bot','kind':'text','at':123,'text':'hi','from':{'id':'dev','name':'Developer','token':'secret'},'png':'private','tool':{'output':'secret'}}]}):
            result=ui.history(self.o,{'id':'dev','thread':'dev-thread'}); self.assertEqual(result['messages'][0]['at'],123); self.assertNotIn('secret',json.dumps(result)); self.assertNotIn('png',json.dumps(result))
    def test_appearance(self):
        ui.run(self.o,'appearance',{'id':'dev','shape':'cloud','color':'#123456'}); self.assertEqual(ui.roster(self.o)['bots'][0]['appearance']['shape'],'cloud'); self.assertFalse(self.api.writes())
    def test_appearance_manager_denied(self):
        with self.assertRaises(t.SafeError): ui.run(self.o,'appearance',{'id':'manager','shape':'cloud','color':'#123456'})
    def test_appearance_invalid(self):
        with self.assertRaises(t.SafeError): ui.run(self.o,'appearance',{'id':'dev','shape':'bad','color':'#123456'})
    def test_allow_denied(self):
        with self.assertRaises(t.SafeError): ui.run(self.o,'respond',{'thread':'dev-thread','request':'req1','behavior':'allow'})
    def test_stop(self):
        ui.run(self.o,'stop',{'id':'dev','thread':'dev-thread'}); self.assertEqual(self.api.writes()[0][1],'/api/bots/dev/interrupt')
    def test_pair_origin_and_private_digest(self):
        token=ui.pair(self.home,'https://agents.example.test'); data=t.read_json(self.home/'agents-ui-pair.json'); self.assertEqual(data['digest'],hashlib.sha256(token.encode()).hexdigest()); self.assertNotIn(token,json.dumps(data)); self.assertEqual((self.home/'agents-ui-pair.json').stat().st_mode & 0o777,0o600)
        for invalid in ['http://a.test','https://a.test/x','https://user@a.test','https://a.test?q=1']:
            with self.assertRaises(t.SafeError): ui.origin(invalid)

class HTTPBoundary(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup); self.home=pathlib.Path(self.tmp.name); self.dist=self.home/'dist'; self.dist.mkdir(); (self.dist/'index.html').write_text('<html>Kelvin</html>'); (self.dist/'assets').mkdir(); (self.dist/'assets/main.js').write_text('console.log(1)')
        self.token=ui.pair(self.home,'https://agents.example.test'); self.event=threading.Event(); original=ui.ThreadingHTTPServer
        def factory(addr,handler):
            self.server=original((addr[0],0),handler); self.event.set(); return self.server
        self.p=patch.object(ui,'ThreadingHTTPServer',side_effect=factory); self.p.start(); self.addCleanup(self.p.stop)
        self.mock_owner=patch.object(ui.m,'Owner',return_value=object()); self.mock_owner.start(); self.addCleanup(self.mock_owner.stop)
        self.run=patch.object(ui,'run',return_value={'ok':True}); self.mock_run=self.run.start(); self.addCleanup(self.run.stop)
        self.thread=threading.Thread(target=ui.serve,args=(self.home,self.dist,0),daemon=True); self.thread.start(); self.assertTrue(self.event.wait(3)); self.addCleanup(self.close)
    def close(self): self.server.shutdown(); self.thread.join(3)
    def request(self,method,path,headers=None,body=None):
        c=http.client.HTTPConnection('127.0.0.1',self.server.server_port,timeout=3)
        try:
            c.request(method,path,body=body,headers=headers or {}); r=c.getresponse(); return r.status,dict(r.getheaders()),r.read()
        finally:c.close()
    def login(self):
        status,headers,_=self.request('GET','/',{'Authorization':'Bearer '+self.token}); self.assertEqual(status,200); self.assertIn('HttpOnly',headers['Set-Cookie']); self.assertIn('Secure',headers['Set-Cookie']); return headers['Set-Cookie'].split(';')[0]
    def post(self,cookie,origin='https://agents.example.test',body=None):
        return self.request('POST','/api/agents',{'Cookie':cookie,'Origin':origin,'Content-Type':'application/json'},json.dumps(body or {'op':'roster','body':{}}))
    def test_unauthenticated(self): self.assertEqual(self.request('GET','/')[0],403); self.assertEqual(self.post('')[0],403); self.mock_run.assert_not_called()
    def test_cookie_session(self):
        cookie=self.login(); self.assertEqual(self.request('GET','/assets/main.js',{'Cookie':cookie})[0],200); self.assertEqual(self.post(cookie)[0],200); self.mock_run.assert_called_once()
    def test_csrf(self): self.assertEqual(self.post(self.login(),'https://attacker.test')[0],403); self.mock_run.assert_not_called()
    def test_rotation(self):
        cookie=self.login(); ui.pair(self.home,'https://agents.example.test'); self.assertEqual(self.post(cookie)[0],403)
    def test_path(self): self.assertEqual(self.request('GET','/../../owner-session.json',{'Cookie':self.login()})[0],404)
    def test_content_security(self):
        _,h,_=self.request('GET','/',{'Authorization':'Bearer '+self.token}); self.assertIn("connect-src 'self'",h['Content-Security-Policy']); self.assertIn('microphone=()',h['Permissions-Policy'])
if __name__=='__main__': unittest.main()
