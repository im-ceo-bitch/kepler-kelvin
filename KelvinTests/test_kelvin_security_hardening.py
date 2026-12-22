"""Source-level Apple wiring checks; runtime snapshot, Face ID and Keychain QA requires iOS."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
APP=ROOT/'Kelvin/App'
def source(name): return (APP/name).read_text()
class SecurityHardening(unittest.TestCase):
    def test_scene_privacy_window(self):
        s=source('KelvinApp.swift')
        for term in ('UIScene.willDeactivateNotification','UIScene.didEnterBackgroundNotification','UIScene.didActivateNotification','UIScene.didDisconnectNotification','UIWindow(windowScene: scene)','window.isHidden = false','window.isHidden = true','window.isUserInteractionEnabled = false','controller.view.backgroundColor = .black'): self.assertIn(term,s)
        self.assertNotIn('window.makeKeyAndVisible(',s)
    def test_local_logout_first(self):
        s=source('KelvinIdentity.swift');logout=s.split('func logout() async -> Bool',1)[1].split('private func freshSession',1)[0]
        self.assertLess(logout.index('finishSession(current)'),logout.index('await revoke(current.token)'))
        self.assertNotIn('return false',logout.split('finishSession(current)',1)[1]);self.assertIn('Server session revocation could not be confirmed',logout)
        finish=s.split('private func finishSession(',1)[1].split('func logout()',1)[0]
        self.assertLess(finish.index('removeObject(forKey: "kelvin.identity.scope")'),finish.index('session = nil'))
        self.assertNotIn('completePendingDeletion()',finish);self.assertIn('timeout: 5',s.split('private func revoke(',1)[1].split('private func finishSession',1)[0])
    def test_authorization(self):
        s=source('KelvinStateSecurity.swift');self.assertIn('guard !sessionExpired, UIApplication.shared.isProtectedDataAvailable',s);self.assertIn('KelvinSessionStore.read() == session',s);self.assertIn('UIApplication.shared.applicationState == .active',s)
        auth=s.split('func authorizeVaultAccess()',1)[1].split('func setVaultFaceID',1)[0]
        self.assertGreaterEqual(auth.count('try requireInteractiveSession()'),2);self.assertIn('self.vaultAuthorizationEpoch == epoch',auth);self.assertIn('try await self.awaitActiveAfterAuthentication(epoch)',auth);self.assertIn('if let current = vaultUnlockFlight',auth)
        transfer=source('KelvinStateTransfer.swift').split('func authorizeTransfer()',1)[1].split('struct KelvinTransferEvent',1)[0]
        self.assertIn('try requireInteractiveSession()',transfer);self.assertIn('try await awaitActiveAfterAuthentication(epoch)',transfer);self.assertIn('epoch == vaultAuthorizationEpoch',transfer)
    def test_sensitive_drafts_and_stale_reads(self):
        s=source('KelvinVaultItems.swift');lock=s.split('private func lockVault()',1)[1].split('private func hide()',1)[0]
        for term in ('secret = ""','username = ""','title = ""','adding = false','previewDocument = nil','authorizedEpoch = nil','entryTask?.cancel()','reloadGeneration = UUID()','hide()'):self.assertIn(term,lock)
        self.assertIn('protectedDataWillBecomeUnavailableNotification)) { _ in lockVault() }',s)
        self.assertIn('attached && rootActive && scenePhase == .active',s)
        self.assertIn('state.vaultAuthorized && !state.sessionExpired',s)
        snapshot=source('KelvinStateVault.swift').split('struct KelvinVaultBrowseSnapshot:',1)[1].split('struct KelvinVaultBrowseFlight',1)[0]
        for term in ('[VaultItemSummary]','[VaultDocumentSummary]'): self.assertIn(term,snapshot)
        for forbidden in ('Data','[VaultItem]','[VaultDocument]','secret','Codable'): self.assertNotIn(forbidden,snapshot)
        cache=source('KelvinStateVault.swift').split('func visibleVaultBrowseSnapshot(',1)[1].split('func loadVaultBrowseSnapshot',1)[0]
        for term in ('workspace == w','vaultAuthorized','!sessionExpired','!retired','UIApplication.shared.isProtectedDataAvailable','snapshot.key.matchesScope'):self.assertIn(term,cache)
        security=source('KelvinStateSecurity.swift')
        self.assertIn('vaultUnlockFlight?.cancel()',security);self.assertIn('invalidateVaultBrowseSnapshot(); vaultAuthorizationEpoch = UUID()',security)
        self.assertIn('invalidateVaultBrowseSnapshot(); vaultFaceIDEnabled = enabled',security)
        reload=s.split('private func reload(force:',1)[1].split('private func semanticSearch()',1)[0]
        self.assertIn('reloadGeneration == reloadID, browseLoadKey == key',reload)
        self.assertIn('guard !Task.isCancelled, unlocked',reload)
    def test_ai_boundary(self):
        s=source('KelvinStateIntelligence.swift').split('func directReply(',1)[1].split('private func projectedVaultDialogue',1)[0]
        self.assertLess(s.index('let latestSecrets = try await vault.protectedValues()'),s.index('account.ask('));self.assertIn('try TrustEngine.rejectSecrets([text], protectedValues: latestSecrets)',s);self.assertIn('guard workspace == w, !passOfflineMode',s)
        provider=source('PassSIWC.swift')
        ask=provider.split('func ask(model:',1)[1].split('func signOut()',1)[0]
        self.assertNotIn('kelvin.vault.offline.',ask);self.assertLess(ask.index('let context = try context()'),ask.index('try await fresh(context)'))
        self.assertLess(ask.index('try await fresh(context)'),ask.index('try requireOnline(context)'))
        self.assertLess(ask.index('try requireOnline(context)'),ask.index('self.response(prompt'))
        response=provider.split('private func response(',1)[1].split('func verify(',1)[0]
        self.assertLess(response.index('try requireOnline(context)'),response.index('PassSIWCInferenceTransport.execute'))
        self.assertGreater(response.rindex('try requireOnline(context)'),response.index('PassSIWCInferenceTransport.execute'))
    def test_keychain_and_auth_context(self):
        s=(ROOT/'Kelvin/Sources/KelvinEngine/AppleVault.swift').read_text();self.assertIn('kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly',s)
        auth=s.split('public static func authorizeManagement(',1)[1].split('private func itemAccount',1)[0];self.assertIn('defer { context.invalidate() }',auth);self.assertEqual(auth.count('Task.checkCancellation()'),2);self.assertIn('touchIDAuthenticationAllowableReuseDuration = 0',auth)
if __name__=='__main__':unittest.main()
