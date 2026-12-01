import copy
import hashlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import kelvin_runtime as k
import autonomy as a
import learning as l


def target(name,role='AXButton'):
    return {'role':role,'fingerprint':hashlib.sha256(name.encode()).hexdigest()}


def demo(choice='A',field=True):
    steps=[{'op':'press','target':target(choice)}]
    if field: steps.append({'op':'input','target':target('draft','AXTextField')})
    steps.append({'op':'press','target':target('next')})
    return {'scope':l.scope('safari','example.org'),'steps':steps,'anchor':target('done'+choice,'AXHeading'),'anchorInitiallyAbsent':True}


class FakeAX:
    """Protocol simulation only; never evidence of real macOS AX behavior."""
    def __init__(self,plan):
        self.plan=plan;self.actions=[];self.calls=[];self.anchor=False;self.ambiguous=False;self.fail=False;self.bad_readback=False;self.missing=False;self.no_final=False
    def __call__(self,op,scope,payload):
        self.calls.append(op)
        t=payload['target']
        if op=='learning-match':
            if t==self.plan['anchor']: return {'count':int(self.anchor)}
            return {'count':2 if self.ambiguous else 0 if self.missing else 1}
        self.actions.append((op,payload))
        if self.fail: return {'delivered':False}
        if len(self.actions)==len(self.plan['steps']) and not self.no_final: self.anchor=True
        return {'delivered':True,'readback':not self.bad_readback}


class LearningTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.home=Path(self.tmp.name)/'private';self.db=k.connect(self.home)
    def tearDown(self):
        self.db.close();self.tmp.cleanup()
    def setup_skill(self,field=True):
        l.save(self.db,'demo','first',demo(field=field)); p=l.approve(self.db,'demo',1)
        return FakeAX(p['variants']['first'])
    def run_skill(self,adapter,values=None):
        return l.execute(self.db,self.home,'demo','first',1,{'field_2':'new draft'} if values is None else values,adapter=adapter,delay=0)
    def test_one_shot(self):
        p=l.save(self.db,'demo','first',demo()); self.assertFalse(p['approved']);self.assertEqual(p['demonstrations'],1);self.assertEqual(p['variants']['first']['parameters'],['field_2'])
    def test_two_shot_preserves_correlations(self):
        l.save(self.db,'demo','first',demo());l.approve(self.db,'demo',1)
        p=l.save(self.db,'demo','second',demo('B'));self.assertEqual(p['variableTargets'],[1]);self.assertEqual(p['revision'],2);self.assertFalse(p['approved']);self.assertEqual(set(p['variants']),{'first','second'});self.assertNotEqual(p['variants']['first']['anchor'],p['variants']['second']['anchor'])
    def test_two_shot_different_shape_atomic(self):
        l.save(self.db,'demo','first',demo())
        with self.assertRaises(k.RuntimeErrorSafe): l.save(self.db,'demo','second',demo('B',False))
        self.assertEqual(l.describe(l.get(self.db,'demo'))['demonstrations'],1)
    def test_two_shot_different_scope(self):
        l.save(self.db,'demo','first',demo());t=demo('B');t['scope']['host']='other.org'
        with self.assertRaises(k.RuntimeErrorSafe): l.save(self.db,'demo','second',t)
    def test_third_demo_refused(self):
        l.save(self.db,'demo','first',demo());l.save(self.db,'demo','second',demo('B'))
        with self.assertRaises(k.RuntimeErrorSafe): l.save(self.db,'demo','third',demo('C'))
    def test_sensitive_trace_fields_rejected(self):
        t=demo();t['steps'][1]['value']='my secret'
        with self.assertRaises(k.RuntimeErrorSafe): l.save(self.db,'demo','first',t)
    def test_secure_role_rejected(self):
        t=demo();t['steps'][1]['target']['role']='AXSecureTextField'
        with self.assertRaises(k.RuntimeErrorSafe): l.trace(t)
    def test_scope_validation(self):
        for h in ('https://example.org','example.org/path','localhost','a..org','a.org:443',''):
            with self.assertRaises(k.RuntimeErrorSafe): l.scope('safari',h)
        with self.assertRaises(k.RuntimeErrorSafe): l.scope('telegram')
    def test_marker_not_initial(self):
        t=demo();t['anchorInitiallyAbsent']=False
        with self.assertRaises(k.RuntimeErrorSafe): l.trace(t)
    def test_marker_not_action(self):
        t=demo();t['anchor']=t['steps'][0]['target']
        with self.assertRaises(k.RuntimeErrorSafe): l.trace(t)
    def test_unapproved_never_calls_adapter(self):
        p=l.save(self.db,'demo','first',demo());f=FakeAX(p['variants']['first'])
        with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(f)
        self.assertEqual(f.calls,[])
    def test_revision_mismatch(self):
        f=self.setup_skill();l.save(self.db,'demo','second',demo('B'));l.approve(self.db,'demo',2)
        with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(f)
        self.assertEqual(f.calls,[])
    def test_stale_approval(self):
        self.setup_skill();l.save(self.db,'demo','second',demo('B'))
        with self.assertRaises(k.RuntimeErrorSafe): l.approve(self.db,'demo',1)
    def test_replay_local_and_parameter_not_persisted(self):
        f=self.setup_skill();out=self.run_skill(f,{'field_2':'test text uniquely private'});self.assertEqual(out['state'],'marker_verified');self.assertEqual(out['externalModelCalls'],0);self.assertEqual(f.actions[1][1]['value'],'test text uniquely private'); self.assertNotIn('test text uniquely private','\n'.join(self.db.iterdump()))
    def test_missing_parameters(self):
        f=self.setup_skill()
        with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(f,{})
        self.assertEqual(f.calls,[])
    def test_invalid_parameters(self):
        f=self.setup_skill()
        with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(f,{'field_2':'hello\nsubmit'})
        self.assertEqual(f.calls,[])
    def test_duplicate_match_no_effect(self):
        f=self.setup_skill();f.ambiguous=True
        with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(f)
        self.assertEqual(f.actions,[]);self.assertEqual(self.db.execute('SELECT state FROM instant_runs').fetchone()[0],'uncertain')
    def test_already_final_no_effect(self):
        f=self.setup_skill();f.anchor=True
        with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(f)
        self.assertEqual(f.actions,[])
    def test_delivered_false_no_retry(self):
        f=self.setup_skill();f.fail=True
        with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(f)
        self.assertEqual(len(f.actions),1)
    def test_input_readback_failure_stops(self):
        f=self.setup_skill();f.bad_readback=True
        with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(f)
        self.assertEqual(len(f.actions),2);self.assertEqual(self.db.execute('SELECT completed FROM instant_runs').fetchone()[0],1)
    def test_final_marker_missing_uncertain(self):
        f=self.setup_skill();f.no_final=True
        with patch('learning.time.monotonic',side_effect=iter(range(0,100,10))),patch('learning.time.sleep'):
            with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(f)
        self.assertEqual(self.db.execute('SELECT state FROM instant_runs').fetchone()[0],'uncertain')
    def test_missing_target_no_retry_effect(self):
        f=self.setup_skill();f.missing=True
        with patch('learning.time.monotonic',side_effect=iter(range(0,100,10))),patch('learning.time.sleep'):
            with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(f)
        self.assertEqual(f.actions,[])
    def test_pause_mid_run_stops(self):
        f=self.setup_skill()
        def adapter(op,s,p):
            r=f(op,s,p)
            if op=='learning-press': k.set_setting(self.db,'paused',True)
            return r
        with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(adapter)
        self.assertEqual(len(f.actions),1)
    def test_reopen_persistence(self):
        self.setup_skill(); self.db.close();self.db=k.connect(self.home);self.assertTrue(l.describe(l.get(self.db,'demo'))['approved'])
    def test_gui_lock_blocks_replay(self):
        f=self.setup_skill()
        with k.gui_lock(self.home):
            with self.assertRaises(k.RuntimeErrorSafe): self.run_skill(f)
        self.assertEqual(f.calls,[])
    def test_existing_workflows_preserved(self):
        a.save(self.db,'original',[['status',[]]],'manual-review');self.setup_skill();self.assertEqual(a.query(self.db,'workflows')[0]['name'],'original')
    def test_chat_local_only_no_execution(self):
        self.setup_skill();self.assertEqual(a.chat(self.db,'/learned')['result'][0]['name'],'demo');r=a.chat(self.db,'/learned demo');self.assertEqual(r['route'],'needs_confirmation');self.assertFalse(r['executed'])
    def test_companion_cannot_run_learning(self):
        import bridge
        import uuid
        self.setup_skill()
        with self.assertRaises(k.RuntimeErrorSafe): bridge.dispatch(self.db,{'launch':True},str(uuid.uuid4()),'/learned demo')
    def test_pause_prevents_save(self):
        k.set_setting(self.db,'paused',True)
        with self.assertRaises(k.RuntimeErrorSafe): l.save(self.db,'demo','first',demo())
    def test_crashed_run_not_replayed(self):
        f=self.setup_skill();self.db.execute("INSERT INTO instant_runs(name,revision,variant,state,created,updated) VALUES('demo',1,'first','running',0,0)");self.run_skill(f);self.assertEqual(self.db.execute('SELECT state FROM instant_runs ORDER BY id').fetchone()[0],'uncertain');self.assertEqual(len(f.actions),3)


if __name__=='__main__': unittest.main()
