"""Source/registration regressions; real App Intents and SwiftUI require iOS."""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin/App'
INTENTS = (APP / 'KelvinQuickAccessIntents.swift').read_text()
AMBIENT = (APP / 'KelvinAmbientExperience.swift').read_text()
HOST = (APP / 'KelvinRoot.swift').read_text()

class QuickAccessAmbient(unittest.TestCase):
    def test_system_intents_and_protected_input(self):
        self.assertEqual(re.findall(r'@Parameter[^\n]+ var (\w+):', INTENTS), ['mode','question','service','token','saved'])
        self.assertIn('requiresLocalDeviceAuthentication', INTENTS)
        self.assertIn('ShowsSnippetIntent', INTENTS)
        self.assertIn('ShowsSnippetView', INTENTS)
        self.assertIn('Button(intent: KelvinOpenAmbientIntent', INTENTS)
        self.assertIn('$question.requestValue', INTENTS)
        self.assertIn('$service.requestValue', INTENTS)
        self.assertIn('requestConfirmation(actionName: .create', INTENTS)
        self.assertIn('requestConfirmation(actionName: .send', INTENTS)
        self.assertIn('request.account == account', INTENTS)
        self.assertIn('timeIntervalSince(request.created) < 120', INTENTS)
        self.assertIn('LiveActivityIntent', INTENTS)
        self.assertIn('KelvinQuickError.rejectExtensionExecution()', INTENTS)
        for token in ('UserDefaults', 'URLSession', 'SecureField', 'vaultChatReply', 'saveVaultCard'):
            self.assertNotIn(token, INTENTS)

    def test_runtime_authorization_and_save(self):
        runtime = (APP / 'KelvinQuickRuntime.swift').read_text()
        for token in ('SecRandomCopyBytes', 'state.saveVaultCard(', 'quickPermit: permit', 'state.vaultChatReply(', 'state.vaultAuthorizationEpoch == epoch', 'AppleVault.authorizeManagement', 'permit.invalidate()', 'owner === state', 'UIApplication.shared.isProtectedDataAvailable', 'result.token == token', 'result.saved == saved', 'checkConfirmationIdentity', 'prepareSystemQuickState'):
            self.assertIn(token, runtime)
        self.assertLess(runtime.index('state.saveVaultCard('), runtime.index('retainResult("saved"'))
        self.assertIn('PassLocalDialogue.credential(text) == nil', runtime)
        self.assertIn('LocalVaultIntelligence.route(text) == .chat', runtime)
        self.assertNotIn('UserDefaults.standard.set(password', runtime)

    def test_widget_controls_and_activity(self):
        widgets = (ROOT/'Kelvin/QuickWidgets/KelvinQuickWidgets.swift').read_text()
        for token in ('ControlWidgetButton', 'KelvinControlMark', 'KelvinGeneratePasswordIntent', '.accessoryCircular', '.systemSmall', 'ActivityConfiguration', 'DynamicIslandExpandedRegion', 'KelvinSystemAvatar', 'context.isStale'):
            self.assertIn(token, widgets)
        self.assertNotIn('KelvinSessionStore', widgets)
        self.assertNotIn('saveVaultCard', widgets)
        attrs = re.sub(r'//[^\n]*', '', (APP/'KelvinQuickActivityAttributes.swift').read_text())
        self.assertNotIn('password', attrs.lower())
        self.assertNotIn('account', attrs.lower())
        self.assertNotIn('question', attrs.lower())

    def test_two_target_signing(self):
        for name in ('testflight-apple-silicon.yml', 'testflight-intel.yml'):
            source = (ROOT/'.github/workflows'/name).read_text()
            for token in ('KELVIN_WIDGET_PROVISION_PROFILE_BASE64', 'com.kelvin.ac.QuickWidgets', 'KelvinQuickWidgets'):
                self.assertIn(token, source)

    def test_foreground_security_and_review(self):
        self.assertIn('SecureField("Password", text: $secret)', AMBIENT)
        self.assertIn('AppleVault.authorizeManagement', AMBIENT)
        self.assertIn('state.authorizeVaultAccess()', AMBIENT)
        self.assertIn('state.requireInteractiveSession()', AMBIENT)
        self.assertIn('review == text', AMBIENT)
        self.assertIn('state.vaultChatReply(text, model: model', AMBIENT)
        self.assertNotIn('state.appendPrivateChat(', AMBIENT)
        self.assertNotIn('state.appendPrivateChat(', (APP/'KelvinQuickRuntime.swift').read_text())
        shared = (APP/'KelvinStateIntelligence.swift').read_text().split('func vaultChatReply(',1)[1].split('func directReply(',1)[0]
        self.assertIn('defer { endOperation(operation) }', shared)
        self.assertLess(shared.index('try await directReply('), shared.index('try await appendPrivateChat('))
        save = AMBIENT.split('private func save()', 1)[1].split('private func cancelWork()', 1)[0]
        self.assertIn('state.saveVaultCard(', save)
        self.assertNotIn('vaultChatReply', save)
        self.assertIn('privateChat: true', save)
        self.assertLess(save.index('state.saveVaultCard('), save.index('receipt = true'))
        self.assertIn('PassLocalDialogue.credential(text)', AMBIENT)
        self.assertNotIn('LocalVaultIntelligence.route(text)', AMBIENT);self.assertIn('awaitActiveAfterAuthentication(epoch)',AMBIENT)
        self.assertIn('c.allowsNetworkDictation = false', AMBIENT)
        self.assertIn('c.allowPrivateTextSuggestions = false', AMBIENT)

    def test_lifecycle_and_original_avatar(self):
        for token in ('phase == .background { exit() }', 'protectedDataWillBecomeUnavailableNotification', 'state.sessionExpired', 'state.workspace', 'job?.cancel()', 'secret = ""', 'speech.stop()', 'KelvinFormaCollection.load(account:', 'KelvinFormaAvatar(state:', 'accessibilityReduceMotion', 'TimelineView(.animation', 'AngularGradient'):
            self.assertIn(token, AMBIENT)
        self.assertIn('voiceLevel = level', AMBIENT)
        self.assertIn('KelvinAmbientExperience(state: state', HOST)
        self.assertIn('quickRouter.consume(account: state.session.account.id)', HOST)
        self.assertIn('!passNavigationBlocked', HOST)
        self.assertIn('allowsHitTesting(quickMode == nil)', HOST)
        self.assertEqual(HOST.split('private func menuButton',1)[0].count('.tabItem {'),4)

    def test_project_sources_registered_once(self):
        project = (ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
        sources = re.search(r'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = \(([^)]+)\)', project).group(1)
        for name in ('KelvinQuickAccessIntents.swift','KelvinAmbientExperience.swift'):
            ref = re.search(r'([A-F0-9]{24}) = \{ isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "Kelvin/App/'+name+'"', project).group(1)
            builds = re.findall(r'([A-F0-9]{24}) = \{ isa = PBXBuildFile; fileRef = '+ref+';', project)
            self.assertEqual(sum(sources.count(b) for b in builds), 1)
        self.assertEqual(project.count('isa = PBXNativeTarget;'), 3)

if __name__ == '__main__': unittest.main()
