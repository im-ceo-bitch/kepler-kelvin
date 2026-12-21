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
        review = CHAT.split('private func review(_ input: String)', 1)[1].split('private func performLocal',1)[0]
        self.assertLess(review.index('KelvinPrivateDocumentIntent.route(text)'), review.index('PassLocalDialogue.followUp(text)'))
        self.assertLess(review.index('KelvinPrivateDocumentIntent.route(text)'), review.index('pending = text'))
        self.assertIn('presentDocumentAction(intent, consumeDraft: true); return', review)
        send = CHAT.split('private func send(_ text: String)', 1)[1].split('// Local-only attachment cards.',1)[0]
        self.assertLess(send.index('KelvinPrivateDocumentIntent.route(text)'), send.index('state.vaultChatReply'))
        reply = STATE.split('func vaultChatReply(',1)[1].split('func directReply(',1)[0]
        self.assertLess(reply.index('KelvinPrivateDocumentIntent.route(text) == nil'), reply.index('directReply('))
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
        self.assertIn('if phase == .background { documentRequest = nil;', CHAT)
        self.assertIn('&& documentRequest == nil',CHAT)
    def test_pure_metadata_router(self):
        self.assertIn('public let metadata: [String]', KIT)
        for token in ('import SwiftUI', 'import UIKit', 'URLSession', 'FileManager', 'UserDefaults', 'Keychain'):
            self.assertNotIn(token,KIT)
        self.assertIn('case .choose: return []',KIT)
        self.assertIn('requested.isSubset(of:',KIT)
    def test_no_new_tab(self):
        root = (APP/'KelvinRoot.swift').read_text().split('private func menuButton',1)[0]
        self.assertEqual(root.count('.tabItem {'),3)
        self.assertRegex(root, r'KelvinVaultChat\(\s*state: state,')
        self.assertIn('.tag(Page.chat)', root)

if __name__ == '__main__': unittest.main()
