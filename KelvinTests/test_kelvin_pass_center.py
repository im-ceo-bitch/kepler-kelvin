"""Block 08 integration checks. SwiftUI and LocalAuthentication require Apple SDK/device QA."""
from kelvin_state_source import state_source, feature
import unittest
from pathlib import Path
import tempfile
import subprocess
ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin/App'
ROOT_SOURCE = (APP / 'KelvinRoot.swift').read_text()
CHAT = (APP / 'KelvinDirectSIWC.swift').read_text()
STATE = state_source()
VIEWER = (APP / 'KelvinVaultItems.swift').read_text()
CENTER = ROOT_SOURCE.split('struct KelvinPassCenterPage: View {', 1)[1].split('struct KelvinTransferHistoryPage: View', 1)[0]

class PassCenterTests(unittest.TestCase):
    def test_all_routes_reuse_existing_engines(self):
        for value in ('launch(.create(.choose))', 'launch(.open(query: ""))', 'launch(.open(query: ""), recovery: true)', 'KelvinWalletTransferPage(state: state, mode: .export)', 'KelvinWalletTransferPage(state: state, mode: .importFile)', 'KelvinTransferHistoryPage(state: state)', 'KelvinTechnologiesPage()', 'KelvinPrivateDocumentActionSheet(state: state, request: value)'):
            self.assertIn(value, CENTER)
        self.assertIn('private var transferPage: some View { KelvinPassCenterPage(state: state) }', ROOT_SOURCE)
        self.assertIn('rootLink("Kelvin Technologies"', ROOT_SOURCE)
        for forbidden in ('URLSession', 'directReply(', 'revealVaultItem(', 'protectedValues(', 'FileManager', 'UserDefaults', 'KelvinPassSecurityEngine.seal('):
            self.assertNotIn(forbidden, CENTER)
    def test_authorization_and_lifecycle(self):
        self.assertLess(CENTER.index('try await state.authorizeVaultAccess()'), CENTER.index('state.kelvinDocumentAuthorizationToken(workspace: workspace)'))
        self.assertLess(CENTER.index('try Task.checkCancellation()'), CENTER.index('request = .init('))
        for token in ('phase == .active', 'state.workspace == workspace', 'authorizationJob?.cancel()', 'request = nil', 'protectedDataWillBecomeUnavailableNotification', 'state.sessionExpired', 'state.vaultAuthorized'):
            self.assertIn(token, CENTER)
    def test_recovery_requires_verified_recovery_slot(self):
        self.assertIn('prefersRecovery: request.prefersRecovery', CHAT)
        self.assertIn('if prefersRecovery && checked.1 { recovery = true }', VIEWER)
        self.assertIn('envelope.recoveryWrappedKey != nil', VIEWER)
        self.assertIn('This file has no recovery key. Use its password.', VIEWER)
        self.assertIn('SecureField(LocalizedStringKey(recovery ? "Recovery key" : "Archive password")', VIEWER)
    def test_history_stays_account_scoped(self):
        self.assertIn('"kelvin.transfer.history.v1." + session.account.id', STATE)
        self.assertIn('KelvinSessionStore.read() == session', STATE.split('func recordKelvinTransfer(',1)[1].split('func createVaultKelvinPass',1)[0])
        self.assertIn('recordKelvinTransfer(.created)', STATE)
        self.assertIn('state.recordKelvinTransfer(.export)', ROOT_SOURCE)
        self.assertIn('recordKelvinTransfer(.imported)', STATE)
        self.assertIn('objectWillChange.send(); UserDefaults.standard.set(bytes, forKey: transferHistoryKey)', STATE)
        history = ROOT_SOURCE.split('struct KelvinTransferHistoryPage: View {',1)[1].split('struct KelvinTechnologiesPage:',1)[0]
        self.assertIn('!state.sessionExpired', history)
        for forbidden in ('filename:', 'recoveryKey', 'password', 'revealVault', 'URLSession'):
            self.assertNotIn(forbidden, history)
    def test_legacy_history_runtime(self):
        core = STATE.split('    struct KelvinTransferEvent: Codable, Identifiable {',1)[1].split('    var transferHistoryKey:',1)[0]
        source = 'import Foundation\nstruct KelvinTransferEvent: Codable, Identifiable {' + core + '''
@main struct Checks {
    static func main() throws {
        let old = Data("""
        [{"id":"00000000-0000-0000-0000-000000000001","date":0,"kind":"export"},{"id":"00000000-0000-0000-0000-000000000002","date":1,"kind":"imported"}]
        """.utf8)
        let decoded = try JSONDecoder().decode([KelvinTransferEvent].self, from: old)
        precondition(decoded.count == 2 && decoded[0].kind == .export && decoded[1].kind == .imported)
        let event = KelvinTransferEvent(id: UUID(), date: Date(), kind: .created)
        let combined = [event] + decoded
        let encoded = try JSONEncoder().encode(combined)
        let result = try JSONDecoder().decode([KelvinTransferEvent].self, from: encoded)
        precondition(result.map(\\.kind) == [.created, .export, .imported])
        let fields = try JSONSerialization.jsonObject(with: encoded) as! [[String:Any]]
        precondition(fields.allSatisfy { Set($0.keys) == Set(["id", "date", "kind"]) })
        precondition(result[0].kind.title == "Document created")
    }
}
'''
        with tempfile.TemporaryDirectory() as t:
            f = Path(t) / 'History.swift'; f.write_text(source)
            exe = Path(t) / 'history'
            subprocess.run(['swiftc','-swift-version','5','-parse-as-library',str(f),'-o',str(exe)],check=True,timeout=60)
            subprocess.run([str(exe)],check=True,timeout=10)
    def test_no_navigation_or_wallet_regression(self):
        root = ROOT_SOURCE.split('private func menuButton',1)[0]
        self.assertEqual(root.count('.tabItem {'),4)
        self.assertIn('KelvinIDWalletCard(account: state.session.account)',ROOT_SOURCE)
        self.assertIn('KelvinAccountSessionsPage(token: state.session.isLocal ? nil : state.session.token)',ROOT_SOURCE)
        self.assertIn('KelvinPrivateFileSyncPage(state: state)',ROOT_SOURCE)
if __name__ == '__main__': unittest.main()
