"""Stage 01 source contracts and real SQLite/schema / review plist fixtures.
These are not a native Rust or macOS build or live gateway checks.
"""
from pathlib import Path
import importlib.util
import os
import plistlib
import re
import sqlite3
import tempfile
import unittest
from unittest.mock import patch
R=Path(__file__).resolve().parents[1]
S=R/'Kelvin/EngineRust/src/scheduler.rs'
M=R/'Kelvin/Mac/KelvinMacApp.swift'
CLI=R/'Kelvin/EngineRust/src/main.rs'
spec=importlib.util.spec_from_file_location('prep',R/'Kelvin/EngineRust/scripts/prepare-review-worker.py')
P=importlib.util.module_from_spec(spec)
spec.loader.exec_module(P)
class StageOne(unittest.TestCase):
    def test_scheduler_schema_enforces_one_unfinished_occurrence(self):
        sql=re.search(r'tx\.execute_batch\("(\s*CREATE TABLE schedules .*?)"\)\?',S.read_text(),re.S).group(1)
        with sqlite3.connect(':memory:') as db:
            db.execute('PRAGMA foreign_keys=ON')
            db.executescript(sql)
            db.execute("INSERT INTO schedules VALUES ('health','system.health',60000,0,1)")
            db.execute("INSERT INTO occurrences(id,schedule_id,due_ms,state) VALUES('first','health',0,'pending')")
            with self.assertRaises(sqlite3.IntegrityError):
                db.execute("INSERT INTO occurrences(id,schedule_id,due_ms,state) VALUES('second','health',1,'pending')")
            db.execute("UPDATE occurrences SET state='terminal',outcome='uncertain',receipt_id='r' WHERE id='first'")
            db.execute("INSERT INTO occurrences(id,schedule_id,due_ms,state) VALUES('second','health',1,'pending')")
            with self.assertRaises(sqlite3.IntegrityError):
                db.execute("INSERT INTO occurrences(id,schedule_id,due_ms,state) VALUES('repeat','health',0,'terminal')")
    def test_scheduler_existing_runtime_id_and_allowlist(self):
        s=S.read_text(); c=CLI.read_text()
        self.assertIn('id:o.id.clone(),mode:"tool".into(),text:o.tool.clone(),may_execute:true',c)
        self.assertIn('schedule-engine.sqlite',c)
        self.assertIn('retry_after_ms',s)
        self.assertIn('FileExt::try_lock_exclusive',s)
        self.assertNotIn('provider.status',s)
        self.assertNotIn('Command::new',s)
    def test_distinct_foreground_and_background(self):
        m=M.read_text()
        self.assertEqual(m.count('@main struct KelvinMacEntrypoint'),1)
        self.assertIn('KelvinMacApp.main()',m)
        self.assertIn('backgroundReview:Bool = false',m)
        self.assertIn('MacWorkspaceModel(backgroundReview:true)',m)
        self.assertIn('LOCK_EX | LOCK_NB',m)
        self.assertIn('O_NOFOLLOW | O_CLOEXEC',m)
        heart=m.index('api.post("device/heartbeat"')
        self.assertGreater(heart,m.index('guard executionLock != nil else { return }',m.index('private func tick()')))
        self.assertIn('await model.finishBackgroundReview()',m)
        self.assertIn('engineSlots.isEmpty',m)
        self.assertIn('Engine/1.0.0/bin/kelvin-engine',m)
        self.assertEqual(m.count('Engine/0.3.0/state/'),3)  # bridge, ACK, local operator review all preserve same state
        self.assertIn('appendingPathComponent(deviceID).appendingPathComponent("operator")',m)
    def fixture(self,root):
        app=root/'KelvinMac.app'
        (app/'Contents/MacOS').mkdir(parents=True)
        b=app/'Contents/MacOS/KelvinMac';b.write_text('fixture');b.chmod(0o700)
        (app/'Contents/Info.plist').write_bytes(plistlib.dumps({
            'CFBundleIdentifier':'com.kelvin.ac.mac','CFBundleExecutable':'KelvinMac'}))
        return app
    def test_generator_is_review_only_and_never_launches(self):
        with tempfile.TemporaryDirectory() as t:
            root=Path(t); app=self.fixture(root); output=root/'review.plist'
            with patch.object(P.sys,'platform','darwin'),patch.object(P.subprocess,'run') as run:
                proposed=P.prepare(app,output)
                self.assertEqual(run.call_count,1)
                self.assertEqual(run.call_args.args[0][:3],['/usr/bin/codesign','--verify','--strict'])
                self.assertEqual(plistlib.loads(output.read_bytes()),proposed)
                self.assertEqual(proposed['ProgramArguments'][-1],'--kelvin-background-review')
                self.assertEqual(proposed['Label'],'ac.kelvin.background.review')
                self.assertEqual(output.stat().st_mode & 0o777,0o600)
                with self.assertRaises(FileExistsError):
                    P.prepare(app,output)
    def test_generator_refuses_registered_locations(self):
        with tempfile.TemporaryDirectory() as t:
            root=Path(t); app=self.fixture(root); blocked=root/'LaunchAgents';blocked.mkdir()
            with patch.object(P.sys,'platform','darwin'),patch.object(P.subprocess,'run'):
                with self.assertRaises(ValueError):
                    P.prepare(app,blocked/'bad.plist')
                self.assertFalse((blocked/'bad.plist').exists())
if __name__=='__main__': unittest.main()
