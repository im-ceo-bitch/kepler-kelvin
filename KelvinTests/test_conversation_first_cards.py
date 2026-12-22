"""Source boundary regression checks; runtime Swift/device tests remain required."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
APP=ROOT/'Kelvin/App'
CORE=(ROOT/'Kelvin/Core/ExecutionDomain.swift').read_text()
CHAT=(APP/'KelvinDirectSIWC.swift').read_text()
STATE=(APP/'KelvinStateVault.swift').read_text()
INTELLIGENCE=(APP/'KelvinStateIntelligence.swift').read_text()
class ConversationFirstCards(unittest.TestCase):
    def test_serialization_boundary(self):
        prompt=CORE.split('enum ProtectedDescriptionInference {',1)[1].split('static func metadata(',1)[0]
        self.assertIn('struct Input: Encodable { let description: String }',prompt)
        self.assertIn('Input(description: description)',prompt)
        for forbidden in ('VaultItem','stagedValues','localLabels','OCR','vaultMessages','UUID','[VaultSecretField]'):
            self.assertNotIn(forbidden,prompt)
        classify=STATE.split('func classifyProtectedDescriptionOnline(',1)[1].split('private func authorizeProtectedDescriptionScope(',1)[0]
        self.assertLess(classify.index('PassCloudPrivacy.permits(description, secrets: secrets)'),classify.index('directReply(prompt,'))
        self.assertLess(classify.index('TrustEngine.rejectSecrets([prompt]'),classify.index('directReply(prompt,'))
        self.assertIn('ProtectedDescriptionInference.prompt(description, language:',classify)
        self.assertIn('metadata(answer, localLabels: labels)',classify)
        self.assertIn('try checkTransfer(epoch)',classify)
        self.assertEqual(classify.count('directReply('),1)
    def test_save_is_local_and_commit_precedes_success(self):
        save=CHAT.split('private func saveProtected(_ text: String)',1)[1].split('private func send(',1)[0]
        self.assertIn('let model = verified',save)
        self.assertNotIn('classifyVaultCard(',save)
        self.assertIn('inferPassAttachmentTopic(text',save)
        self.assertIn('classifyProtectedDescriptionOnline(text',save)
        self.assertIn('protectedAttachmentCount: secure.fields.count',save)
        self.assertIn('requestID: id',save)
        self.assertLess(save.index('state.saveVaultCard('),save.index('secure.clearDraft()'))
        self.assertLess(save.index('state.saveVaultCard('),save.index('notificationOccurred(.success)'))
        self.assertIn('generation == id, state.workspace == w',save)
    def test_consent_and_context_isolation(self):
        self.assertIn('if directHistorySince == nil',CHAT)
        self.assertIn('if let submission { submitOnline(submission) }',CHAT)
        self.assertIn('kelvin.pass.directConsent.v2.',CHAT)
        self.assertIn('disableDirectChat()',CHAT)
        context=CORE.split('enum PassDirectContext {',1)[1].split('enum ProtectedDescriptionInference',1)[0]
        self.assertIn('GlobalContextSelection.safeHistory(history)',context)
        self.assertIn('passContextApproved == true && $0.date >= since',context)
        reply=INTELLIGENCE.split('func vaultChatReply(',1)[1].split('func directReply(',1)[0]
        self.assertIn('approvedHistorySince != nil && quickPermit == nil',reply)
        self.assertIn('onlinePlan(text:',reply)
        self.assertIn('selected.map(\\.description)',reply)
        self.assertIn('contextApproved: approvedHistorySince != nil && quickPermit == nil',reply)
