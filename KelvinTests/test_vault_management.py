"""Regression guards for native file actions. UIKit/SwiftUI gestures require an iPhone."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
APP=ROOT/'Kelvin/App'
UI=(APP/'KelvinVaultItems.swift').read_text()
DOC=(APP/'KelvinStateDocuments.swift').read_text()
class VaultManagement(unittest.TestCase):
    def test_native_swipe_rows_not_nested_in_scrollview(self):
        self.assertIn('List {', UI)
        self.assertIn('ForEach(visibleDocuments) { document in nativeFileRow(document) }', UI)
        self.assertIn('.swipeActions(edge: .leading, allowsFullSwipe: false)', UI)
        self.assertIn('.swipeActions(edge: .trailing, allowsFullSwipe: false)', UI)
        self.assertIn('deletingDocument = document',UI)
        root=(APP/'KelvinRoot.swift').read_text()
        content=root.split('private var vaultContent:',1)[1].split('private var vaultTab:',1)[0]
        self.assertIn('if let w = state.workspace', content)
        self.assertIn('VaultItemSections(state: state, workspace: w', content)
        self.assertIn('.id(w)', content)
        tab=root.split('private var vaultTab:',1)[1].split('private var identityTab:',1)[0]
        self.assertRegex(tab, r'rootChrome\(\s*vaultContent')
        self.assertIn('.tag(Page.vault)', tab)
        self.assertEqual(root.split('private func menuButton',1)[0].count('.tabItem {'),3)
    def test_explicit_scope_before_portable_export(self):
        launcher = UI.split('private func beginPass(', 1)[1].split('private func togglePassRecord', 1)[0]
        self.assertIn('passCreation = .init(ids: ids ?? [])', launcher)
        self.assertIn('ids.allSatisfy({ snapshot.itemsByID[$0] != nil })', launcher)
        self.assertNotIn(r'beginPass(Set(items.map(\.id)))', UI)
        self.assertIn('beginPass(selectedPassRecords)', UI)
        self.assertIn('beginPass([item.id])', UI)
        editor = UI.split('struct KelvinVaultPassCreateSheet:', 1)[1].split('struct KelvinPassRecordPicker:', 1)[0]
        self.assertIn('!selected.isEmpty', editor)
        self.assertIn('selected = ids.intersection(items.filter { $0.workspaceID == workspace }', editor)
        self.assertIn('state.createVaultKelvinPass(ids: chosen', editor)
        self.assertIn('.onChange(of: state.vaultAuthorizationEpoch)', editor)
        self.assertIn('.onChange(of: state.vaultCloudGeneration)', editor)
        self.assertIn('KelvinRecoveryValue(state: state, value: recoveryKey)', editor)
        picker = UI.split('struct KelvinPassRecordPicker:', 1)[1].split('struct KelvinVaultProtectedPassViewer:', 1)[0]
        self.assertIn('KelvinBackground.run', picker)
        self.assertIn('guard item.workspaceID == scope', picker)
        self.assertIn('guard rendered == query, phase == .active', picker)
        self.assertIn('guard !Task.isCancelled, query == requested', picker)
        for forbidden in ('item.username', 'item.fields', 'revealVault', 'URLSession', 'UIPasteboard'):
            self.assertNotIn(forbidden, picker)

    def test_recovery_copy_and_cancelled_file_selection(self):
        root = (APP / 'KelvinRoot.swift').read_text()
        copy = root.split('struct KelvinRecoveryValue:', 1)[1].split('struct KelvinWalletTransferPage:', 1)[0]
        for required in ('state.vaultAuthorized', '!state.retired', '!state.sessionExpired', 'isProtectedDataAvailable',
                         'phase == .active', '.textSelection(.disabled)', '.localOnly: true',
                         '.expirationDate: Date().addingTimeInterval(30)', '.accessibilityHidden(true)'):
            self.assertIn(required, copy)
        self.assertLess(copy.index('guard board.changeCount != previous'), copy.index('KelvinHaptics.success()'))
        self.assertEqual(root.count('KelvinRecoveryValue(state: state, value:'), 2)
        read = root.split('private func selectFile(_ result:', 1)[1].split('private func run() async', 1)[0]
        self.assertLess(read.index('.userCancelled'), read.index('cancelFileRead()'))
        self.assertLess(read.index('.userCancelled'), read.index('data = nil; fileName = ""; notice = ""; password = ""'))

    def test_batch_and_lifecycle(self):
        for key in ('selectedFiles = Set(visibleDocuments.map(\\.id))','selectedFiles.subtract(completed)', 'batchDelete = ids', 'clearFileSelection(); batchDelete = []', 'exportFolder = nil; exportSession = nil','ids.allSatisfy({ snapshot.documentsByID[$0] != nil })', 'request.ids.allSatisfy({ snapshot.documentsByID[$0] != nil })'):
            self.assertIn(key,UI)
        self.assertIn('.confirmationDialog("Delete selected files?"',UI)
        selection = UI.split('private func reconcileSelection()', 1)[1].split('private func cancelSemanticSearch()', 1)[0]
        self.assertIn('guard let snapshot', selection)
        self.assertIn('selectedFiles.filter { snapshot.documentsByID[$0] != nil }', selection)
        self.assertIn('selectedPassRecords.filter { snapshot.itemsByID[$0] != nil }', selection)
        self.assertIn('if files != selectedFiles { selectedFiles = files }',UI)
    def test_move_requires_verified_destination_and_auth(self):
        code=DOC.split('func mutateVaultFiles(',1)[1].split('func removeVaultDocument(',1)[0]
        self.assertLess(code.index('try await authorizeTransfer()'),code.index('beginOperation(.documents)'))
        self.assertLess(code.index('try localVault.addDocument(copy)'),code.index('guard verified == copy'))
        self.assertLess(code.index('guard verified == copy'),code.index('try localVault.removeDocument(id, workspace: w)'))
        self.assertIn('workspaces.contains(where: { $0.id == target })',code)
        self.assertIn('return completed',code)
    def test_exports_are_bounded_and_explicit(self):
        code=DOC.split('func prepareVaultFileExport(',1)[1]
        for key in ('authorizeTransfer()', 'KelvinPassEnvelope.decode(document.bytes)', '100 * 1024 * 1024 - total', '.completeFileProtection', 'try? FileManager.default.removeItem(at: folder)', 'try checkTransfer(epoch)'):
            self.assertIn(key,code)
        self.assertIn('Ordinary exported files are not encrypted outside Kelvin.',UI)
        self.assertIn('KelvinUserFileExports',(APP/'KelvinStateLifecycle.swift').read_text())
    def test_workspace_rename_keeps_id(self):
        store=(ROOT/'Kelvin/Sources/KelvinEngine/Store.swift').read_text()
        self.assertIn('next.workspaces[index] = Workspace(id: id, name: name); try commit(next)',store)
        self.assertIn('state.saveVaultWorkspace(value, rename: id)',UI)
if __name__=='__main__': unittest.main()
