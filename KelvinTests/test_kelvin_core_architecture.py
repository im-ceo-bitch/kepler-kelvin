"""Portable ownership tests and source/target wiring; not a substitute for Xcode."""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from kelvin_state_source import APP, FEATURES, feature, state_source
ROOT = APP.parents[1]

class CoreArchitecture(unittest.TestCase):
    def test_operation_ownership_and_pending_sync(self):
        source = '''import Foundation
@main struct Checks {
    static func main() {
        var gate = KelvinOperationLedger()
        let first = gate.begin(.documents)!
        precondition(gate.activeCount == 1 && gate.activeKind == .documents)
        precondition(gate.begin(.account) == nil && gate.begin(.vaultSync) == nil)
        gate.request(.memorySync); gate.request(.memorySync); gate.request(.vaultSync)
        gate.request(.account)
        precondition(gate.hasPending && gate.takePending() == nil)
        precondition(gate.end(first))
        precondition(gate.takePending() == .memorySync)
        let second = gate.begin(.memorySync)!
        gate.request(.memorySync)
        precondition(!gate.end(first) && gate.activeKind == .memorySync)
        precondition(gate.takePending() == nil)
        precondition(gate.end(second))
        precondition(gate.takePending() == .vaultSync)
        precondition(gate.takePending() == .memorySync)
        precondition(!gate.hasPending && gate.activeCount == 0)
        gate.request(.vaultSync); gate.clearPending()
        precondition(gate.takePending() == nil)
        print("Operation ledger: ownership, stale completion, contention, deduplication, fairness, cancellation passed")
    }
}
'''
        with tempfile.TemporaryDirectory() as folder:
            driver = Path(folder)/'Driver.swift'; driver.write_text(source)
            binary = Path(folder)/'checks'
            subprocess.run(['swiftc','-swift-version','5','-parse-as-library',str(APP/'KelvinOperationLedger.swift'),str(driver),'-o',str(binary)],check=True,timeout=60)
            subprocess.run([str(binary)],check=True,timeout=10)

    def test_every_feature_is_in_ios_target(self):
        project = (ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
        phase = re.search(r'isa = PBXSourcesBuildPhase;.*?files = \((.*?)\);', project).group(1)
        files = ['KelvinState.swift','KelvinOperationLedger.swift','KelvinStateDependencies.swift'] + ['KelvinState'+n+'.swift' for n in FEATURES]
        for filename in files:
            ref = re.search(r'(\w{24}) = \{ isa = PBXFileReference;[^\n]*path = "Kelvin/App/'+re.escape(filename)+r'";',project).group(1)
            build = re.search(r'(\w{24}) = \{ isa = PBXBuildFile; fileRef = '+ref+r';',project).group(1)
            self.assertIn(build,phase)
            self.assertTrue((APP/filename).is_file())

    def test_no_manual_busy_setters(self):
        self.assertNotRegex(state_source(),r'\b(?:busy|vaultCloudBusy|privateFileSyncBusy)\s*=(?!=)')
        facade = (APP/'KelvinState.swift').read_text()
        self.assertIn('@MainActor final class AppState',facade)
        self.assertIn('guard next.end(lease) else { return }',facade)
        self.assertIn('guard !self.busy, !self.retired else { return }',facade)
        self.assertLess(facade.index('self.syncWakeTask = nil'),facade.index('await self.syncCloud()'))
        self.assertIn('retireOperations()',feature('Lifecycle'))

    def test_document_operations_hold_ownership(self):
        source = feature('Documents')
        for name in ('organizePassDocuments','savePassDocumentExchange','appendPassLocalReply','followUpPass','searchPassVault'):
            body = source.split('func '+name+'(',1)[1].split('\n    func ',1)[0]
            self.assertLess(body.index('beginOperation('),body.index('await authorizeVaultAccess()'))
            self.assertIn('defer { endOperation(operation)',body)
        self.assertNotIn('await searchVaultCards(',source)

    def test_views_do_not_mutate_facade_state(self):
        # Swift extensions require module-internal setters; guard this boundary until
        # state snapshots are migrated to independently observable stores.
        properties = re.findall(r'@Published var (\w+)',(APP/'KelvinState.swift').read_text())
        for file in APP.glob('*.swift'):
            if file.name.startswith('KelvinState'): continue
            for prop in set(properties)-{'status'}:
                self.assertNotRegex(file.read_text(),r'\bstate\.'+prop+r'\s*(?:=(?!=)|\+=|-=)',str(file))

if __name__ == '__main__': unittest.main()
