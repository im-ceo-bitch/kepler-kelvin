"""Source wiring checks; SwiftPM tests exercise the actual router and selection engine."""
from kelvin_state_source import state_source, feature
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin/App'
CHAT = (APP/'KelvinDirectSIWC.swift').read_text()
STATE = state_source()
KIT = (ROOT/'Kelvin/KelvinPassKit/Sources/KelvinPassKit/PrivateDocumentIntent.swift').read_text()

class PrivateDocumentIntelligence(unittest.TestCase):
    def test_route_before_network_review(self):
        review = CHAT.split('private func submitOnline(', 1)[1].split('private func approvePending',1)[0]
        self.assertIn('PassLocalDialogue.credential(text)',review)
        self.assertNotIn('LocalVaultIntelligence.route',review)
        self.assertNotIn('KelvinPrivateDocumentIntent.route',review)
        self.assertIn('send(text, once: once)',review)
        self.assertLess(review.index('PassLocalDialogue.credential(text)'),review.index('pendingSubmission = submission'))
        self.assertIn('presentDocumentAction(.help)',CHAT)
        self.assertIn('state.vaultChatReply(text',CHAT)
    def test_reuses_transfer_and_viewer(self):
        sheet = CHAT.split('struct KelvinPrivateDocumentActionSheet: View',1)[1]
        for text in ('KelvinVaultPassCreateSheet(', 'KelvinWalletTransferPage(state: state, mode: .export', 'KelvinWalletTransferPage(state: state, mode: .importFile', 'KelvinVaultProtectedPassViewer(', 'KelvinVaultFileReader.read(', 'KelvinPassEnvelope.decode(document.bytes)'):
            self.assertIn(text,sheet)
        for text in ('URLSession', 'directReply', 'appendPrivateChat', 'savePassDocuments', 'addVaultDocument', 'protectedValues()', 'revealVaultField', 'item.username'):
            self.assertNotIn(text,sheet)
    def test_local_access_and_lifecycle(self):
        sheet = CHAT.split('struct KelvinPrivateDocumentActionSheet: View',1)[1]
        for text in ('state.workspace == request.workspace', 'state.kelvinDocumentAuthorizationToken(workspace: request.workspace) == request.authorization', 'try Task.checkCancellation()', 'state.sessionExpired', 'protectedDataWillBecomeUnavailableNotification', 'openJob?.cancel()', 'document.workspaceID == request.workspace'):
            self.assertIn(text,sheet)
        self.assertIn('if phase == .background { clearPrivateState()', CHAT)
        teardown = CHAT.split('private func clearPrivateState()',1)[1].split('private var passPrivacySurface',1)[0]
        for step in ('cancelFollow()', 'didLoadDocuments = false', 'documentRequest = nil', 'cancelSavingFiles()', 'secure.reset()'):
            self.assertIn(step, teardown)
        self.assertIn('&& documentRequest == nil',CHAT)
    def test_pure_metadata_router(self):
        self.assertIn('public let metadata: [String]', KIT)
        for token in ('import SwiftUI', 'import UIKit', 'URLSession', 'FileManager', 'UserDefaults', 'Keychain'):
            self.assertNotIn(token,KIT)
        self.assertIn('case .choose: return []',KIT)
        self.assertIn('requested.isSubset(of:',KIT)
    def test_documents_remain_in_four_tab_shell(self):
        root = (APP/'KelvinRoot.swift').read_text().split('private func menuButton',1)[0]
        self.assertEqual(root.count('.tabItem {'),3)
        self.assertRegex(root, r'KelvinVaultChat\(\s*state: state,')
        self.assertIn('.tag(Page.chat)', root)

if __name__ == '__main__': unittest.main()
