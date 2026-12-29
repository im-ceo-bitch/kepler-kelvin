from pathlib import Path
import shutil, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin/App'
def source(name): return (APP/name).read_text()
class UnifiedConversation(unittest.TestCase):
    def test_single_stream(self):
        store=(ROOT/'Kelvin/Sources/KelvinEngine/Store.swift').read_text()
        self.assertIn('func unifiedPass(', store)
        self.assertIn('PassUnifiedIndex.build', store)
        self.assertIn('passTopicJump', source('KelvinStatePassHistory.swift'))
        self.assertIn('proxy.scrollTo(rowID, anchor: .top)', source('KelvinDirectSIWC.swift'))
        self.assertIn('passTopicJump', source('KelvinDirectSIWC.swift'))
    def test_model_metadata_boundary(self):
        core=(ROOT/'Kelvin/Core/ExecutionDomain.swift').read_text().split('enum PassOnlineContract',1)[1]
        state=source('KelvinStateIntelligence.swift')
        self.assertIn(r'availableRecords: c.records.map(\.description)',state)
        self.assertIn('recordIndices.allSatisfy', core)
        refilter = state.split('if !selected.isEmpty {', 1)[1].split('let descriptions = selected.map', 1)[0]
        self.assertIn('loadVaultBrowseSnapshot(workspace: w, force: true)', refilter)
        self.assertIn('guard candidates.browseKey == live.key', refilter)
        self.assertIn('reference.kind == .card ? live.itemsByID[reference.id] != nil : live.documentsByID[reference.id] != nil', refilter)
        self.assertIn('passRememberedFact',state)
        self.assertNotIn('kelvin.vault.offline.',source('PassSIWC.swift'))
        self.assertNotIn('kelvin.vault.offline.',source('KelvinIdentity.swift'))
    def test_native_core(self):
        swift=shutil.which('swiftc')
        if not swift: self.skipTest('Swift compiler required for runtime checks')
        core=ROOT/'Kelvin/Core'
        names=['Domain.swift','Provider.swift','MemoryPackage.swift','ExecutionDomain.swift']
        with tempfile.TemporaryDirectory() as d:
            exe=Path(d)/'unified'
            subprocess.run([swift,'-swift-version','5','-parse-as-library',*[str(core/n) for n in names], str(ROOT/'KelvinTests/UnifiedConversationChecks.swift'),'-o',str(exe)],check=True,timeout=90)
            subprocess.run([str(exe)],check=True,timeout=30)
