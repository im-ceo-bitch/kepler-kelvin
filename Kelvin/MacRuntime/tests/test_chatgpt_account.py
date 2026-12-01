"""Offline contract and subprocess integration tests. No OpenAI credentials/network."""
import json, os, pathlib, sys, tempfile, time, unittest, uuid
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
import chatgpt_account as cg

FAKE = r'''
import json, os, pathlib, sys, time
state=pathlib.Path(os.environ['OPENCLAW_STATE_DIR']); args=sys.argv[1:]
assert os.environ['HOME'] != os.environ.get('ORIGINAL_HOME')
assert not any(k in os.environ for k in ('OPENAI_API_KEY','CODEX_API_KEY','ANTHROPIC_API_KEY'))
assert str(state).startswith(str(pathlib.Path.cwd()))
assert 'secret user prompt' not in ' '.join(args)
profile=state/'fixture-profile'; mode=state/'fixture-mode'
kind=mode.read_text() if mode.exists() else ''
if args[:3]==['models','auth','list']:
    print(json.dumps({'profiles':[{'id':'openai:fixture','provider':'openai','type':'api_key' if kind=='api' else 'oauth','email':'test@example.com'}] if profile.exists() else []}))
elif args[:3]==['models','auth','login']:
    assert args==['models','auth','login','--provider','openai','--method','oauth']
    if kind=='disabled': print('device code not enabled; localhost:1455',flush=True);sys.exit(1)
    print('Open https://auth.openai.com/codex/device',flush=True)
    print('Enter ABCD-EFGH',flush=True)
    print('NEVER_EXPORT_RAW_FIXTURE_SECRET',flush=True)
    while not (state/'fixture-approve').exists(): time.sleep(.05)
    profile.touch()
elif args[:3]==['models','auth','logout']:
    assert args[3:]==['openai:fixture','--yes']; profile.unlink()
elif args[:2]==['models','list']:
    print(json.dumps({'models':[{'key':'openai/gpt-fixture','available':True},{'key':'openai/gpt-audio','available':True},{'key':'anthropic/claude','available':True}]}))
elif args[:3]==['infer','model','run']:
    assert args[3:]==['--local','--model','openai/gpt-fixture','--prompt-stdin','--json']
    assert profile.exists()
    text=sys.stdin.read()
    if kind=='quota': print('429 rate limit raw secret',file=sys.stderr);sys.exit(1)
    print(json.dumps({'ok':True,'capability':'model.run','transport':'local','provider':'openai','model':'gpt-fixture','outputs':[{'text':'KELVIN_OK' if text=='Reply with exactly: KELVIN_OK' else 'fixture reply'}]}))
else: sys.exit(1)
'''

class ChatGPTAccountTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.home=pathlib.Path(self.temp.name); self.conf={'digest':'a'*64,'workspace':str(uuid.uuid4())}
        self.allowed=True; self.account=cg.Account(self.home,self.conf,lambda:self.allowed)
        self.addCleanup(self.stop)
        fake=self.home/'fake-openclaw'; fake.write_text('#!'+sys.executable+'\n'+FAKE);fake.chmod(0o700)
        cfg=self.home/'chatgpt-cli.json'; cfg.write_text(json.dumps({'executable':str(fake)}));cfg.chmod(0o600)
    def stop(self):
        self.account.cancel.set()
        if self.account.thread: self.account.thread.join(6)
    def wait(self,states,operation=None):
        end=time.monotonic()+8
        while time.monotonic()<end:
            r=self.account.request('status',operation=operation)
            if r['state'] in states: return r
            time.sleep(.04)
        self.fail('Unexpected status: '+str(self.account.snapshot()))
    def done(self):
        self.account.thread.join(6); self.assertFalse(self.account.thread.is_alive())
    def ready(self):
        _,state,_=self.account.storage(); (state/'fixture-profile').touch()
        self.account.request('inspect'); self.done();self.assertEqual(self.account.snapshot()['state'],'unverified')
        self.account.request('test','openai/gpt-fixture');self.done();self.assertEqual(self.account.snapshot()['state'],'connected')
        return state
    def test_device_flow_and_real_subprocess_fixture(self):
        self.account.request('start');r=self.wait({'awaiting'}); self.assertEqual(r['deviceCode'],'ABCD-EFGH');self.assertEqual(r['url'],cg.DEVICE_URL)
        self.assertNotIn('NEVER_EXPORT',json.dumps(r)); _,state,_=self.account.storage();(state/'fixture-approve').touch();self.done()
        r=self.account.snapshot();self.assertEqual(r['state'],'unverified');self.assertEqual(r['models'],['openai/gpt-fixture']);self.assertEqual(r['account'],'t•••@example.com');self.assertIsNone(r['deviceCode'])
        self.account.request('test','openai/gpt-fixture');self.done();self.assertEqual(self.account.snapshot()['state'],'connected')
        operation=str(uuid.uuid4());self.account.request('ask','openai/gpt-fixture','secret user prompt',operation);self.done()
        self.assertNotIn('reply',self.account.snapshot());self.assertNotIn('reply',self.account.snapshot(str(uuid.uuid4())))
        self.assertEqual(self.account.snapshot(operation)['reply'],'fixture reply')
        with self.assertRaisesRegex(cg.SafeError,'REQUEST_ALREADY_USED'):self.account.request('ask','openai/gpt-fixture','secret user prompt',operation)
        self.account.request('disconnect');self.done();self.assertEqual(self.account.snapshot()['state'],'disconnected')
    def test_cancel_and_revocation(self):
        self.account.request('start');self.wait({'awaiting'});self.account.request('cancel');self.done();self.assertEqual(self.account.snapshot()['code'],'CANCELLED')
        self.account.request('start');self.wait({'awaiting'});self.allowed=False;self.done();self.assertEqual(self.account.snapshot()['code'],'CANCELLED')
    def test_api_key_refused(self):
        _,state,_=self.account.storage(); (state/'fixture-profile').touch();(state/'fixture-mode').write_text('api')
        self.account.request('inspect');self.done();self.assertEqual(self.account.snapshot()['code'],'SUBSCRIPTION_NOT_VERIFIED')
    def test_quota_failure_does_not_fallback(self):
        state=self.ready();(state/'fixture-mode').write_text('quota');self.account.request('ask','openai/gpt-fixture','hello',str(uuid.uuid4()));self.done()
        self.assertEqual(self.account.snapshot()['code'],'USAGE_LIMIT');self.assertNotIn('raw secret',json.dumps(self.account.snapshot()))
    def test_browser_callback_not_exposed(self):
        _,state,_=self.account.storage();(state/'fixture-mode').write_text('disabled');self.account.request('start');self.done();self.assertEqual(self.account.snapshot()['code'],'BROWSER_CALLBACK_REQUIRED')
    def test_opt_in_and_malformed_actions(self):
        (self.home/'chatgpt-cli.json').unlink(); self.assertEqual(self.account.request('status')['code'],'HOST_OPT_IN_REQUIRED')
        with self.assertRaisesRegex(cg.SafeError,'INVALID_ACTION'):self.account.request('shell')
        with self.assertRaisesRegex(cg.SafeError,'MODEL_UNAVAILABLE'):self.account.request('test','openai/../../test')
        with self.assertRaisesRegex(cg.SafeError,'TEST_REQUIRED'):self.account.request('ask','openai/gpt-fixture','hello',str(uuid.uuid4()))
    def test_contract_rejects_untrusted_data(self):
        with self.assertRaisesRegex(cg.SafeError,'PROFILE_AMBIGUOUS'):cg.oauth_profile([{},{}])
        with self.assertRaisesRegex(cg.SafeError,'CLI_CONTRACT_UNKNOWN'):cg.inference_text({'ok':True,'provider':'anthropic'},'openai/gpt-fixture')
        self.assertEqual(cg.classify('HTTP 401 Unauthorized'),'AUTH_EXPIRED');self.assertEqual(cg.classify('HTTP 403 Forbidden'),'ACCESS_DENIED')
        self.assertEqual(cg.classify('unknown option --method'),'CLI_INCOMPATIBLE')
    def test_invalid_host_config_permissions(self):
        (self.home/'chatgpt-cli.json').chmod(0o644);self.assertEqual(self.account.request('status')['code'],'UNSAFE_STORAGE')

if __name__=='__main__':unittest.main()
