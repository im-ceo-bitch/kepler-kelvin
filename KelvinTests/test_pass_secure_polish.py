"""Source wiring checks; not a replacement for iOS biometric or UI tests."""
from kelvin_state_source import state_source, feature
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin/App'

class SecurePolish(unittest.TestCase):
    def test_reveal_copy_boundary(self):
        card = (APP/'KelvinVaultItems.swift').read_text().split('struct SecureVaultNativeCard: View {',1)[1].split('struct SecureVaultCapture:',1)[0]
        self.assertIn('guard revealed(field.id)', card)
        self.assertIn('.disabled(!accessible || task != nil)', card)
        self.assertIn('toggle(field, copyOnly: true)', card)
        self.assertLess(card.index('window.complete(token)'), card.index('if copyOnly { await writeAuthorized(secret, field: field.id); return }'))
        write = card.split('private func writeAuthorized(', 1)[1]
        recheck = write.index('forCopy: true')
        paste = write.index('UIPasteboard.general.setItems')
        self.assertLess(recheck, paste)
        for guard in ('guard !Task.isCancelled, accessible', 'state.vaultRevealOwner == owner',
                      'window.permits(field)', 'current.username == value'):
            self.assertIn(guard, write[recheck:paste])
        self.assertLess(card.index('if copyOnly'), card.index('value = secret'))
        self.assertIn('state.vaultRevealOwner == owner, window.permits(field)', card)
        self.assertIn('current.username == value', card)
        self.assertIn('state.vaultRevealOwner == owner', card)
        self.assertIn('.localOnly: true, .expirationDate:', card)
        self.assertEqual(card.count('UIPasteboard.general.setItems'),1)
        self.assertNotIn('URLSession',card)
        self.assertNotIn('directReply',card)
    def test_revocation(self):
        card = (APP/'KelvinVaultItems.swift').read_text().split('struct SecureVaultNativeCard: View {',1)[1].split('struct SecureVaultCapture:',1)[0]
        for event in ['state.workspace', 'state.vaultAuthorized', 'state.vaultCloudGeneration', 'state.vaultRevealOwner', 'state.sessionExpired', 'phase']:
            self.assertIn('.onChange(of: '+event+')',card)
        self.assertIn('protectedDataWillBecomeUnavailableNotification',card)
        self.assertIn('window.reset(); value = nil',card)
        self.assertIn('window.complete(token)',card)
        self.assertIn('.onDisappear { hide() }',card)
    def test_chat_follow_and_lock(self):
        chat = (APP/'KelvinDirectSIWC.swift').read_text()
        self.assertIn('if state.vaultAuthorized { transcript } else { lockedContent }',chat)
        self.assertIn('if state.vaultAuthorized { composer } else { EmptyView() }',chat)
        self.assertIn('if scrollPolicy.shouldFollowLayout { scheduleFollow(proxy)',chat); self.assertIn('cancelFollow();',chat)
        self.assertIn('scrollPolicy.beginUserScroll()',chat)
        self.assertIn('scrollPolicy.endUserScroll()',chat)
        self.assertIn('if !scrollPolicy.nearBottom',chat)
        self.assertIn('scrollPolicy.pauseFollowing()',chat)
        follow=(ROOT/'Kelvin/Core/ExecutionDomain.swift').read_text().split('struct KelvinChatFollowPolicy',1)[1].split('public enum ChatContext',1)[0]
        self.assertIn('followsLatest && !isUserScrolling',follow)
        self.assertIn('if isUserScrolling { followsLatest = value }',follow)
        self.assertIn('guard isUserScrolling else { return }',follow)
        self.assertIn('Chat follow policy:',(ROOT/'KelvinTests/CoreChecks.swift').read_text())
        self.assertIn('cancelSavingFiles(); previewTask?.cancel()',chat)
        cancel=chat.split('private func cancelSavingFiles()',1)[1].split('private func releaseHiddenChat()',1)[0]
        self.assertLess(cancel.index('savingGeneration = UUID()'), cancel.index('savingTask?.cancel()'))
        self.assertIn('localTurn = nil',cancel)
        self.assertIn('scenePhase == .active, state.workspace == w, state.vaultAuthorized',chat)
        self.assertIn('c.allowsNetworkDictation = false',chat)
    def test_retry_refresh_scope(self):
        # Regression for Xcode archive 132747138667: private transcript fallback
        # belongs to persistVaultExchange, not the ordinary retry branch.
        app = state_source()
        reply = app.split('    func reply(', 1)[1].split('    func vaultChatReply(', 1)[0]
        retry = reply.split('try await store.appendAlternative(', 1)[1].split('let user = Message(role: .user, text: text)', 1)[0]
        self.assertIn('try await refresh(w)', retry)
        self.assertIn('scheduleCloudSync()', retry)
        for misplaced in ('if privateChat', 'store.privateTranscript', '[user, linked]'):
            self.assertNotIn(misplaced, retry)
        persist = app.split('    func persistVaultExchange(', 1)[1].split('    func saveVaultCard(', 1)[0]
        self.assertIn('var linked = assistant', persist)
        self.assertIn('if privateChat { passConversation = id }', persist)
        self.assertIn('cloudSelectionNeedsReload = true', persist)
        self.assertLess(persist.index('store.appendVaultExchange'), persist.index('cloudSelectionNeedsReload = true'))
        self.assertLess(persist.index('epoch == vaultAuthorizationEpoch'), persist.index('passConversation = id'))
        self.assertNotIn('vaultMessages + [user, linked]', app)
        self.assertNotIn('store.passTranscript', persist)
        self.assertNotIn('throw error', persist.split('cloudSelectionNeedsReload = true', 1)[1])

    def test_preview_boundary(self):
        source = state_source()
        app = source.split('func loadPassDocument(_ id:',1)[1].split('func listVaultDocuments(',1)[0]
        self.assertIn('let epoch = vaultAuthorizationEpoch',app)
        self.assertIn('try checkTransfer(epoch)',app)
        check = source.split('func checkTransfer(',1)[1].split('func authorizeTransfer(',1)[0]
        self.assertIn('epoch == vaultAuthorizationEpoch',check)
        self.assertIn('UIApplication.shared.applicationState == .active',check)
        card = (APP/'KelvinDirectSIWC.swift').read_text().split('struct KelvinPassDocumentCard: View {',1)[1].split('struct KelvinPassDocumentViewer:',1)[0]
        # The shared preview replaces per-message decoding; assert the new gate.
        self.assertIn('KelvinFilePreview(state: state, workspace: workspace',card)
        self.assertIn('fitImage: true',card)
        preview = (APP/'KelvinFilePreview.swift').read_text()
        self.assertIn('KelvinBackground.run(priority: .utility)',preview)
        self.assertIn('state.kelvinDocumentAuthorizationToken(workspace: workspace) == authorization',preview)
        self.assertIn('phase == .active && token != nil',preview)
        self.assertIn('thumbnailToken == token',preview)
        self.assertIn('protectedDataWillBecomeUnavailableNotification',preview)

if __name__ == '__main__': unittest.main()
