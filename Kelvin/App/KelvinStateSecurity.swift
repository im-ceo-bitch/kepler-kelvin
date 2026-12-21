import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    func claimVaultReveal(_ owner: UUID) { vaultRevealOwner = owner }
    func setPassOfflineMode(_ enabled: Bool) {
        guard !retired, !sessionExpired, enabled != passOfflineMode else { return }
        UserDefaults.standard.set(enabled, forKey: "kelvin.vault.offline." + session.account.id)
        passOfflineMode = enabled
        if enabled {
            suspendScheduledSync()
            PassSIWCAccount.shared.suspendNetwork(owner: session.account.id)
            if !session.isLocal { cloudStatus = "Offline · stored on device" }
            if vaultCloudEnabled { vaultCloudStatus = "Paused" }
            if privateFileSyncEnabled { privateFileSyncStatus = "Paused" }
            if workspace == nil { bootstrapPhase = .retryRequired }
        } else {
            if !session.isLocal { cloudStatus = cloudConflict ? "Sync conflict — local data preserved" : "Not synced" }
            if vaultCloudEnabled { vaultCloudStatus = "Not synced" }
            if privateFileSyncEnabled { privateFileSyncStatus = "Ready to sync" }
            resumeScheduledSync()
        }
    }
    func setDocumentIntelligence(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "kelvin.vault.documentAI." + session.account.id)
        documentIntelligenceEnabled = enabled
    }
    func lockVaultAccess() { invalidateVaultBrowseSnapshot(); vaultAuthorizationEpoch = UUID(); vaultRevealOwner = nil; vaultAuthorized = !vaultFaceIDEnabled }
    func authorizeVaultAccess() async throws {
        try requireInteractiveSession()
        guard vaultFaceIDEnabled, !vaultAuthorized else { return }
        let epoch = vaultAuthorizationEpoch
        try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
        try requireInteractiveSession()
        guard epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        vaultAuthorized = true
        if vaultCloudEnabled { requestSync(.vaultSync) }
        if privateFileSyncEnabled { requestSync(.privateFiles) }
    }
    func setVaultFaceID(_ enabled: Bool) async throws {
        try requireInteractiveSession()
        guard enabled != vaultFaceIDEnabled else { return }
        guard let operation = beginOperation(.vault) else { throw KelvinError.busy }
        defer { endOperation(operation) }
        let epoch = vaultAuthorizationEpoch
        try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel")); try requireInteractiveSession()
        guard epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        UserDefaults.standard.set(enabled, forKey: vaultFaceIDKey)
        invalidateVaultBrowseSnapshot(); vaultFaceIDEnabled = enabled; vaultAuthorizationEpoch = UUID(); vaultRevealOwner = nil; vaultAuthorized = true
    }
    func requireVaultSession() throws {
        try Task.checkCancellation()
        guard !sessionExpired, UIApplication.shared.isProtectedDataAvailable, !retired,
              KelvinSessionStore.read() == session else { throw KelvinError.denied }
    }
    func requireInteractiveSession() throws {
        try requireVaultSession()
        guard UIApplication.shared.applicationState == .active else { throw KelvinError.denied }
    }
}
