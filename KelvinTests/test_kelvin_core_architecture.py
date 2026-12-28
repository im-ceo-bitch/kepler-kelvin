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
        gate.request(.memorySync)
        let pending = gate
        gate.request(.memorySync)
        precondition(gate == pending)
        gate.request(.vaultSync)
        let both = gate
        gate.request(.account)
        precondition(gate == both)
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
        // A wire flight owns no local mutation lease. Commit waits for foreground.
        let wire = gate.beginSync(.memorySync)!
        precondition(gate.activeCount == 0 && gate.syncKind == .memorySync)
        precondition(gate.beginSync(.vaultSync) == nil && gate.begin(.account) == nil)
        let chat = gate.begin(.conversation)!
        precondition(gate.beginCommit(wire) == nil)
        precondition(gate.end(chat))
        let commit = gate.beginCommit(wire)!
        precondition(gate.begin(.conversation) == nil && gate.end(commit))
        gate.request(.vaultSync); gate.request(.memorySync)
        precondition(gate.takePending() == nil)
        precondition(gate.endSync(wire) && !gate.endSync(wire))
        precondition(gate.takePending(where: { $0 == .memorySync }) == .memorySync)
        precondition(gate.takePending() == .vaultSync)
        let file = gate.beginSync(.privateFiles)!
        precondition(gate.begin(.documents) == nil && gate.begin(.transfer) == nil)
        let draft = gate.begin(.pass)!
        precondition(gate.end(draft) && gate.endSync(file))
        var retry = KelvinSyncRetrySchedule(); let now = Date(timeIntervalSince1970: 1000)
        retry.finish(.memorySync, outcome: .retry, now: now)
        precondition(retry.deadline(for: .memorySync) == now.addingTimeInterval(5))
        for _ in 0..<20 { retry.finish(.memorySync, outcome: .retry, now: now) }
        precondition(retry.deadline(for: .memorySync) == now.addingTimeInterval(120))
        retry.finish(.memorySync, outcome: .success, now: now)
        precondition(retry.deadline(for: .memorySync) == .distantPast)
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
        self.assertIn('guard self.syncNetworkAllowed, !self.busy, self.operationLedger.syncKind == nil else { return }',facade)
        self.assertLess(facade.index('self.syncWakeTask = nil'),facade.index('await self.syncCloud()'))
        self.assertIn('retireOperations()',feature('Lifecycle'))

    def test_bootstrap_reuses_store_and_releases_launch_before_cloud(self):
        startup=feature('Lifecycle').split('func start() async {',1)[1]
        self.assertNotIn('guard store == nil',startup)
        self.assertLess(startup.index("UIApplication.shared.applicationState == .active"),startup.index("beginOperation(.startup)"))
        self.assertLess(startup.index("UIApplication.shared.isProtectedDataAvailable"),startup.index("beginOperation(.startup)"))
        self.assertNotIn('status = KelvinLanguage.text("Unable to open local memory")',startup)
        self.assertIn('bootstrapPhase != .opening, bootstrapPhase != .restoring',startup)
        self.assertIn('if let existing = store',startup)
        self.assertIn('loaded = existing',startup)
        self.assertLess(startup.index('try requireInteractiveSession()',startup.index('loaded = try await')),startup.index('store = loaded'))
        self.assertIn('bootstrapPhase = .retryRequired',startup)
        self.assertLess(startup.index('endOperation(operation)', startup.index('initialRestoreComplete = marker != nil')),startup.index('requestAllSync()',startup.index('initialRestoreComplete = marker != nil')))
        root=(APP/'KelvinRoot.swift').read_text()
        self.assertIn('Button("Retry") { Task { await state.start() } }',root)
        self.assertIn('state.bootstrapPhase == .restoring',root)

    def test_cloud_bootstrap_never_blindly_creates_workspace(self):
        sync=feature('Cloud').split('func syncCloud() async {',1)[1].split('func resolveCloud',1)[0]
        self.assertLess(sync.index('fetchMemory('),sync.index('store.createWorkspace("Personal")'))
        self.assertLess(sync.index('guard baseline == nil || baseline?.revision == "0"'),sync.index('store.createWorkspace("Personal")'))
        self.assertLess(sync.index('await reconcileCommittedSelection(store)',sync.index('store.createWorkspace("Personal")')),sync.index('let outgoing'))
        self.assertIn('cloudConflict = true',sync)
        self.assertIn('sessionExpired = true',sync)
        self.assertIn('bootstrapPhase = workspace == nil ? .retryRequired : .ready',sync)

    def test_sync_network_and_commit_have_distinct_ownership(self):
        ledger=(APP/'KelvinOperationLedger.swift').read_text()
        self.assertIn('private var sync: KelvinOperationLease?',ledger)
        self.assertIn('guard sync == flight, active == nil',ledger)
        self.assertIn('func ownsSync(',ledger)
        self.assertIn('sync?.kind != .privateFiles || kind != .documents',ledger)
        cloud=feature('Cloud')
        flow=cloud.split('private func performMemorySync(',1)[1].split('func resolveCloud',1)[0]
        self.assertLess(flow.index('fetchMemory('),flow.index('var local = await currentSnapshot(store)'))
        ordinary=flow.split('if baseline.revision == remote.revision',1)[1].split('else if baseline.digest',1)[0]
        self.assertNotIn('withMemoryCommit',ordinary)
        self.assertIn('saveMarker(result.revision, snapshot: local, store: store)',ordinary)
        accept=cloud.split('private func acceptCloud(',1)[1].split('private func reconcileCommittedSelection',1)[0]
        self.assertIn('restoreCloud(snapshot.state, ifCurrent: now.state)',accept)
        self.assertLess(accept.index('guard now == expected'),accept.index('restoreCloud('))
        self.assertGreater(accept.rindex('try checkMemorySync()'),accept.index('restoreCloud('))

    def test_offline_queue_coalesces_and_retries_without_duplicate_flights(self):
        state=(APP/'KelvinState.swift').read_text()
        request=state.split('func requestSync(',1)[1].split('func requestAllSync()',1)[0]
        self.assertNotIn('!passOfflineMode',request)
        self.assertIn('next.request(kind)',request)
        self.assertIn('syncNetworkAllowed, !busy, operationLedger.syncKind == nil',state)
        self.assertIn('guard next.endSync(flight, outcome: outcome)',state)
        self.assertIn('outcome == .retry || outcome == .deferred',state)
        self.assertIn('syncRetry.deadline(for:',state)
        self.assertIn('syncWorker?.cancel()',state)
        lifecycle=feature('Lifecycle')
        self.assertLess(lifecycle.index('await pauseSyncForExclusiveOperation()'),lifecycle.index('beginOperation(.account)'))
        security=feature('Security')
        self.assertIn('vaultUnlockFlight?.cancel()',security)
        self.assertIn('guard !enabled',security)
        self.assertIn('resumeScheduledSync()',security)
        root=(APP/'KelvinRoot.swift').read_text()
        periodic=root.split('private func runPeriodicSync() async',1)[1].split('private func resumeHost()',1)[0]
        self.assertIn('state.requestAllSync()',periodic)
        self.assertNotIn('await state.syncCloud()',periodic)
        self.assertIn('UIApplication.protectedDataDidBecomeAvailableNotification',root)

    def test_host_uses_bounded_swiftui_type_inference(self):
        # Regression for Xcode 26.6 archive 137227990384: an async closure
        # embedded in the monolithic root expression exceeded type-check limits.
        host=(APP/'KelvinRoot.swift').read_text().split('/// The external file remains',1)[0]
        body=host.split('    var body: some View {',1)[1].split('    private var quickAccessButton:',1)[0]
        self.assertIn('protectedSurface',body)
        for forbidden in ('TabView(', 'NavigationOverlay(', '.task {', '.onChange(', '.onReceive(', 'while !Task.isCancelled'):
            self.assertNotIn(forbidden, body)
        stages=(
            ('keyboardSurface','drawerSurface','restoreProviderIfOnline'),
            ('providerSurface','keyboardSurface','preferredScheme'),
            ('presentationSurface','providerSurface','quickAccessSurface'),
            ('quickAccessSurface','presentationSurface','bootstrapHost'),
            ('lifecycleSurface','quickAccessSurface','protectedDataAvailable'),
            ('protectedSurface','lifecycleSurface','statusPresented'),
        )
        for name, base, end in stages:
            stage=host.split('private var '+name+': some View {',1)[1]
            stage=re.split(r'private (?:var|func) '+end+r'\b',stage,maxsplit=1)[0]
            self.assertRegex(stage, r'^\s*'+base+r'\b')
            self.assertLessEqual(stage.count('.onChange(')+stage.count('.onReceive(')+stage.count('.task {'),7)
        self.assertIn('.task { await bootstrapHost() }',host)
        self.assertIn('.task { await runPeriodicSync() }',host)
        periodic=host.split('private func runPeriodicSync() async',1)[1].split('private func resumeHost()',1)[0]
        self.assertIn('try await Task.sleep(for: .seconds(45))',periodic)
        self.assertIn('guard !Task.isCancelled else { return }',periodic)
        self.assertLess(periodic.index('UIApplication.shared.applicationState'),periodic.index('state.requestAllSync()'))
        self.assertIn('UIApplication.State.active',periodic)
        self.assertNotIn('AnyView(',host)

    def test_host_keeps_shutdown_and_resume_security_gates(self):
        host=(APP/'KelvinRoot.swift').read_text().split('/// The external file remains',1)[0]
        lock=host.split('private func protectedDataUnavailable()',1)[1].split('private var protectedSurface:',1)[0]
        for check in ('resetVaultSearch()', 'state.suspendScheduledSync(clearBaseline: true)', 'state.lockVaultAccess()', 'PassSIWCAccount.shared.suspendNetwork(owner: state.session.account.id)', 'KelvinQuickRuntime.shared.invalidate()', 'KelvinMarkdownCache.shared.clear()'):
            self.assertIn(check,lock)
        resume=host.split('private func resumeHost()',1)[1].split('private func hostSceneChanged(',1)[0]
        self.assertEqual(resume.count('UIApplication.shared.isProtectedDataAvailable'),2)
        self.assertLess(resume.index('await state.start()'),resume.index('state.resumeScheduledSync()'))
        self.assertIn('UIApplication.shared.applicationState == .active',resume)

    def test_acknowledged_base_is_encrypted_and_bound_to_revision(self):
        store=(ROOT/'Kelvin/Sources/KelvinEngine/Store.swift').read_text()
        persist=store.split('func saveCloudCheckpoint(',1)[1].split('func restoreCloud(',1)[0]
        self.assertIn('checkpointCipher.seal(Self.checkpointMagic + payload)',persist)
        self.assertNotIn('payload.write(',persist)
        self.assertIn('.completeFileProtection',persist)
        read=store.split('func loadCloudCheckpoint(',1)[1].split('func saveCloudCheckpoint',1)[0]
        self.assertIn('checkpointCipher.open(sealed)',read)
        self.assertIn('plain.starts(with: Self.checkpointMagic)',read)
        cloud=feature('Cloud')
        ack=cloud.split('private func saveMarker(',1)[1].split('private func savePreferences',1)[0]
        self.assertLess(ack.index('store.saveCloudCheckpoint'),ack.index('UserDefaults.standard.set'))
        self.assertIn('KelvinCloudCodec.decodeCheckpoint(data, marker: baseline)',cloud)
        delta=(APP/'KelvinCloudDelta.swift').read_text()
        self.assertIn('marker == expected',delta)
        self.assertIn('== expected.digest',delta)
        self.assertIn('guard cloudState() == expected',store)

    def test_vault_and_files_preserve_local_edit_boundary(self):
        cloud=feature('Cloud')
        vault=cloud.split('private func performVaultSync(',1)[1]
        self.assertLess(vault.index('KelvinCloudAPI.request("vault", method: "PUT"'),vault.index('beginSyncCommit($0)'))
        self.assertGreater(vault.rindex('generation == vaultCloudGeneration'),vault.index('beginSyncCommit($0)'))
        self.assertIn('localVault.applyCloudSnapshot(prepared.merged)',vault)
        self.assertIn('defer { vaultCloudGeneration += 1 }',vault)
        self.assertIn('guard vaultAuthorized else',cloud)
        files=feature('PrivateFiles')
        self.assertIn('await runSync(.privateFiles)',files)
        self.assertIn('try await self.checkFileFlight(flight, epoch: epoch, workspaces: ids)',files)
        self.assertIn('privateFilesChanged()',files)
        docs=feature('Documents').split('func setPassDocumentCategory(',1)[1].split('func searchPassDocuments',1)[0]
        self.assertIn('!privateFileSyncBusy',docs)
        setup=(APP/'KelvinIdentity.swift').read_text().split('func verifyRoot(create: Bool,',1)[1].split('func run(workspaces:',1)[0]
        self.assertGreaterEqual(setup.count('try await check()'),4)

    def test_committed_graph_reloads_even_after_network_cancellation(self):
        cloud=feature('Cloud')
        accept=cloud.split('private func acceptCloud(',1)[1].split('private func reconcileCommittedSelection',1)[0]
        self.assertLess(accept.index('store.restoreCloud('),accept.index('cloudSelectionNeedsReload = true'))
        self.assertLess(accept.index('cloudSelectionNeedsReload = true'),accept.index('await reconcileCommittedSelection(store)'))
        repair=cloud.split('private func reconcileCommittedSelection(',1)[1].split('@discardableResult func reloadSelection',1)[0]
        self.assertIn('Task { @MainActor in',repair)
        self.assertIn('self.requireInteractiveSession()',repair)
        self.assertIn('self.cloudSelectionNeedsReload = false',repair)
        state=(APP/'KelvinState.swift').read_text()
        self.assertIn('repairCloudSelectionWhenPossible(); armSyncWake()',state)

    def test_preferences_remain_account_scoped_offline(self):
        cloud=feature('Cloud')
        schedule=cloud.split('func scheduleCloudSync()',1)[1].split('private func vaultDeviceKey',1)[0]
        self.assertIn('requireVaultSession()',schedule)
        self.assertIn('savePreferences(KelvinPreferences.read())',schedule)
        self.assertIn('requestSync(.memorySync)',schedule)
        privacy=(APP/'KelvinIdentity.swift').read_text().split('enum KelvinCloudAPI {',1)[1].split('enum KelvinSessionStore',1)[0]
        self.assertIn('c.timeoutIntervalForResource = 90',privacy)
        self.assertIn('c.waitsForConnectivity = false',privacy)
        self.assertLess(privacy.index('try Task.checkCancellation()'),privacy.index('KelvinBoundedHTTP.read(client, request: req'))

    def test_workspace_snapshot_stages_reads_before_publish(self):
        select=feature('Conversations').split('func setChats(',1)[1].split('func findChats',1)[0]
        self.assertLess(select.index('loadPassHistorySnapshot'), select.index('workspace = w'))
        self.assertLess(select.index('try requireVaultSession()'), select.index('workspace = w'))
        self.assertLess(select.index('guard epoch == vaultAuthorizationEpoch'), select.index('workspace = w'))
        self.assertNotIn('await refreshPassHistory',select)
        self.assertIn('applyPassHistorySnapshot',select)
        apply=feature('PassHistory').split('func applyPassHistorySnapshot(',1)[1].split('func refreshPassHistory',1)[0]
        self.assertIn('let catalogChanged = passConversations != snapshot.catalog',apply)
        self.assertIn('let messagesChanged = vaultMessages != snapshot.messages',apply)
        self.assertEqual(apply.count('vaultMessages != snapshot.messages'), 1)
        self.assertIn('guard changedWorkspace || catalogChanged || passConversation != snapshot.selected || messagesChanged',apply)
        self.assertIn('if messagesChanged { vaultMessages = snapshot.messages }',apply)

    def test_provider_auth_ui_does_not_require_workspace(self):
        app=(APP/'KelvinState.swift').read_text()
        gate=app.split('var canManageProvider: Bool {',1)[1].split('}',1)[0]
        self.assertIn('!retired && !sessionExpired && UIApplication.shared.isProtectedDataAvailable',gate)
        for dependency in ('workspace','busy','foregroundBusy','loading','vaultAuthorized'):
            self.assertNotIn(dependency,gate)
        card=(APP/'KelvinDirectSIWC.swift').read_text()
        run=card.split('private func run(_ operation: Operation)',1)[1].split('job = Task',1)[0]
        self.assertIn('guard enabled, !busy',run)
        self.assertNotIn('workspace != nil',run)
        self.assertIn('enabled: state.canManageProvider && job == nil && pending == nil',card)
        submit=card.split('private func canSubmit(',1)[1].split('private var composer',1)[0]
        self.assertIn('state.workspace != nil',submit)
        self.assertIn('state.vaultAuthorized',submit)
        self.assertIn('!state.busy',submit)
        self.assertNotIn('Use offline mode',card)
        self.assertIn('guard verified != nil else',card)

    def test_document_operations_hold_ownership(self):
        source = feature('Documents')
        for name in ('organizePassDocuments','savePassDocumentExchange'):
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
