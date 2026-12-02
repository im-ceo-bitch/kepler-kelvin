import hashlib, importlib.util, json, tempfile, unittest
from pathlib import Path
from unittest.mock import patch, MagicMock
spec=importlib.util.spec_from_file_location('local_runtime',Path(__file__).with_name('local-runtime.py'))
r=importlib.util.module_from_spec(spec); spec.loader.exec_module(r)
ORIGIN='https://mac.example.ts.net'; HOST='mac.example.ts.net:443'
class LocalRuntimeTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup); self.home=Path(self.tmp.name)
    def route_data(self,public=False,proxy='http://127.0.0.1:8791'):
        return [json.dumps({'BackendState':'Running','Self':{'DNSName':'mac.example.ts.net.'}}).encode(),json.dumps({'Web':{HOST:{'Handlers':{'/':{'Proxy':proxy}}}},'AllowFunnel':{HOST:public}}).encode()]
    def test_route_private(self):
        with patch.object(r.subprocess,'check_output',side_effect=self.route_data()),patch.object(r.shutil,'which',return_value='/bin/tailscale'):
            self.assertEqual(r.route(),ORIGIN)
    def test_route_public_refused(self):
        with patch.object(r.subprocess,'check_output',side_effect=self.route_data(True)),patch.object(r.shutil,'which',return_value='/bin/tailscale'):
            self.assertRaises(r.t.SafeError,r.route)
    def test_wrong_target_refused(self):
        with patch.object(r.subprocess,'check_output',side_effect=self.route_data(proxy='http://127.0.0.1:18789')),patch.object(r.shutil,'which',return_value='/bin/tailscale'):
            self.assertRaises(r.t.SafeError,r.route)
    def test_existing_pair_reused_not_rotated(self):
        token=r.ui.pair(self.home,ORIGIN); p=self.home/'agents-ui-pair.json'; before=p.read_bytes()
        self.assertEqual(r.credential(self.home,ORIGIN,token),token); self.assertEqual(p.read_bytes(),before)
        self.assertRaises(r.t.SafeError,r.credential,self.home,ORIGIN,'a'*64); self.assertEqual(p.read_bytes(),before)
    def test_new_receipt_recovery_and_ack(self):
        with patch.object(r,'listening',return_value=False): token=r.credential(self.home,ORIGIN,'')
        self.assertEqual(r.credential(self.home,ORIGIN,''),token)
        r.acknowledge(self.home,{'token':'x'}); self.assertTrue((self.home/'desktop-pairing-receipt.json').exists())
        r.acknowledge(self.home,{'token':token}); self.assertFalse((self.home/'desktop-pairing-receipt.json').exists())
        self.assertEqual(r.t.read_json(self.home/'agents-ui-pair.json')['digest'],hashlib.sha256(token.encode()).hexdigest())
    def test_occupied_port_no_new_pair(self):
        with patch.object(r,'listening',return_value=True): self.assertRaises(r.t.SafeError,r.credential,self.home,ORIGIN,'')
        self.assertFalse((self.home/'agents-ui-pair.json').exists())
    def test_existing_service_no_duplicate(self):
        token=r.ui.pair(self.home,ORIGIN)
        with patch.object(r,'CLI') as cli,patch.object(r,'route',return_value=ORIGIN),patch.object(r,'listening',return_value=True),patch.object(r,'snapshot',return_value=True),patch.object(r,'launch') as launch:
            self.assertEqual(r.setup(self.home,{'token':token})['token'],token); launch.assert_not_called(); cli.return_value.rpc.assert_called_once_with('health')
    def test_foreign_service_not_replaced(self):
        token=r.ui.pair(self.home,ORIGIN)
        with patch.object(r,'CLI'),patch.object(r,'route',return_value=ORIGIN),patch.object(r,'listening',return_value=True),patch.object(r,'snapshot',return_value=False),patch.object(r,'launch') as launch:
            self.assertRaises(r.t.SafeError,r.setup,self.home,{'token':token}); launch.assert_not_called()
    def test_different_origin_no_rotation(self):
        token=r.ui.pair(self.home,ORIGIN)
        self.assertRaises(r.t.SafeError,r.credential,self.home,'https://other.ts.net',token)
    def test_worker_existing_no_duplicate(self):
        with patch.object(r.ui,'worker_watching',return_value=True),patch.object(r,'launch') as launch:
            self.assertTrue(r.worker(self.home)['ok']); launch.assert_not_called()
    def test_job_requires_owner_authorization(self):
        import engineering as eng
        with patch.object(eng,'Host'),patch.object(eng,'Workflow') as workflow,patch('openclaw_adapter.Studio'):
            self.assertRaises(r.t.SafeError,r.engineering_action,self.home,{'action':'create-job'}); workflow.return_value.create.assert_not_called()
    def test_approval_requires_owner_authorization(self):
        import engineering as eng
        with patch.object(eng,'Host'),patch.object(eng,'Workflow') as workflow,patch('openclaw_adapter.Studio'):
            self.assertRaises(r.t.SafeError,r.engineering_action,self.home,{'action':'approve','id':'a'*32}); workflow.return_value.approve.assert_not_called()
    def test_stage_runtime_copy_and_tamper(self):
        src=self.home/'bundle'; (src/'AgentsUI').mkdir(parents=True); (src/'dist').mkdir()
        for name in ('team.py','manage.py','local-runtime.py','AgentsUI/server.py','AgentsUI/openclaw_adapter.py','AgentsUI/engineering.py','dist/index.html'):
            (src/name).write_text(name)
        with patch.object(r,'HERE',src):
            dest=r.stage_runtime(self.home)
            self.assertEqual((dest/'dist/index.html').read_text(),'dist/index.html')
            self.assertEqual(r.stage_runtime(self.home),dest)
            (dest/'dist/index.html').write_text('changed')
            self.assertRaises(r.t.SafeError,r.stage_runtime,self.home)
if __name__=='__main__': unittest.main()
