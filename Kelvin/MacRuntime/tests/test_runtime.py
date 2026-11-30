import contextlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import kelvin_runtime as k

class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.home=Path(self.tmp.name)/'runtime'; self.db=k.connect(self.home)
    def tearDown(self): self.db.close(); self.tmp.cleanup()
    def test_explicit_commands(self):
        self.assertEqual(k.parse_command('Открой Telegram'),('open',['telegram']))
        self.assertEqual(k.parse_command('открой ChatGPT'),('site',['chatgpt']))
        self.assertEqual(k.parse_command('/github owner/repo '+'a'*40),('github',['owner/repo','a'*40]))
    def test_reject_unknown_and_injection(self):
        for s in ('открой Telegram и удали файлы','/open telegram;ls','/site https://evil.com','/github ../repo '+'a'*40,'/status extra','/shell ls','/github owner/repo invalid','/cloudflare ../secret'):
            with self.subTest(s=s),self.assertRaises(k.RuntimeErrorSafe): k.parse_command(s)
    def test_queue_persists_and_recovery(self):
        a=k.enqueue(self.db,'status',[]); b=k.enqueue(self.db,'status',[])
        self.assertEqual(k.claim(self.db)['id'],a); self.db.close(); self.db=k.connect(self.home); k.recover(self.db)
        self.assertEqual(k.claim(self.db)['id'],b)
        self.assertEqual(self.db.execute('SELECT state FROM jobs WHERE id=?',(a,)).fetchone()[0],'interrupted')
    def test_worker_actual_status(self):
        a=k.enqueue(self.db,'status',[]); k.run_worker(self.db,self.home,once=True)
        row=self.db.execute('SELECT * FROM jobs WHERE id=?',(a,)).fetchone(); self.assertEqual(row['state'],'succeeded'); self.assertIn('no model used',row['result'])
    def test_pause(self):
        k.enqueue(self.db,'status',[]); k.set_setting(self.db,'paused',True); self.assertIsNone(k.claim(self.db))
        with self.assertRaises(k.RuntimeErrorSafe): k.enqueue(self.db,'status',[])
    def test_no_duplicate_worker(self):
        import fcntl,os
        with open(self.home/'worker.lock','w') as f:
            fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)
            with self.assertRaises(k.RuntimeErrorSafe): k.run_worker(self.db,self.home,True)
    def test_gui_fixed_commands(self):
        with patch.object(k.sys,'platform','darwin'),patch.object(k,'system') as call:
            call.return_value.returncode=0
            self.assertIn('not verified',k.execute('site',['chatgpt'])); call.assert_called_once_with(['/usr/bin/open','https://chatgpt.com/'])
    def test_github_read_only(self):
        sha='a'*40
        with patch.object(k,'secret',return_value='secret'),patch.object(k,'http_json',return_value={'workflow_runs':[{'id':12,'head_sha':sha,'status':'completed','conclusion':'failure'}]}) as http:
            self.assertIn('failure',k.execute('github',['owner/repo',sha])); self.assertIn('head_sha=',http.call_args.args[0]); self.assertEqual(len(http.call_args.args),2)
    def test_cloudflare_read_only(self):
        zone='a'*32
        with patch.object(k,'secret',return_value='secret'),patch.object(k,'http_json',return_value={'success':True,'result':{'id':zone,'status':'active'}}) as http:
            self.assertIn('active',k.execute('cloudflare',[zone])); self.assertEqual(http.call_args.args[0],'https://api.cloudflare.com/client/v4/zones/'+zone)
    def test_telegram_scope_dedup_no_text(self):
        k.configure_telegram(self.db,['12'], 'biz', True); config=k.setting(self.db,'telegram_config')
        def msg(i,chat=12,sender=12,connection='biz',text='Умра qancha? secret'):
            return {'update_id':i,'business_message':{'business_connection_id':connection,'chat':{'id':chat,'type':'private'},'from':{'id':sender},'text':text}}
        updates=[msg(10),msg(11,chat=99),msg(12,sender=44),msg(13,connection='other'),msg(14,text='hello')]
        k.consume_updates(self.db,updates,config); k.consume_updates(self.db,updates,config)
        rows=self.db.execute('SELECT * FROM telegram_events').fetchall(); self.assertEqual(len(rows),1); self.assertEqual(rows[0]['update_id'],10); self.assertEqual(k.setting(self.db,'telegram_offset'),15); self.assertNotIn('secret',str(dict(rows[0])))
    def test_telegram_disable_inflight(self):
        k.configure_telegram(self.db,['12'],None,False); config=k.setting(self.db,'telegram_config'); k.set_setting(self.db,'telegram_enabled',False)
        k.consume_updates(self.db,[{'update_id':1,'message':{'chat':{'id':12},'from':{'id':12},'text':'hi'}}],config)
        self.assertEqual(self.db.execute('SELECT count(*) FROM telegram_events').fetchone()[0],0)
    def test_telegram_invalid_scope(self):
        with self.assertRaises(k.RuntimeErrorSafe): k.configure_telegram(self.db,['*'],None,False)
    def test_telegram_poll_only_getupdates(self):
        k.configure_telegram(self.db,['12'],None,False)
        with patch.object(k,'secret',return_value='123:fake'),patch.object(k,'http_json',return_value={'ok':True,'result':[]}) as http:
            k.poll_telegram(self.db); self.assertTrue(http.call_args.args[0].endswith('/getUpdates')); self.assertEqual(json.loads(http.call_args.args[2])['allowed_updates'],['message'])
    def test_schedules_skip_missed_and_duplicate(self):
        import time
        sid=k.add_schedule(self.db,'status',[],60); now=time.time()+300
        k.dispatch_schedules(self.db,now); k.dispatch_schedules(self.db,now+300)
        self.assertEqual(self.db.execute('SELECT count(*) FROM jobs').fetchone()[0],1)
        self.assertEqual(self.db.execute('SELECT next_due FROM schedules WHERE id=?',(sid,)).fetchone()[0],now+360)
        with self.assertRaises(k.RuntimeErrorSafe): k.add_schedule(self.db,'open',['telegram'],60)
    def test_all_business_requires_connection(self):
        with self.assertRaises(k.RuntimeErrorSafe): k.configure_telegram(self.db,[],None,False,True)
        k.configure_telegram(self.db,[],'biz',False,True); config=k.setting(self.db,'telegram_config')
        def msg(i,connection): return {'update_id':i,'business_message':{'business_connection_id':connection,'chat':{'id':15,'type':'private'},'from':{'id':15},'text':'hi'}}
        k.consume_updates(self.db,[msg(1,'biz'),msg(2,'other')],config)
        self.assertEqual(self.db.execute('SELECT count(*) FROM telegram_events').fetchone()[0],1)
    def test_private_db(self):
        self.assertEqual((self.home/'runtime.sqlite3').stat().st_mode&0o077,0)
        self.home.chmod(0o755)
        with self.assertRaises(k.RuntimeErrorSafe): k.connect(self.home)
    def test_failed_execution_is_not_success(self):
        a=k.enqueue(self.db,'open',['telegram'])
        with patch.object(k,'execute',side_effect=k.RuntimeErrorSafe('unavailable')): k.run_worker(self.db,self.home,True)
        self.assertEqual(self.db.execute('SELECT state FROM jobs WHERE id=?',(a,)).fetchone()[0],'failed')

if __name__=='__main__': unittest.main()
