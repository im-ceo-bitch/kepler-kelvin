"""Portable execution of actual bounded I/O and source wiring checks; not an iOS performance benchmark."""
from pathlib import Path
import re, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[1]
class PerformanceReliability(unittest.TestCase):
    def test_bounded_file_runtime(self):
        with tempfile.TemporaryDirectory() as temp:
            exe = Path(temp)/'checks'
            sources = [ROOT/'Kelvin/Core'/f'{name}.swift' for name in ('Domain','Provider','MemoryPackage','ExecutionDomain','KelvinBoundedFile')]
            subprocess.run(['swiftc','-swift-version','5',*map(str,sources),str(ROOT/'KelvinTests/PerformanceFileChecks.swift'),'-o',str(exe)], check=True, timeout=90)
            subprocess.run([str(exe)],check=True,timeout=30)
    def test_target_wiring(self):
        project=(ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
        ref=re.search(r'(\w{24}) = \{ isa = PBXFileReference;[^\n]*path = "Kelvin/Core/KelvinBoundedFile.swift";',project).group(1)
        build=re.search(r'(\w{24}) = \{ isa = PBXBuildFile; fileRef = '+ref+r';',project).group(1)
        phase=re.search(r'isa = PBXSourcesBuildPhase;.*?files = \((.*?)\);',project).group(1)
        self.assertIn(build,phase)
    def test_background_paths(self):
        app=ROOT/'Kelvin/App'
        attachments=(app/'KelvinIdentity.swift').read_text().split('enum KelvinAttachments {',1)[1].split('struct KelvinAttachmentRow',1)[0]
        self.assertIn('hash.update(data: $0)',attachments)
        self.assertIn('expectedDigest: item.sha256',attachments)
        self.assertNotIn('Data(contentsOf:',attachments)
        root=(app/'KelvinRoot.swift').read_text()
        wallet=root.split('struct KelvinWalletTransferPage:',1)[1].split('struct KelvinPrivateFileSyncPage:',1)[0]
        for value in ('KelvinBackground.run','cancelFileRead()','generation == importGeneration','KelvinBoundedFile.read'):
            self.assertIn(value,wallet)
        self.assertIn('UIApplication.didReceiveMemoryWarningNotification',root)
        vault=(app/'KelvinVaultItems.swift').read_text()
        self.assertIn('List {',vault)
        self.assertIn('ForEach(visibleDocuments) { document in nativeFileRow(document) }',vault)
        self.assertIn('state.loadVaultBrowseSnapshot(workspace: workspace, force: force)',vault)
        self.assertIn('reloadGeneration == reloadID',vault)
    def test_vault_browse_single_flight_and_atomic_commit(self):
        app=ROOT/'Kelvin/App'
        source=(app/'KelvinStateVault.swift').read_text()
        browse=source.split('func loadVaultBrowseSnapshot(',1)[1].split('func listVaultItems(',1)[0]
        for token in ('try requireInteractiveSession()', 'vaultAuthorized', 'flight.key == key', 'task = flight.task',
                      'snapshot.key == key', 'KelvinBackground.run', 'localVault.listItems(workspace: w)',
                      'localVault.listDocuments(workspace: w)', 'self.checkTransfer(key.epoch)',
                      'self.vaultBrowseKey(workspace: w) == key', 'self.vaultBrowseFlight?.id == id',
                      'self.vaultBrowseSnapshot = result', 'try checkTransfer(key.epoch)'):
            self.assertIn(token,browse)
        self.assertEqual(browse.count('localVault.listItems(workspace: w)'),1)
        self.assertEqual(browse.count('localVault.listDocuments(workspace: w)'),1)
        self.assertLess(browse.index('self.checkTransfer(key.epoch)'),browse.index('self.vaultBrowseSnapshot = result'))
        self.assertLess(browse.index('localVault.listDocuments(workspace: w)'),browse.index('self.vaultBrowseSnapshot = result'))
        self.assertIn('vaultBrowseFlight?.task.cancel()',source)
    def test_vault_tab_and_refresh_states(self):
        app=ROOT/'Kelvin/App'
        vault=(app/'KelvinVaultItems.swift').read_text()
        root=(app/'KelvinRoot.swift').read_text()
        self.assertIn('rootActive: page == .vault',root)
        self.assertIn('.task(id: browseLoadKey)',vault)
        self.assertIn('if !force, snapshot?.key == key, !loadFailed',vault)
        self.assertIn('if unlocking { ProgressView()',vault)
        self.assertIn('else if snapshot == nil',vault)
        self.assertIn('if isRefreshing || unlocking { ProgressView()',vault)
        self.assertIn('!isRefreshing && !loadFailed',vault)
        self.assertIn('await reload(force: true)',vault)
        self.assertIn('defer { if reloadGeneration == reloadID { isRefreshing = false } }',vault)
        teardown=vault.split('private func lockVault()',1)[1].split('private func hide()',1)[0]
        self.assertNotIn('invalidateVaultBrowseSnapshot',teardown)
        self.assertNotIn('lockVaultAccess()',teardown)
        self.assertIn('perform(refresh: false)',vault)
    def test_vault_revision_and_account_invalidation(self):
        app=ROOT/'Kelvin/App'
        state=(app/'KelvinState.swift').read_text()
        for name in ('vaultCloudGeneration','vaultDocumentGeneration','vaultRecencyGeneration'):
            prop=state.split('@Published var '+name,1)[1].split('@Published var',1)[0]
            self.assertIn('cancelVaultBrowseFlight()',prop)
        self.assertIn('if oldValue != workspace { invalidateVaultBrowseSnapshot(); operationLedger.resetActivityScope() }',state)
        self.assertIn('if sessionExpired && !oldValue { lockVaultAccess(); suspendScheduledSync(clearBaseline: true) }',state)
        self.assertIn('retired = true; lockVaultAccess(); cancelScheduledSync()',state)
        self.assertIn('suspendScheduledSync(clearBaseline: true)',state.split('func cancelScheduledSync()',1)[1])
        self.assertIn('KelvinQuickRuntime.shared.retireSession(current)',(app/'KelvinIdentity.swift').read_text())
        self.assertIn('current?.retireOperations(); current = nil',(app/'KelvinQuickRuntime.swift').read_text())
        cloud=(app/'KelvinStateCloud.swift').read_text()
        self.assertIn('defer { vaultCloudGeneration += 1 }',cloud)
        self.assertIn('localVault.applyCloudSnapshot(prepared.merged)',cloud)
        self.assertIn('vaultCloudGeneration += 1',cloud.split('func scheduleVaultSync()',1)[1].split('func configureVaultCloud',1)[0])
if __name__=='__main__': unittest.main()
