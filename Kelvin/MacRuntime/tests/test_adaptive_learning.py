import copy
import json
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import kelvin_runtime as k
import learning as l
import adaptive_learning as a
import autonomy
from test_learning import demo, target, FakeAX


def stable_demo():
    t=demo(field=False)
    t['steps'][0]['target']['stable']=target('stable')['fingerprint']
    return t


class AdaptiveAX(FakeAX):
    def __init__(self,plan):
        super().__init__(plan)
        self.old=plan['steps'][0]['target'];self.new={**self.old,'fingerprint':target('new parent')['fingerprint']}
        self.ambiguous_repair=False;self.bad_identity=False
    def __call__(self,op,scope,payload):
        if op=='learning-match' and payload['target']==self.old:
            self.calls.append(op);return {'count':0}
        if op=='learning-resolve':
            self.calls.append(op)
            return {'count':2} if self.ambiguous_repair else {'count':1,'target':{**self.new,'stable':target('other')['fingerprint']} if self.bad_identity else self.new}
        return super().__call__(op,scope,payload)


class AdaptiveTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.home=Path(self.tmp.name)/'private';self.db=k.connect(self.home)
    def tearDown(self):
        self.db.close();self.tmp.cleanup()
    def skill(self,name='demo',trace=None):
        d=l.save(self.db,name,'first',trace or demo(field=False));return l.approve(self.db,name,d['revision'])
    def run_adaptive(self,f,enabled=True):
        return l.execute(self.db,self.home,'demo','first',1,{},adapter=f,delay=0,adaptive=enabled)
    def test_adaptive_exact_identity(self):
        p=self.skill(trace=stable_demo());f=AdaptiveAX(p['variants']['first']);r=self.run_adaptive(f)
        self.assertEqual(r['adaptations'],1);self.assertEqual(f.actions[0][1]['target'],f.new);self.assertEqual(r['externalModelCalls'],0)
        self.assertEqual(a.analytics(self.db)[0]['adaptedSteps'],1)
    def test_adaptive_opt_in(self):
        f=AdaptiveAX(self.skill(trace=stable_demo())['variants']['first'])
        with patch('learning.time.monotonic',side_effect=iter(range(0,100,10))),patch('learning.time.sleep'):
            with self.assertRaises(k.RuntimeErrorSafe):self.run_adaptive(f,False)
        self.assertNotIn('learning-resolve',f.calls);self.assertFalse(f.actions)
    def test_adaptive_ambiguous(self):
        f=AdaptiveAX(self.skill(trace=stable_demo())['variants']['first']);f.ambiguous_repair=True
        with self.assertRaises(k.RuntimeErrorSafe):self.run_adaptive(f)
        self.assertFalse(f.actions)
    def test_adaptive_wrong_identity(self):
        f=AdaptiveAX(self.skill(trace=stable_demo())['variants']['first']);f.bad_identity=True
        with self.assertRaises(k.RuntimeErrorSafe):self.run_adaptive(f)
        self.assertFalse(f.actions)
    def test_native_stable_forbidden(self):
        t=stable_demo();t['scope']=l.scope('finder')
        with self.assertRaises(k.RuntimeErrorSafe):l.trace(t)
    def test_adaptive_marker_initial(self):
        t=demo(field=False);t['anchor']['stable']=target('stable anchor')['fingerprint'];p=self.skill(trace=t);f=FakeAX(p['variants']['first'])
        def adapter(op,s,payload):
            if op=='learning-resolve':return {'count':1,'target':{**t['anchor'],'fingerprint':target('moved anchor')['fingerprint']}}
            return f(op,s,payload)
        with self.assertRaises(k.RuntimeErrorSafe):self.run_adaptive(adapter)
        self.assertFalse(f.actions)
    def test_correction_preserves_history_revokes_approval(self):
        self.skill();p=l.save(self.db,'demo','first',demo('B',False),replace_revision=1)
        self.assertEqual(p['revision'],2);self.assertFalse(p['approved']);self.assertEqual(self.db.execute('SELECT count(*) FROM instant_versions').fetchone()[0],2)
    def test_wrong_correction_revision(self):
        self.skill()
        with self.assertRaises(k.RuntimeErrorSafe):l.save(self.db,'demo','first',demo('B',False),replace_revision=2)
        self.assertEqual(l.get(self.db,'demo')['revision'],1)
    def test_correction_scope_change(self):
        self.skill();t=demo(field=False);t['scope']=l.scope('finder')
        with self.assertRaises(k.RuntimeErrorSafe):l.save(self.db,'demo','first',t,replace_revision=1)
    def test_rollback_is_new_unapproved_revision(self):
        p=self.skill();l.save(self.db,'demo','first',demo('B',False),replace_revision=1)
        restored=l.restore(self.db,'demo',2,1);self.assertEqual(restored['revision'],3);self.assertFalse(restored['approved']);self.assertEqual(restored['variants'],p['variants'])
    def test_delete_recreate_no_aba(self):
        self.skill();l.delete(self.db,'demo',1);p=self.skill();self.assertEqual(p['revision'],2);self.assertEqual(self.db.execute('SELECT count(*) FROM instant_versions').fetchone()[0],1)
    def test_repair_proposals_need_two_verified_runs(self):
        p=self.skill(trace=stable_demo())['variants']['first'];self.run_adaptive(AdaptiveAX(p));self.assertEqual(a.repair_proposals(self.db,'demo'),[])
        f=AdaptiveAX(p);self.run_adaptive(f);proposal=a.repair_proposals(self.db,'demo')[0];self.assertEqual(proposal['observations'],2)
        result=a.promote(self.db,'demo',1,proposal['id']);self.assertEqual(result['revision'],2);self.assertFalse(result['approved']);self.assertEqual(result['variants']['first']['steps'][0]['target'],f.new)
    def test_failed_run_never_teaches_repair(self):
        p=self.skill(trace=stable_demo())['variants']['first'];f=AdaptiveAX(p);f.no_final=True
        with patch('learning.time.monotonic',side_effect=iter(range(0,100,10))),patch('learning.time.sleep'):
            with self.assertRaises(k.RuntimeErrorSafe):self.run_adaptive(f)
        self.assertEqual(self.db.execute('SELECT count(*) FROM instant_repair_evidence').fetchone()[0],0)
    def test_conflicting_repairs_not_promoted(self):
        p=self.skill(trace=stable_demo())['variants']['first']
        for i in range(3):
            f=AdaptiveAX(p)
            if i==2:f.new={**f.new,'fingerprint':target('different')['fingerprint']}
            self.run_adaptive(f)
        self.assertEqual(a.repair_proposals(self.db,'demo'),[])
    def refs(self):
        self.skill('one');t=demo('B',False);t['scope']=l.scope('finder');self.skill('two',t)
        return [{'name':name,'variant':'first','revision':1} for name in ('one','two')]
    def test_chain_cross_app(self):
        refs=self.refs();a.save_chain(self.db,'combined',refs)
        fakes={s['name']:FakeAX(l.describe(l.get(self.db,s['name']))['variants']['first']) for s in refs};focus=[]
        def adapter(op,s,p):
            if op=='learning-focus':focus.append(s['app']);return {'focused':True}
            return fakes['one' if s['app']=='safari' else 'two'](op,s,p)
        out=a.execute_chain(self.db,self.home,'combined',1,{'1':{},'2':{}},adapter=adapter);self.assertEqual(out['completed'],2);self.assertEqual(focus,['safari','finder']);self.assertEqual(out['externalModelCalls'],0)
    def test_chain_stale_revision_no_effect(self):
        a.save_chain(self.db,'combined',self.refs());l.save(self.db,'one','first',demo('C',False),replace_revision=1);calls=[]
        with self.assertRaises(k.RuntimeErrorSafe):a.execute_chain(self.db,self.home,'combined',1,{'1':{},'2':{}},adapter=lambda *args:calls.append(args))
        self.assertEqual(calls,[]);self.assertFalse(a.show_chain(self.db,'combined')['current'])
    def test_chain_validates_all_parameters_before_effect(self):
        a.save_chain(self.db,'combined',self.refs());calls=[]
        with self.assertRaises(k.RuntimeErrorSafe):a.execute_chain(self.db,self.home,'combined',1,{'1':{},'2':{'unexpected':'x'}},adapter=lambda *args:calls.append(args))
        self.assertEqual(calls,[])
    def test_chain_stops_on_first_failure(self):
        a.save_chain(self.db,'combined',self.refs());calls=[]
        def adapter(op,s,p):
            calls.append(s['app']);return {'focused':False}
        with self.assertRaises(k.RuntimeErrorSafe):a.execute_chain(self.db,self.home,'combined',1,{'1':{},'2':{}},adapter=adapter)
        self.assertEqual(calls,['safari']);self.assertEqual(self.db.execute('SELECT state FROM instant_chain_runs').fetchone()[0],'uncertain')
    def test_chain_locked_until_done(self):
        a.save_chain(self.db,'combined',self.refs())
        with k.gui_lock(self.home):
            with self.assertRaises(k.RuntimeErrorSafe):a.execute_chain(self.db,self.home,'combined',1,{'1':{},'2':{}})
    def test_patterns_only_verified_sequences(self):
        refs=self.refs();now=time.time()-100
        for j,r in enumerate(refs*2):
            self.db.execute('INSERT INTO instant_runs(name,revision,variant,state,created,updated) VALUES(?,?,?,?,?,?)',(r['name'],r['revision'],r['variant'],'marker_verified',now+j*10,now+j*10+1))
        s=a.suggestions(self.db);self.assertEqual(len(s),1);self.assertEqual(s[0]['segments'],refs);self.assertEqual(s[0]['observations'],2)
        a.dismiss(self.db,s[0]['id']);self.assertEqual(a.suggestions(self.db),[])
    def test_patterns_never_approve_or_schedule(self):
        self.refs();self.assertEqual(a.suggestions(self.db),[]);self.assertEqual(self.db.execute('SELECT count(*) FROM schedules').fetchone()[0],0)
    def test_notification_opt_in_and_dedup(self):
        refs=self.refs();now=time.time()-100
        for j,r in enumerate(refs*2):
            self.db.execute('INSERT INTO instant_runs(name,revision,variant,state,created,updated) VALUES(?,?,?,?,?,?)',(r['name'],r['revision'],r['variant'],'marker_verified',now+j*10,now+j*10+1))
        calls=[];notify=lambda:(calls.append(True) or True)
        self.assertEqual(a.notify_suggestions(self.db,notify),0)
        k.set_setting(self.db,'instant_notifications',True);self.assertEqual(a.notify_suggestions(self.db,notify),1)
        k.set_setting(self.db,'instant_last_notification',0);self.assertEqual(a.notify_suggestions(self.db,notify),0);self.assertEqual(len(calls),1)
    def test_pause_suppresses_notifications(self):
        k.set_setting(self.db,'instant_notifications',True);k.set_setting(self.db,'paused',True)
        self.assertEqual(a.notify_suggestions(self.db,lambda:self.fail('notification while paused')),0)
    def test_alias_local_and_stale(self):
        self.skill();a.bind(self.db,'demo',1,'проверь обновления');r=autonomy.chat(self.db,'Кельвин, проверь обновления!');self.assertEqual(r['route'],'needs_confirmation');self.assertFalse(r['executed'])
        l.save(self.db,'demo','first',demo('B',False),replace_revision=1);r=autonomy.chat(self.db,'проверь обновления');self.assertEqual(r['route'],'local');self.assertFalse(r['executed'])
    def test_alias_cannot_shadow_known_command(self):
        self.skill()
        with self.assertRaises(k.RuntimeErrorSafe):a.bind(self.db,'demo',1,'проверь macbook')
    def test_advice_only_aggregate(self):
        self.skill('private-client');import intelligence as i;i.configure(self.db,['openai=example'],'manual');requests=[]
        def ask(p,m,text):requests.append(text);return '{"steps":[["status",[]]]}'
        result=a.advice(self.db,'private-client',True,ask);self.assertFalse(result['executed']);self.assertNotIn('steps',result);self.assertNotIn('private-client',requests[0]);self.assertNotIn('example.org',requests[0])
    def test_advice_no_external_without_permission(self):
        self.skill();import intelligence as i;i.configure(self.db,['openai=example'],'manual');calls=[]
        r=a.advice(self.db,'demo',False,lambda *args:calls.append(args));self.assertFalse(r['executed']);self.assertEqual(calls,[])
    def test_migration_preserves_existing_revision(self):
        self.skill();self.db.execute('DELETE FROM instant_versions');self.db.execute('DELETE FROM instant_counters');l.init(self.db);self.assertEqual(l.get(self.db,'demo')['approved'],1);self.assertEqual(self.db.execute('SELECT revision FROM instant_versions').fetchone()[0],1)
    def test_analytics_no_runs_not_false_success(self):
        self.skill();self.assertIsNone(a.analytics(self.db)[0]['verifiedRate']);self.assertEqual(a.analytics(self.db)[0]['attempts'],0)

if __name__=='__main__':unittest.main()
