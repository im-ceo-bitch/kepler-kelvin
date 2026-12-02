import copy
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import engineering as e
import openclaw_adapter as a
import team as t
from test_openclaw_adapter import Fake

REL='Kelvin/App/KelvinDesign.swift'
ROUTE=[{'name':'launch','taps':[]}]
AUDIT={'summary':'Spacing','issues':[{'severity':'medium','observation':'Crowded','expected':'More space'}]}
CLEAR={'summary':'Looks correct','issues':[]}
EDIT={'summary':'Adjust padding','edits':[{'path':REL,'before':'padding(4)','after':'padding(8)'}]}

class MockHost:
    def __init__(self): self.builds=[]; self.shots=[]; self.fail=False
    def prepare(self,repo,work,udid):
        import shutil
        shutil.copytree(repo,work); return 'a'*40
    def build(self,path,row,cancel):
        if self.fail: raise t.SafeError('Build failed')
        self.builds.append(row['stage'])
    def screenshot(self,path,row,checkpoint,index,cancel):
        self.shots.append((row['stage'],checkpoint['name'])); e.private_bytes(path/f"{row['stage']}-{row['iteration']}-{index}-{checkpoint['name']}.jpg",b'fake JPEG'); return b'fake JPEG'
    def gitcall(self,*args): return 'diff'
class MockModel:
    def __init__(self,studio): self.studio=studio; self.turns=[]; self.review=CLEAR
    def turn(self,path,row,agent,prompt,image=None):
        self.turns.append((agent,prompt,image))
        if agent=='developer': return copy.deepcopy(EDIT)
        return copy.deepcopy(self.review if row['stage']=='review' else AUDIT)

class EngineeringTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup); self.home=Path(self.tmp.name); self.repo=self.home/'repo'; self.repo.mkdir(); f=self.repo/REL; f.parent.mkdir(parents=True); f.write_text('Text("Hello").padding(4)\n')
        self.fake=Fake(); self.s=a.Studio(self.home,self.fake)
        self.ids=[]
        for name in ('Designer','Developer'):
            self.ids.append(self.s.run('create',{'name':name,'title':name,'soul':'UI engineering','instance':a.INSTANCE,'model':'openai/gpt-6.2'})['bot']['id'])
        self.host=MockHost(); self.model=MockModel(self.s); self.w=e.Workflow(self.home,self.host,self.model)
    def create(self,**kw):
        return self.w.create(self.repo,'12345678-1111-2222-3333-123456789abc',*self.ids,'Improve spacing',kw.get('files',[REL]),kw.get('route',ROUTE),kw.get('iterations',2))['id']
    def step(self,id): return self.w.advance(id)
    def pending(self):
        id=self.create(); self.step(id); self.step(id); self.step(id); return id,e.job_dir(self.home,id)
    def approve(self,id,path): return self.w.approve(id,t.digest(path/'plan-0.json'))
    def test_end_to_end(self):
        id,path=self.pending(); self.assertEqual(e.state(path)['status'],'awaiting-approval'); self.assertEqual((path/'worktree'/REL).read_text(),(self.repo/REL).read_text()); self.assertEqual(self.model.turns[0][2],b'fake JPEG'); self.assertIn('Crowded',self.model.turns[1][1]); self.approve(id,path); self.step(id); self.assertIn('padding(8)',(path/'worktree'/REL).read_text()); self.assertIn('padding(4)',(self.repo/REL).read_text()); self.step(id); done=self.step(id); self.assertEqual(done['status'],'completed'); self.assertEqual(self.host.builds,['baseline','rebuild']); self.assertEqual(len(e.details(self.home,id)['reports']),2); self.assertEqual(self.model.turns[-1][2],[b'fake JPEG',b'fake JPEG']); self.assertTrue((path/'changes-0.diff').is_file())
    def test_pause_at_boundary(self):
        id=self.create(); e.control(self.home,id,'pause'); self.assertTrue(self.step(id)['paused']); self.assertEqual(self.host.builds,[])
    def test_stop_without_run(self):
        id=self.create(); e.control(self.home,id,'stop'); self.assertEqual(self.step(id)['status'],'stopped'); self.assertFalse(e.reserved(self.home,self.ids[0]))
    def test_approval_hash(self):
        id,path=self.pending(); self.assertRaises(t.SafeError,self.w.approve,id,'0'*64); self.assertEqual(self.step(id)['status'],'awaiting-approval')
    def test_tampered_plan(self):
        id,path=self.pending(); self.approve(id,path); (path/'plan-0.json').write_text('{}'); self.assertRaises(t.SafeError,self.step,id); self.assertIn('padding(4)',(path/'worktree'/REL).read_text())
    def test_source_changed_after_approval(self):
        id,path=self.pending(); self.approve(id,path); (path/'worktree'/REL).write_text('other'); self.assertRaises(t.SafeError,self.step,id)
    def test_no_parallel_job(self):
        self.create(); self.assertRaises(t.SafeError,self.create)
    def test_agent_reserved(self):
        self.create(); id=self.ids[0]; row=self.s.load()['agents'][id]; self.assertRaises(t.SafeError,self.s.run,'send',{'id':id,'thread':self.s.thread(row),'text':'Hi','sendId':'a'*32}); self.assertRaises(t.SafeError,self.s.run,'archive',{'id':id})
    def test_invalid_route(self): self.assertRaises(t.SafeError,self.create,route=[{'name':'test','taps':[[0,'foo']]}])
    def test_duplicate_route(self): self.assertRaises(t.SafeError,e.validate_route,ROUTE*2)
    def test_traversal(self): self.assertRaises(t.SafeError,e.source_path,self.repo,'Kelvin/App/../Core/Secrets.swift')
    def test_core_denied(self): self.assertRaises(t.SafeError,e.source_path,self.repo,'Kelvin/Core/Secrets.swift')
    def test_symlink_denied(self):
        f=self.repo/REL; f.unlink(); f.symlink_to('/etc/passwd'); self.assertRaises(t.SafeError,e.source_path,self.repo,REL)
    def test_hardlink_denied(self):
        import os
        os.link(self.repo/REL,self.repo/'linked'); self.assertRaises(t.SafeError,e.source_path,self.repo,REL)
    def test_invalid_patch(self):
        v=copy.deepcopy(EDIT); v['edits'][0]['path']='Kelvin/Core/Secrets.swift'; self.assertRaises(t.SafeError,e.plan_response,self.repo,[REL],v)
    def test_ambiguous_anchor(self):
        (self.repo/REL).write_text('padding(4) padding(4)'); self.assertRaises(t.SafeError,e.plan_response,self.repo,[REL],EDIT)
    def test_json_schema(self):
        self.assertEqual(e.parse_response('```json\n{"a":1}\n```'),{'a':1}); self.assertRaises(t.SafeError,e.parse_response,'run rm'); self.assertRaises(t.SafeError,e.audit_response,{'issues':[]})
    def test_failure_not_retried(self):
        id=self.create(); self.host.fail=True; self.assertRaises(t.SafeError,self.step,id); self.assertEqual(self.step(id)['status'],'failed')
    def test_interrupted_not_retried(self):
        id=self.create(); path=e.job_dir(self.home,id); row=e.state(path); row['status']='running'; e.save(path,row); self.assertRaises(t.SafeError,self.step,id)
    def test_limit(self):
        self.model.review=AUDIT; id=self.create(iterations=1); path=e.job_dir(self.home,id)
        for _ in range(3): self.step(id)
        self.approve(id,path); self.step(id); self.step(id); self.assertEqual(self.step(id)['status'],'needs-review')
    def test_no_visible_issues(self):
        id=self.create(); self.step(id)
        with patch.object(self.model,'turn',return_value=CLEAR): self.assertEqual(self.step(id)['status'],'completed')
    def test_start_only_ready(self):
        id,path=self.pending(); self.assertRaises(t.SafeError,e.control,self.home,id,'start'); self.approve(id,path); self.assertTrue(e.control(self.home,id,'start')['job']['queued'])
    def test_vision_fail_closed(self):
        id=self.create(); path=e.job_dir(self.home,id); self.assertRaises(t.SafeError,e.Model(self.s).turn,path,e.state(path),'designer','Analyze',b'jpeg'); self.assertFalse(any(m=='chat.send' for m,_ in self.fake.calls))
    def test_real_model_contract_mock(self):
        id=self.create(); path=e.job_dir(self.home,id); original=self.fake.rpc; self.fake.status='ok'
        def rpc(method,params=None):
            if method=='models.list': return {'models':[{'id':'openai/gpt-6.2','input':['text','image']}]}
            if method=='chat.history': return {'messages':[{'role':'assistant','provider':'openai','model':'gpt-6.2','content':json.dumps(CLEAR)}]}
            return original(method,params)
        with patch.object(self.fake,'rpc',side_effect=rpc): self.assertEqual(e.Model(self.s).turn(path,e.state(path),'designer','Analyze',b'jpeg'),CLEAR)
        sent=[p for m,p in self.fake.calls if m=='chat.send'][0]; self.assertIn('studio-engineering-',sent['sessionKey']); self.assertEqual(sent['attachments'][0]['content'],'anBlZw=='); self.assertFalse(sent['deliver']); self.assertIsNone(e.state(path)['activeRun'])
    def test_lost_model_receipt(self):
        id=self.create(); path=e.job_dir(self.home,id); self.fake.fail_send=True; self.assertRaises(t.SafeError,e.Model(self.s).turn,path,e.state(path),'developer','Analyze'); self.assertIsNotNone(e.state(path)['activeRun'])
    def test_remote_details_no_source(self):
        id,path=self.pending(); r=e.details(self.home,id); self.assertNotIn('padding(8)',json.dumps(r)); self.assertNotIn(str(path),json.dumps(r)); self.assertEqual(r['plan']['files'],[REL])
    def test_stop_flag_before_model(self):
        id=self.create(); path=e.job_dir(self.home,id); e.control(self.home,id,'stop'); self.assertRaises(t.SafeError,e.Model(self.s).turn,path,e.state(path),'developer','Analyze')
if __name__=='__main__': unittest.main()
