import copy, io, json, os, pathlib, tempfile, time, unittest
from unittest.mock import patch
import manage as m
import team as t

class API:
    def __init__(self):
        self.calls=[]; self.token='omb_sess_'+'x'*43; self.expire=False; self.admin=True; self.available=True; self.fail=None
        self.bot={'id':'dev','name':'Developer','modelSelection':{'instanceId':'claude','model':'opus'},'approvalMode':'ask','computer':'off','tasks':[{'threadId':'dev-thread','modelSelection':{'instanceId':'claude','model':'opus'}}]}
        self.manager={'id':'manager','name':'Kelvin','chiefOfStaff':True,'tasks':[{'threadId':'manager-thread'}]}
        self.group={'id':'room','name':'Team','memberIds':['dev'],'threadId':'room-thread','defaultResponder':{'kind':'mentions'}}
    def request(self,port,path,method='GET',body=None,token=None,timeout=60):
        self.calls.append((method,path,copy.deepcopy(body),token))
        if token!=self.token: raise t.SafeError('unauthorized')
        if path==self.fail: raise t.SafeError('upstream error')
        if path=='/api/auth/session': return {'kind':'session','id':'owner','scopes':['admin','client'] if self.admin else ['client'],'expiresAt':(time.time()+(-1 if self.expire else 1000))*1000}
        if path=='/api/instances': return {'instances':[{'instanceId':'claude','driverKind':'claudeAgent','snapshot':{'state':'available' if self.available else 'unavailable','authenticated':True},'models':{'default':'opus','options':[{'id':'opus'},{'id':'sonnet'}]}},{'instanceId':'gemini','snapshot':{'state':'available','authenticated':True},'models':{'default':'pro','options':[]}}]}
        if path=='/api/bots?messages=0': return {'bots':[self.bot,self.manager], 'groups':[self.group]}
        if path=='/api/bots/dev?messages=0': return {'bot':self.bot}
        if path=='/api/bots/manager?messages=0': return {'bot':self.manager}
        if path=='/api/bots' and method=='POST': return {'bot':{'id':'new','name':body['name'],'modelSelection':body['modelSelection']}}
        if path=='/api/bots/manager' and method=='PATCH': return {'bot':dict(self.manager,**body)}
        if path=='/api/bots/dev' and method=='PATCH': return {'bot':dict(self.bot,**body)}
        if path=='/api/groups' and method=='POST': return {'group':dict(self.group,**body)}
        if path=='/api/threads/dev-thread/messages?limit=50': return {'messages':[{'card':{'requestId':'req1'}}]}
        if path.startswith('/api/instances/') and '/auth/' in path: return {'auth':{'phase':'waiting','flowId':'f','authorizationUrl':'https://example.com','private':'secret'},'ok':True}
        if path.startswith('/api/bots/dev/') or path.startswith('/api/groups/room/') or path.startswith('/api/threads/') or path=='/api/groups/room': return {'ok':True,'threadId':'dev-thread'}
        raise AssertionError((method,path,body))
    def writes(self): return [x for x in self.calls if x[0]!='GET']

class Management(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup); self.home=pathlib.Path(self.temp.name)
        self.api=API(); t.atomic_json(self.home/'owner-session.json',{'token':self.api.token,'sessionId':'owner'})
        self.health=patch.object(t,'health',return_value={'port':12345}); self.health.start(); self.addCleanup(self.health.stop)
        self.transport=patch.object(t,'call',side_effect=self.api.request); self.transport.start(); self.addCleanup(self.transport.stop)
        self.o=m.Owner(self.home)
    def test_session_is_owner(self): self.assertTrue(all(x[3]==self.api.token for x in self.api.calls))
    def test_expired(self):
        self.api.expire=True
        with self.assertRaises(t.SafeError): m.Owner(self.home)
    def test_client_denied(self):
        self.api.admin=False
        with self.assertRaises(t.SafeError): m.Owner(self.home)
    def test_wrong_session(self):
        t.atomic_json(self.home/'owner-session.json',{'token':self.api.token,'sessionId':'wrong'})
        with self.assertRaises(t.SafeError): m.Owner(self.home)
    def test_unsafe_file(self):
        (self.home/'owner-session.json').chmod(0o644)
        with self.assertRaises(t.SafeError): m.Owner(self.home)
    def test_models(self): self.assertEqual(self.o.models()[1]['instanceId'],'gemini')
    def test_create(self):
        out=self.o.create('Research','Market','gemini','pro','Public research'); self.assertEqual(out['bot']['id'],'new')
        body=self.api.writes()[0][2]; self.assertEqual(body['modelSelection'],{'instanceId':'gemini','model':'pro'}); self.assertEqual(body['settings']['approvalMode'],'ask'); self.assertEqual(body['settings']['computer'],'off'); self.assertFalse(body['useDefaults']); self.assertTrue(body['requireAvailableModel'])
    def test_missing_model(self):
        with self.assertRaises(t.SafeError): self.o.create('Research','Market','claude','wrong','Research')
        self.assertFalse(self.api.writes())
    def test_no_fallback(self):
        self.api.available=False
        with self.assertRaises(t.SafeError): self.o.create('Research','Market','claude','opus','Research')
        self.assertFalse(self.api.writes())
    def test_no_duplicate(self):
        with self.assertRaises(t.SafeError): self.o.create('developer','Market','gemini','pro','Research')
        self.assertFalse(self.api.writes())
    def test_manager_reserved(self):
        with self.assertRaises(t.SafeError): self.o.create('Kelvin','Manager','claude','opus','Manage')
    def test_manager_no_replace(self):
        with self.assertRaises(t.SafeError): self.o.create('Kelvin','Manager','claude','opus','Manage',True)
        self.assertFalse(self.api.writes())
    def test_manager_create(self):
        self.api.manager={}
        self.o.create('Kelvin','Manager','claude','opus','Manage',True)
        self.assertEqual(self.api.writes()[0][2]['settings']['toolScope'],{'allow':[]})
    def test_manager_bind(self):
        with patch.object(t,'bind',return_value={'state':'bound'}) as bind:
            self.o.bind_manager('manager','manager-thread'); bind.assert_called_once_with(self.home,'manager','manager-thread')
    def test_manager_send_denied(self):
        with self.assertRaises(t.SafeError): self.o.send('manager','manager-thread','a'*32,'hi')
        self.assertFalse(self.api.writes())
    def test_model_switch(self):
        self.o.set_model('dev','claude','sonnet'); self.assertEqual(self.api.writes()[0][2]['modelSelection']['model'],'sonnet')
    def test_busy_model_switch(self):
        self.api.bot['busy']=True
        with self.assertRaises(t.SafeError): self.o.set_model('dev','claude','sonnet')
    def test_profile(self): self.o.profile('dev','Engineering','Review code'); self.assertEqual(self.api.writes()[0][2],{'title':'Engineering','soul':'Review code'})
    def test_archive(self): self.o.archive('dev',True); self.assertEqual(self.api.writes()[0][2],{'hidden':True})
    def test_skill_disabled_install(self): self.o.skill_install('dev','code-review','Review','---\nname: code-review\n---'); self.assertFalse(self.api.writes()[0][2]['enabled'])
    def test_skill_toggle(self): self.o.skill_toggle('dev','code-review',True); self.assertEqual(self.api.writes()[0][2],{'enabled':True})
    def test_invalid_skill(self):
        with self.assertRaises(t.SafeError): self.o.skill_toggle('dev','../oops',True)
    def test_memory_hash(self): self.o.memory_write('dev','MEMORY.md','a'*64,'notes'); self.assertEqual(self.api.writes()[0][2]['expectedHash'],'a'*64)
    def test_memory_traversal(self):
        with self.assertRaises(t.SafeError): self.o.memory('dev','../../secret')
    def test_thread_creation(self): self.o.new_thread('dev','Review'); self.assertEqual(self.api.writes()[0][2]['approvalMode'],'ask')
    def test_thread_ownership(self):
        with self.assertRaises(t.SafeError): self.o.send('dev','wrong','a'*32,'hi')
        self.assertFalse(self.api.writes())
    def test_thread_model_drift(self):
        self.api.bot['tasks'][0]['modelSelection']['model']='other'
        with self.assertRaises(t.SafeError): self.o.send('dev','dev-thread','a'*32,'hi')
    def test_send(self): self.o.send('dev','dev-thread','a'*32,'hello'); self.assertEqual(self.api.writes()[0][2]['sendId'],'a'*32)
    def test_send_no_retry(self):
        self.api.fail='/api/bots/dev/messages'
        with self.assertRaises(t.SafeError): self.o.send('dev','dev-thread','a'*32,'hello')
        self.assertEqual(len(self.api.writes()),1)
    def test_create_room(self): self.o.room_create('Team',['dev']); self.assertEqual(self.api.writes()[0][2]['setup']['defaultResponder'],{'kind':'mentions'})
    def test_group_mention(self): self.o.room_send('room','room-thread','a'*32,['dev'],'review'); self.assertEqual(self.api.writes()[0][2]['mentions'],['dev'])
    def test_group_outsider(self):
        with self.assertRaises(t.SafeError): self.o.room_send('room','room-thread','a'*32,['manager'],'review')
        self.assertFalse(self.api.writes())
    def test_group_manager_denied(self):
        with self.assertRaises(t.SafeError): self.o.room_create('Team',['manager'])
    def test_group_members(self): self.o.room_members('room',['dev']); self.assertEqual(self.api.writes()[0][2]['memberIds'],['dev'])
    def test_group_history(self): self.o.history('room-thread',group='room'); self.assertIn('/api/threads/room-thread/messages?limit=50',[x[1] for x in self.api.calls])
    def test_stop(self): self.o.stop('bots','dev','dev-thread','turn1'); self.assertEqual(self.api.writes()[0][2],{'threadId':'dev-thread','turnId':'turn1'})
    def test_room_stop(self): self.o.stop('groups','room','room-thread'); self.assertIn('stopId',self.api.writes()[0][2])
    def test_auth_safe_output(self): self.assertNotIn('private',self.o.auth('claude','start')['auth'])
    def test_auth_cancel(self): self.o.auth('claude','cancel','f'); self.assertEqual(self.api.writes()[0][2],{'flowId':'f'})
    def test_response(self): self.o.respond('dev-thread','req1','deny'); self.assertEqual(self.api.writes()[0][2],{'requestId':'req1','behavior':'deny'})
    def test_unseen_response(self):
        with self.assertRaises(t.SafeError): self.o.respond('dev-thread','wrong','allow')
        self.assertFalse(self.api.writes())
    def test_confirm_required(self):
        with patch('sys.stderr',new=io.StringIO()),self.assertRaises(SystemExit): m.parser().parse_args(['archive','dev'])
    def test_proposal(self):
        p={'name':'Instagram','title':'SMM','instanceId':'claude','model':'opus','instructions':'Draft content'}
        self.assertEqual(m.parse_proposal(json.dumps(p)),p)
        with self.assertRaises(t.SafeError): m.parse_proposal(json.dumps(dict(p,approvalMode='full')))
    def test_thread_model_reconcile(self):
        self.o.thread_model('dev','dev-thread','claude','opus'); self.assertTrue(self.api.writes()[0][2]['resetApprovalToAsk'])
    def test_wrong_thread_model(self):
        with self.assertRaises(t.SafeError): self.o.thread_model('dev','dev-thread','gemini','pro')
        self.assertFalse(self.api.writes())
    def test_ids(self):
        for x in [['a','a'],['../x'],[]]:
            with self.assertRaises(t.SafeError): m.ids(x)

if __name__=='__main__': unittest.main()
