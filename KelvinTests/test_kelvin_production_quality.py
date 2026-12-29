"""Release wiring regressions; not substitutes for Apple compilation or security audit."""
from kelvin_state_source import state_source, feature
import plistlib
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

class ProductionQuality(unittest.TestCase):
    def test_document_reads_recheck_original_authorization(self):
        app = state_source()
        for name in ('loadPassDocuments', 'loadPassDocument'):
            body = app.split('    func '+name+'(', 1)[1].split('\n    func ', 1)[0]
            self.assertLess(body.index('let epoch = vaultAuthorizationEpoch'), body.index('KelvinBackground.run'))
            self.assertLess(body.index('KelvinBackground.run'), body.index('try Task.checkCancellation()'))
            self.assertLess(body.index('try checkTransfer(epoch)'), body.index('return '))
            self.assertIn('guard workspace == w', body)
    def test_pass_exchange_single_owner_and_scoped_commit(self):
        app = state_source()
        inference = app.split('func vaultChatReply(', 1)[1].split('func directReply(', 1)[0]
        self.assertEqual(inference.count('beginOperation('), 1)
        self.assertLess(inference.index('beginOperation(.intelligence)'), inference.index('await directReply('))
        self.assertLess(inference.index('await directReply('), inference.index('await appendPrivateChat('))
        self.assertIn('guard !busy, workspace == w', inference)
        self.assertIn('selected = selected.filter',inference)
        self.assertIn('quickPermit.check(self)', inference)
        self.assertIn('try checkTransfer(epoch)', inference)
        persist = app.split('func appendPrivateChat(', 1)[1].split('func vaultBrowseKey(', 1)[0]
        self.assertNotIn('beginOperation(', persist)
        self.assertIn('Message(id: requestID', persist)
        self.assertLess(persist.index('try TrustEngine.rejectSecrets([text, answer]'), persist.index('try await persistVaultExchange('))
        self.assertIn('epoch == vaultAuthorizationEpoch', persist)
        for filename in ('KelvinDirectSIWC.swift', 'KelvinQuickRuntime.swift', 'KelvinAmbientExperience.swift'):
            body = (ROOT/'Kelvin/App'/filename).read_text()
            self.assertIn('state.vaultChatReply(', body)
            self.assertNotIn('state.appendPrivateChat(', body)

    def test_pass_transcript_and_document_refresh_ownership(self):
        chat = (ROOT/'Kelvin/App/KelvinDirectSIWC.swift').read_text()
        timeline = chat.split('private var timeline:', 1)[1].split('private func scrollLatest', 1)[0]
        self.assertIn('index.messagesByID[stagedTurn.id] == nil', timeline)
        self.assertIn('index.position[KelvinChatRowIdentity.reply(stagedTurn.id)] == nil', timeline)
        self.assertNotIn('state.vaultMessages.map', timeline)
        self.assertNotIn('state.vaultMessages.contains', timeline)
        send = chat.split('final class KelvinPassSession:', 1)[1].split('\n}', 1)[0]
        self.assertIn('stagedTurn = Message(id: id', send)
        self.assertIn('guard let self, generation == token else { return }', send)
        self.assertIn('stagedTurn = nil', send.split('guard let self, generation == token', 1)[1])
        reload = chat.split('private func reloadDocuments()', 1)[1].split('private func open(', 1)[0]
        self.assertIn('state.loadVaultBrowseSnapshot(workspace: w)', reload)
        self.assertLess(reload.index('let key = chatBrowseKey'), reload.index('await state.loadVaultBrowseSnapshot'))
        self.assertLess(reload.index('state.vaultBrowseKey(workspace: w) == key'), reload.index('documents = result.documents'))
        history = feature('PassHistory').split('func openPassChat(', 1)[1].split('func forgetPassFact', 1)[0]
        self.assertIn('passTopicJump = topic.latestAnchor', history)
        self.assertNotIn('refreshPassHistory', history)
        self.assertNotIn('passConversation = id', history)
        docs = feature('Documents').split('func savePassDocumentExchange(', 1)[1].split('func loadPassDocuments(', 1)[0]
        self.assertIn('try await persistVaultExchange(', docs)
        self.assertNotIn('store.passTranscript', docs)
        self.assertIn('markForSync: false', docs)

    def test_quick_start_reuses_private_file_preferences(self):
        startup = feature('Lifecycle').split('func start() async {', 1)[1]
        self.assertLess(startup.index('loaded = existing'), startup.index('privateFileSyncHasKey ='))
        self.assertIn('}\n            // Quick Access can have opened the same store', startup)
        state = (ROOT/'Kelvin/App/KelvinState.swift').read_text().split('func endOperation(', 1)[1].split('func syncEligible(', 1)[0]
        self.assertIn('if lease.kind != .startup { repairCloudSelectionWhenPossible() }', state)

    def test_identity_and_signing_remain_consistent(self):
        project = (ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
        self.assertEqual(project.count('productType = "com.apple.product-type.application"'), 2)
        self.assertEqual(project.count('PRODUCT_BUNDLE_IDENTIFIER = com.kelvin.ac;'), 4)
        self.assertEqual(project.count('CODE_SIGN_ENTITLEMENTS = Kelvin/KelvinCloud.entitlements;'), 2)
        self.assertIn('relativePath = Kelvin/KelvinPassKit;', project)
        self.assertIn('productName = KelvinPassKit;', project)
        self.assertTrue((ROOT/'Kelvin/KelvinPassKit/Package.swift').is_file())
        self.assertNotIn('com.kepler.kelvin', project)
        ent = plistlib.loads((ROOT/'Kelvin/KelvinCloud.entitlements').read_bytes())
        self.assertIn('iCloud.com.kelvin.ac', ent['com.apple.developer.icloud-container-identifiers'])
    def test_preflight_never_deploys(self):
        source = (ROOT/'KelvinTests/verify_kelvin_pass_release.sh').read_text()
        for expected in ('swift test --package-path Kelvin/KelvinPassKit', 'run-native-transfer-checks.sh debug', 'run-native-transfer-checks.sh release', 'unittest discover', 'verify_id_release.sh archive'):
            self.assertIn(expected, source)
        for forbidden in ('altool', 'notarytool', 'git push', 'fastlane', 'xcrun upload'):
            self.assertNotIn(forbidden, source)
        existing = (ROOT/'KelvinTests/verify_id_release.sh').read_text()
        self.assertIn('CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO archive', existing)

if __name__ == '__main__': unittest.main()
