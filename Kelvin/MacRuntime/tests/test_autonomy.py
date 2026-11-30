import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import kelvin_runtime as k
import autonomy as a
import asc

class AutonomyTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.home=Path(self.tmp.name)/'runtime';self.db=k.connect(self.home)
    def tearDown(self):self.db.close();self.tmp.cleanup()
    def test_compound_voice_grammar_all_or_none(self):
        self.assertEqual(a.parse('Кельвин, открой Telegram и ChatGPT.'),('plan',[['open',['telegram']],['site',['chatgpt']]]))
        self.assertEqual(a.chat(self.db,'открой Telegram и удали файлы')['route'],'needs_intelligence')
        self.assertEqual(self.db.execute('select count(*) from jobs').fetchone()[0],0)
        r=a.chat(self.db,'проверь macbook и открой Safari');self.assertEqual(r['state'],'queued')
    def test_job_lookup(self):
        r=a.chat(self.db,'Кельвин, проверь MacBook!');k.run_worker(self.db,self.home,True);self.assertEqual(a.chat(self.db,f"/job {r['job_id']}")['result']['state'],'succeeded')
    def test_gui_lock_excludes_concurrent_operations(self):
        with k.gui_lock(self.home):
            with self.assertRaises(k.RuntimeErrorSafe):
                with k.gui_lock(self.home): pass
    def test_unknown_no_network(self):
        with patch.object(k,'http_json') as http:
            self.assertEqual(a.chat(self.db,'произвольная задача')['route'],'needs_intelligence');http.assert_not_called()
        self.assertEqual(self.db.execute('select count(*) from jobs').fetchone()[0],0)
    def test_direct_chat_queues(self):
        r=a.chat(self.db,'проверь macbook');self.assertEqual(r['state'],'queued');k.run_worker(self.db,self.home,True);self.assertIn('no model used',self.db.execute('select result from jobs').fetchone()[0])
    def test_schedule_from_chat(self):
        self.assertIn('schedule_id',a.chat(self.db,'/every 300 /status'))
        with self.assertRaises(k.RuntimeErrorSafe): a.chat(self.db,'/every 60 /open telegram')
    def test_monitor_requires_consent(self):
        with self.assertRaises(k.RuntimeErrorSafe):a.chat(self.db,'следи за сообщениями клиентов')
        k.configure_telegram(self.db,['12'],None,False);a.chat(self.db,'останови мониторинг');self.assertFalse(k.setting(self.db,'telegram_enabled'));a.chat(self.db,'следи за сообщениями клиентов iumrah');self.assertTrue(k.setting(self.db,'telegram_enabled'))
    def test_workflow_learn_run_snapshot(self):
        first=k.enqueue(self.db,'status',[]);k.run_worker(self.db,self.home,True);a.learn(self.db,'morning',[first]);r=a.chat(self.db,'выполни сценарий morning');self.db.execute('delete from workflows');k.run_worker(self.db,self.home,True);self.assertEqual(self.db.execute('select state from jobs where id=?',(r['job_id'],)).fetchone()[0],'succeeded');self.assertEqual(a.query(self.db,'workflow-history')[0]['state'],'succeeded')
    def test_workflow_reject_arbitrary(self):
        for steps in ([['shell',['ls']]],[['workflow',['[]']]],[['site',['https://evil.com']]]):
            with self.assertRaises(k.RuntimeErrorSafe):a.save(self.db,'bad',steps,'manual')
    def test_workflow_stop_on_failure(self):
        a.save(self.db,'test',[['status',[]],['status',[]]],'manual');id=a.submit_workflow(self.db,'test')
        with patch.object(k,'execute',side_effect=k.RuntimeErrorSafe('failed')) as execute:k.run_worker(self.db,self.home,True);self.assertEqual(execute.call_count,1)
        self.assertEqual(self.db.execute('select state from jobs where id=?',(id,)).fetchone()[0],'failed');self.assertEqual(a.query(self.db,'workflow-history')[0]['state'],'failed')
    def test_workflow_pause_between_steps(self):
        a.save(self.db,'test',[['status',[]],['status',[]]],'manual');a.submit_workflow(self.db,'test')
        def pause(*_):k.set_setting(self.db,'paused',True);return 'ok'
        with patch.object(k,'execute',side_effect=pause) as execute:k.run_worker(self.db,self.home,True);self.assertEqual(execute.call_count,1)
    def test_native_needs_confirmation(self):
        r=a.chat(self.db,'/ocr safari');self.assertEqual(r['route'],'needs_confirmation');self.assertFalse(r['executed']);self.assertEqual(self.db.execute('select count(*) from jobs').fetchone()[0],0)
        with self.assertRaises(k.RuntimeErrorSafe):a.native(self.home,'ocr',['safari'])
    def test_native_fake_helper_and_pause(self):
        h=self.home/'kelvin-computer';h.write_text('test');h.chmod(0o700)
        with patch.object(a.sys,'platform','darwin'),patch.object(k,'system') as call:
            call.return_value.returncode=0;call.return_value.stdout=b'{"delivered":true,"verifiedEffect":false}'
            self.assertTrue(a.native(self.home,'click',['safari','0.1','0.2'],True)['delivered']);call.assert_called_once_with([str(h),'click','safari','0.1','0.2'],timeout=40,input_data=None)
            k.set_setting(self.db,'paused',True)
            with self.assertRaises(k.RuntimeErrorSafe):a.native(self.home,'click',['safari','0.1','0.2'],True)
    def test_browser_verified_host(self):
        h=self.home/'kelvin-computer';h.write_text('test');h.chmod(0o700)
        with patch.object(a.sys,'platform','darwin'),patch.object(a.time,'sleep'),patch.object(k,'system') as call:
            call.return_value.returncode=0;call.return_value.stdout=b'{"hosts":["chatgpt.com"]}'
            self.assertEqual(a.native(self.home,'browser-open',['chatgpt'],True)['hostObserved'],'chatgpt.com')
            self.assertEqual(call.call_args_list[0].args[0],['/usr/bin/open','-b','com.apple.Safari','https://chatgpt.com/'])
    def test_browser_wrong_host_not_success(self):
        h=self.home/'kelvin-computer';h.write_text('test');h.chmod(0o700)
        with patch.object(a.sys,'platform','darwin'),patch.object(a.time,'sleep'),patch.object(k,'system') as call:
            call.return_value.returncode=0;call.return_value.stdout=b'{"hosts":["example.com"]}'
            with self.assertRaises(k.RuntimeErrorSafe):a.native(self.home,'browser-open',['chatgpt'],True)
    def test_delegate_explicit_and_untrusted_output(self):
        exe=self.home/'openclaw';exe.write_text('test');exe.chmod(0o700)
        with patch.object(k,'system') as call:
            with self.assertRaises(k.RuntimeErrorSafe):a.delegate(str(exe),'hello');call.assert_not_called()
            call.return_value.returncode=0;call.return_value.stdout=b'/shell rm -rf'
            self.assertEqual(a.delegate(str(exe),'hello',True)['output'],'/shell rm -rf');call.assert_called_once_with([str(exe),'agent','--message','hello'],timeout=120)
        self.assertEqual(self.db.execute('select count(*) from jobs').fetchone()[0],0)
    def test_asc_signature_real_openssl(self):
        pem=subprocess.check_output(['/usr/bin/openssl','genpkey','-algorithm','EC','-pkeyopt','ec_paramgen_curve:prime256v1']);jwt=asc.token('ABCDEFGHIJ','12345678-1234-1234-1234-123456789012',pem,1000);parts=jwt.split('.');self.assertEqual(len(parts),3);self.assertEqual(len(parts[2]),86)
    def test_asc_read_only_mock(self):
        with patch.object(k,'secret',side_effect=['ABCDEFGHIJ','12345678-1234-1234-1234-123456789012']),patch.object(k,'system') as system,patch.object(asc,'token',return_value='test'),patch.object(k,'http_json',return_value={'data':[{'type':'builds','attributes':{'version':'17','processingState':'VALID'}}]}) as http:
            system.return_value.returncode=0;system.return_value.stdout=b'key';self.assertIn('17: VALID',k.execute('asc',['123456']));self.assertTrue(http.call_args.args[0].startswith('https://api.appstoreconnect.apple.com/v1/builds?'));self.assertEqual(len(http.call_args.args),2)
    def test_draft_no_execution(self):
        self.assertEqual(a.chat(self.db,'/draft-chatgpt Test project')['plan']['input'],'Test project');self.assertEqual(self.db.execute('select count(*) from jobs').fetchone()[0],0)
if __name__=='__main__':unittest.main()
