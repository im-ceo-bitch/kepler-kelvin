import hashlib, http.client, json, pathlib, tempfile, threading, unittest
from unittest.mock import patch
import server as ui
import engineering as eng
import openclaw_adapter as adapter
import team as t

class DesktopHTTP(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.home=pathlib.Path(self.tmp.name); self.dist=self.home/'dist'; self.dist.mkdir(); (self.dist/'index.html').write_text('<html>Kelvin</html>')
        self.token=ui.pair(self.home,'https://studio.example.test'); event=threading.Event(); original=ui.ThreadingHTTPServer
        def factory(addr,handler):
            self.server=original((addr[0],0),handler); event.set(); return self.server
        patcher=patch.object(ui,'ThreadingHTTPServer',side_effect=factory); patcher.start(); self.addCleanup(patcher.stop)
        patcher=patch.object(adapter,'Studio'); self.studio=patcher.start(); self.addCleanup(patcher.stop)
        self.studio.return_value.run.return_value={'bots':[{'id':'a','name':'Designer','title':'UI','soul':'private instructions','threadId':'private thread','appearance':{'shape':'circle','color':'#123456'},'busy':False,'state':'ready','modelSelection':{'model':'openai/gpt-test'},'engineeringJob':{'id':'job','label':'Awaiting Mac approval','working':False}}]}
        patcher=patch.object(eng,'list_jobs',return_value={'jobs':[]}); self.jobs=patcher.start(); self.addCleanup(patcher.stop)
        patcher=patch.object(eng,'control',return_value={'ok':True,'job':{'id':'j'}}); self.control=patcher.start(); self.addCleanup(patcher.stop)
        patcher=patch.object(eng,'details',return_value={'job':{'id':'j'},'reports':[]}); self.details=patcher.start(); self.addCleanup(patcher.stop)
        self.thread=threading.Thread(target=ui.serve,args=(self.home,self.dist,0,'openclaw'),daemon=True); self.thread.start(); self.assertTrue(event.wait(3)); self.addCleanup(self.close)
    def close(self): self.server.shutdown(); self.thread.join(3)
    def post(self,op='desktop-snapshot',body=None,token=None,origin='https://studio.example.test',path='/api/desktop',cookie=None):
        headers={'Content-Type':'application/json','Origin':origin,'Authorization':'Bearer '+(self.token if token is None else token)}
        if cookie: headers['Cookie']=cookie
        c=http.client.HTTPConnection('127.0.0.1',self.server.server_port,timeout=3)
        try:
            c.request('POST',path,json.dumps({'op':op,'body':body or {}}),headers); r=c.getresponse(); return r.status,json.loads(r.read())
        finally: c.close()
    def test_snapshot_redacts_prompts_and_thread(self):
        code,data=self.post(); self.assertEqual(code,200); self.assertEqual(data['backend'],'openclaw'); self.assertEqual(data['monitorVersion'],1); self.assertFalse(data['workerWatching']); self.assertEqual(data['bots'][0]['name'],'Designer'); self.assertNotIn('soul',data['bots'][0]); self.assertNotIn('threadId',data['bots'][0]); self.assertNotIn(self.token,json.dumps(data))
    def test_bad_bearer_denied(self):
        self.assertEqual(self.post(token='b'*64)[0],403); self.studio.assert_not_called()
    def test_wrong_origin_denied(self):
        self.assertEqual(self.post(origin='https://evil.example')[0],403); self.studio.assert_not_called()
    def test_rotation_revokes_desktop(self):
        ui.pair(self.home,'https://studio.example.test'); self.assertEqual(self.post()[0],403); self.studio.assert_not_called()
    def test_direct_bearer_does_not_grant_web_post(self):
        self.assertEqual(self.post('roster',path='/api/agents')[0],403); self.studio.assert_not_called()
    def test_desktop_mutations_are_allowlisted(self):
        for op in ['create','send','model','archive','engineering-approve','engineering-resume','config.patch','history']:
            self.assertEqual(self.post(op,{'id':'j'})[0],409)
        self.studio.assert_not_called(); self.control.assert_not_called()
    def test_desktop_body_rejects_extra_fields(self):
        self.assertEqual(self.post('engineering-stop',{'id':'j','command':'anything'})[0],409); self.control.assert_not_called()
        self.assertEqual(self.post('desktop-snapshot',{'id':'j'})[0],409); self.studio.assert_not_called()
    def test_controls_and_details(self):
        for op in ['start','pause','stop']:
            self.assertEqual(self.post('engineering-'+op,{'id':'j'})[0],200); self.control.assert_called_with(self.home,'j',op)
        self.assertEqual(self.post('engineering-details',{'id':'j'})[0],200); self.details.assert_called_with(self.home,'j')
    def test_worker_watching_real_lock(self):
        root=t.private_dir(self.home/'engineering-jobs'); self.assertFalse(ui.worker_watching(self.home))
        with t.lock(root,'watch.lock'):
            self.assertTrue(ui.worker_watching(self.home)); self.assertTrue(self.post()[1]['workerWatching'])
        self.assertFalse(ui.worker_watching(self.home))
    def test_worker_lock_symlink_denied(self):
        root=t.private_dir(self.home/'engineering-jobs'); (root/'watch.lock').symlink_to('/dev/null')
        self.assertEqual(self.post()[0],400)

if __name__=='__main__': unittest.main()
