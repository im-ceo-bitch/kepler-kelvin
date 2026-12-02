import copy, json, tempfile, unittest
from pathlib import Path
import openclaw_adapter as a
import team as t

class Fake:
    def __init__(self):
        self.cfg={'agents':{'ownership':'explicit','entries':{'main':{'name':'Kelvin','model':'google/other'}},'defaults':{'systemAgent':{'agentId':'main'}}},'bindings':[{'agentId':'main','match':{'channel':'telegram'}}]}
        self.calls=[]; self.hash='revision'; self.status='timeout'; self.auth_bad=False; self.fail_patch=False; self.fail_send=False
    def auth(self,agent): return 'openai:other' if self.auth_bad and agent!='main' else 'openai:existing'
    def rpc(self,m,p=None):
        self.calls.append((m,copy.deepcopy(p))); p=p or {}
        if m=='config.get': return {'config':copy.deepcopy(self.cfg),'hash':self.hash}
        if m=='config.patch':
            if self.fail_patch: raise t.SafeError('conflict')
            assert p['baseHash']==self.hash
            self.cfg['agents']['entries'].update(json.loads(p['raw'])['agents']['entries']); return {'ok':True}
        if m=='agents.list': return {'agents':[{'id':x} for x in self.cfg['agents']['entries']]}
        if m=='models.list': return {'models':[{'id':'gpt-6.2','provider':'openai'},{'id':'openai/gpt-5.6'},{'id':'openai/gpt-codex'},{'id':'google/gemini'},{'id':'openai/gpt-audio'}]}
        if m=='chat.history': return {'messages':[{'role':'user','content':'Hello','id':'1'},{'role':'assistant','content':[{'type':'text','text':'Hi'},{'type':'thinking','text':'private'}],'id':'2'},{'role':'tool','content':'secret'}]}
        if m=='chat.send':
            if self.fail_send: raise t.SafeError('timeout')
            return {'runId':p['idempotencyKey']}
        if m=='agent.wait': return {'status':self.status}
        if m=='chat.abort': return {'aborted':True}
        raise AssertionError(m)

class Tests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup); self.fake=Fake(); self.s=a.Studio(Path(self.tmp.name),self.fake)
    def create(self,**kw):
        return self.s.run('create',dict(name='Designer',title='Design',soul='Review UI',instance=a.INSTANCE,model='openai/gpt-6.2',shape='circle',color='#abcdef',**kw))['bot']
    def target(self,row): return {'id':row['id'],'thread':row['threadId']}
    def send(self,row,text='Hello'): return self.s.run('send',dict(self.target(row),text=text,sendId='a'*32))
    def test_models_only_gpt(self):
        self.assertEqual(self.s.catalog(),['openai/gpt-5.6','openai/gpt-6.2'])
    def test_create_preserves_original(self):
        old=copy.deepcopy(self.fake.cfg); row=self.create(); new=self.fake.cfg['agents']['entries'][row['id']]
        self.assertEqual(self.fake.cfg['bindings'],old['bindings']); self.assertEqual(self.fake.cfg['agents']['entries']['main'],old['agents']['entries']['main']); self.assertEqual(new['model']['fallbacks'],[]); self.assertEqual(new['tools']['deny'],['*']); self.assertEqual(new['modelPolicy']['allow'],['openai/gpt-6.2']); self.assertEqual(row['appearance']['color'],'#abcdef'); self.assertEqual(self.s.load()['agents'][row['id']]['state'],'ready')
    def test_implicit_ownership_refused(self):
        del self.fake.cfg['agents']['ownership']; self.assertRaises(t.SafeError,self.create); self.assertFalse(any(x[0]=='config.patch' for x in self.fake.calls))
    def test_pending_after_patch_failure(self):
        self.fake.fail_patch=True; self.assertRaises(t.SafeError,self.create); row=next(iter(self.s.load()['agents'].values())); self.assertEqual(row['state'],'pending'); self.assertRaises(t.SafeError,self.create)
    def test_auth_mismatch(self):
        self.fake.auth_bad=True; self.assertRaises(t.SafeError,self.create); self.assertEqual(next(iter(self.s.load()['agents'].values()))['state'],'pending')
    def test_owned_session_only(self):
        row=self.create(); self.assertRaises(t.SafeError,self.s.run,'history',{'id':'main','thread':'agent:main:main'}); self.assertRaises(t.SafeError,self.s.run,'send',{'id':row['id'],'thread':'agent:main:main','text':'Hi','sendId':'a'*32})
    def test_run_and_stop(self):
        row=self.create(); self.send(row); self.assertTrue(self.s.run('roster',{})['bots'][0]['busy']); self.assertRaises(t.SafeError,self.send,row); self.s.run('stop',self.target(row)); self.assertEqual(self.fake.calls[-1][0],'chat.abort'); self.fake.status='ok'; self.assertFalse(self.s.run('roster',{})['bots'][0]['busy'])
    def test_timeout_never_resubmits(self):
        row=self.create(); self.fake.fail_send=True; self.assertRaises(t.SafeError,self.send,row); self.assertRaises(t.SafeError,self.send,row); self.assertEqual(sum(m=='chat.send' for m,_ in self.fake.calls),1)
    def test_policy_drift(self):
        row=self.create(); self.fake.cfg['agents']['entries'][row['id']]['tools']={}; self.assertRaises(t.SafeError,self.send,row); self.assertFalse(any(m=='chat.send' for m,_ in self.fake.calls))
    def test_slash_command_denied(self):
        row=self.create(); self.assertRaises(t.SafeError,self.send,row,'/model google/gemini'); self.assertFalse(any(m=='chat.send' for m,_ in self.fake.calls))
    def test_history_text_only(self):
        row=self.create(); result=self.s.run('history',self.target(row)); self.assertEqual([x['text'] for x in result['messages']],['Hello','Hi'])
    def test_profile_model_new_session(self):
        row=self.create(); r=self.s.run('profile',{'id':row['id'],'name':'QA','title':'QA','soul':'Test'})['bot']; self.assertNotEqual(r['threadId'],row['threadId']); self.assertEqual(r['name'],'QA'); self.assertEqual(r['soul'],'Test'); r2=self.s.run('model',{'id':row['id'],'instance':a.INSTANCE,'model':'openai/gpt-5.6'})['bot']; self.assertNotEqual(r2['threadId'],r['threadId'])
    def test_no_other_provider(self):
        self.assertRaises(t.SafeError,self.s.run,'create',{'name':'X','title':'X','soul':'X','instance':a.INSTANCE,'model':'google/gemini'})
    def test_archive_not_delete(self):
        row=self.create(); self.s.run('archive',{'id':row['id']}); self.assertEqual(self.s.run('roster',{})['bots'],[]); self.assertIn(row['id'],self.fake.cfg['agents']['entries'])
    def test_no_raw_rpc(self): self.assertRaises(t.SafeError,self.s.run,'config.get',{})
    def test_oauth_only(self):
        self.assertRaises(t.SafeError,a.profile_id,[{'provider':'openai','id':'openai:key','type':'api_key'}]); self.assertEqual(a.profile_id([{'provider':'openai','id':'openai:existing','type':'oauth'}]),'openai:existing')

if __name__=='__main__': unittest.main()
