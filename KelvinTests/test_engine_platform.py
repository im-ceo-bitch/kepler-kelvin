"""Stage 03 source contracts (not a Rust compiler or native test)."""
from pathlib import Path
import unittest,re,json
R=Path(__file__).resolve().parents[1]
rust=(R/'Kelvin/EngineRust/src/runtime.rs').read_text()
bridge=(R/'Kelvin/Mac/KelvinMacApp.swift').read_text()
server=(R/'backend/src/workspace-engine.mjs').read_text()
class EnginePlatform(unittest.TestCase):
 def test_routing_and_provider_boundaries(self):
  for token in ['features.shell_tool=false','--sandbox","read-only','--ignore-user-config','--strict-mcp-config','--tools","","--disallowedTools','--no-session-persistence','authMethod','chatgpt','env_clear()','No automatic retry'.lower()]:
   self.assertIn(token.lower(),rust.lower())
  for bad in ['danger-full-access','bypassPermissions','dangerously-skip-permissions','OPENAI_API_KEY','ANTHROPIC_API_KEY','/bin/sh']:
   self.assertNotIn(bad,rust)
  self.assertIn('if !provider.ready(&path,dir){continue;}',rust)
  self.assertIn('return match response',rust)
 def test_receipts_and_admission(self):
  for token in ['lock.try_lock_exclusive','store.saved_receipt','store.interrupt_remote','store.claim_exact','store.finish']:
   self.assertIn(token,rust)
  for token in ['KELVIN_ENGINE_V1','engine_receipt IS NULL','lease_digest=?','<2 RETURNING','engine_outcome=\'uncertain\'']:
   self.assertIn(token,server)
  for token in ['device/engine/claim','device/engine/complete','MacWorkspaceKeychain.save(Data(lease.utf8)','allowEngine','0..<2','InputStream' if False else 'JSONEncoder().encode(claim)','p.standardInput=input']:
   self.assertIn(token,bridge)
  self.assertIn('p.arguments=["--db",root.appendingPathComponent("queue.sqlite").path,"remote-task"]',bridge)
 def test_exact_tool_registry(self):
  remote=set(re.findall(r"'([a-z]+\.[a-z]+)'",server.split('export const engineTools',1)[1].split(';',1)[0]))
  local=set(re.findall(r'"([a-z]+\.[a-z]+)"',rust.split("pub fn tools()",1)[1].split('fn native_helper',1)[0]))
  self.assertEqual(remote,local)
  self.assertEqual(len(remote),9)
 def test_migration_no_legacy_retarget(self):
  migration=(R/'backend/migrations/0011_kelvin_engine_execution.sql').read_text()
  self.assertIn("DEFAULT 'held'",migration)
  self.assertNotIn('DROP TABLE',migration)
  self.assertNotIn('UPDATE kelvin_workstation_tasks',migration)
if __name__=='__main__':unittest.main()
