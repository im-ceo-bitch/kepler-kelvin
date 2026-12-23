"""Cross-language source contracts. Not a substitute for compiling and running on Mac."""
from pathlib import Path
import unittest,re
ROOT=Path(__file__).resolve().parents[1]
def read(p):return (ROOT/p).read_text()
class ParityContracts(unittest.TestCase):
 def test_route_catalog_contract(self):
  server=read('backend/src/workspace-parity.mjs')
  rust=read('Kelvin/EngineRust/src/parity.rs')
  swift=read('Kelvin/Shared/KelvinWorkspace.swift')
  def quoted(s):return set(re.findall(r"""['"]([a-z][a-z0-9.-]*)['"]""",s))
  self.assertEqual(quoted(server.split('export const agents =',1)[1].split(';')[0]),
                   quoted(rust.split('pub const AGENTS:',1)[1].split(';')[0]))
  self.assertEqual(quoted(rust.split('pub const AGENTS:',1)[1].split(';')[0]),
                   quoted(swift.split('static let agents=',1)[1].split('\n')[0]))
  self.assertEqual(quoted(rust.split('pub const PREFERENCES:',1)[1].split(';')[0]),
                   quoted(swift.split('static let providers=',1)[1].split('\n')[0]))
  self.assertEqual(quoted(server.split('const projectTools =',1)[1].split(';')[0]),
                   quoted(rust.split('pub const PROJECT_TOOLS:',1)[1].split(';')[0]))
 def test_protocol_and_review_paths(self):
  worker=read('backend/src/workspace-engine.mjs')
  bridge=read('Kelvin/Mac/KelvinMacApp.swift')
  self.assertIn('engine_protocol<=?',worker)
  self.assertIn('ENGINE_PROTOCOL_MISMATCH',worker)
  self.assertIn('EngineLease(lease:lease,protocolVersion:2,operatorVersion:KelvinRustBridge.operatorInstalled ? 1 : 0)',bridge)
  self.assertIn('Engine/0.3.0/state/',bridge)
  self.assertIn('Engine/1.0.0/bin/kelvin-engine',bridge)
  self.assertIn('version="$base/1.0.0"',read('Kelvin/EngineRust/scripts/build-review.sh'))
 def test_private_git_scope(self):
  rust=read('Kelvin/EngineRust/src/parity.rs')
  run=read('Kelvin/EngineRust/src/runtime.rs')
  for marker in ('O_NOFOLLOW','checked_project(saved)','try_lock_exclusive','project-scopes-v2.json','paths_disclosed'):
   self.assertIn(marker,rust)
  for marker in ('parity::with_project','--cached','--no-ext-diff','--no-textconv','raw_paths_disclosed'):
   self.assertIn(marker,run)
 def test_ui_route_payload(self):
  shared=read('Kelvin/Shared/KelvinWorkspace.swift')
  mobile=read('Kelvin/App/KelvinWorkspaceMobile.swift')
  self.assertIn('SHA256.hash',shared)
  self.assertIn('routedIntent',mobile)
  self.assertIn('toolContent=WorkspaceRoute.toolText',read('Kelvin/Mac/KelvinMacApp.swift'))
  self.assertIn('engineProtocol:routed ? 2 : nil',mobile)
if __name__=='__main__':unittest.main()
