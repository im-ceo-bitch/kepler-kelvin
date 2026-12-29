import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    func claimVaultReveal(_ owner: UUID) { vaultRevealOwner = owner }
    func revokeVaultReveal() { if vaultRevealOwner != nil { vaultRevealOwner = nil } }
    // Legacy callers can request online restoration, never enable an offline assistant.
    func setPassOfflineMode(_ enabled: Bool) {
        guard !enabled, !retired, !sessionExpired else { return }
        UserDefaults.standard.removeObject(forKey: "kelvin.vault.offline." + session.account.id)
        resumeScheduledSync()
    }
    func setDocumentIntelligence(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "kelvin.vault.documentAI." + session.account.id)
        documentIntelligenceEnabled = enabled
    }
    func lockVaultAccess() {
        KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear()
        vaultUnlockFlight?.cancel(); vaultUnlockFlight = nil; vaultUnlockID = nil
        invalidateVaultBrowseSnapshot(); vaultAuthorizationEpoch = UUID(); vaultRevealOwner = nil; vaultAuthorized = !vaultFaceIDEnabled
    }
    func awaitActiveAfterAuthentication(_ epoch: UUID) async throws {
        // LocalAuthentication may finish slightly before the system restores .active.
        // Never grant access across a background / protected-data / account transition.
        for _ in 0..<20 {
            try requireVaultSession()
            guard epoch == vaultAuthorizationEpoch, UIApplication.shared.applicationState != .background else { throw KelvinError.denied }
            if UIApplication.shared.applicationState == .active { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw KelvinError.denied
    }
    func authorizeVaultAccess() async throws {
        try requireVaultSession()
        guard vaultFaceIDEnabled, !vaultAuthorized else { try requireInteractiveSession(); return }
        if let current = vaultUnlockFlight { try await current.value; try requireInteractiveSession(); return }
        try requireInteractiveSession()
        let epoch = vaultAuthorizationEpoch, id = UUID()
        let flight = Task { @MainActor [weak self] in
            guard let self else { throw KelvinError.denied }
            defer { if self.vaultUnlockID == id { self.vaultUnlockFlight = nil; self.vaultUnlockID = nil } }
            try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
            try await self.awaitActiveAfterAuthentication(epoch)
            guard self.vaultUnlockID == id, self.vaultAuthorizationEpoch == epoch else { throw KelvinError.denied }
            self.vaultAuthorized = true
            if self.vaultCloudEnabled { self.requestSync(.vaultSync) }
            if self.privateFileSyncEnabled { self.requestSync(.privateFiles) }
        }
        vaultUnlockID = id; vaultUnlockFlight = flight
        try await flight.value
        try requireInteractiveSession()
    }
    func setVaultFaceID(_ enabled: Bool) async throws {
        try requireInteractiveSession()
        guard enabled != vaultFaceIDEnabled else { return }
        guard let operation = beginOperation(.vault) else { throw KelvinError.busy }
        defer { endOperation(operation) }
        let epoch = vaultAuthorizationEpoch
        try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel")); try await awaitActiveAfterAuthentication(epoch)
        guard epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        UserDefaults.standard.set(enabled, forKey: vaultFaceIDKey)
        KelvinThumbnailCache.shared.clear(); KelvinMarkdownCache.shared.clear()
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
