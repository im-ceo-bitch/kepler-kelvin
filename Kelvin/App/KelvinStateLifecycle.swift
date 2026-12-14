import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    func requestSecureComposer() { secureComposerRequested = true; secureComposerRequest = UUID() }
    func consumeSecureComposerRequest() -> Bool { let requested = secureComposerRequested; secureComposerRequested = false; return requested }
    // Block background sync and mutations for the duration of account management.
    // Keep unsynced encrypted data on ordinary logout; never silently discard it.
    func manageAccount(identity: KelvinIdentity, delete: Bool) async {
        guard !busy, !vaultCloudBusy, !loading, !identity.working else { return }
        guard let operation = beginOperation(.account) else { return }
        defer { endOperation(operation) }
        let completed: Bool
        if delete { completed = await identity.deleteCloudAccount() }
        else { completed = await identity.logout() }
        if completed {
            retireOperations()
            if delete { UserDefaults.standard.removeObject(forKey: transferHistoryKey) }
            vaultAuthorizationEpoch = UUID(); vaultRevealOwner = nil; vaultAuthorized = false
            store = nil; initialRestoreComplete = false
            KelvinMarkdownCache.shared.clear()
        }
    }
    func start() async {
        guard store == nil, let operation = beginOperation(.startup) else { return }
        defer { endOperation(operation) }
        do {
            // Clear abandoned user-confirmed exports from a previous process, not the Vault.
            let exportRoot = FileManager.default.temporaryDirectory.appendingPathComponent("KelvinUserFileExports", isDirectory: true)
            try? FileManager.default.removeItem(at: exportRoot)
            let vault = self.vault; let account = session.account.id
            let openStore = dependencies.openStore
            let loaded = try await openStore(account, vault)
            try Task.checkCancellation()
            guard KelvinSessionStore.read() == session else { throw KelvinError.denied }
            store = loaded
            privateFileSyncHasKey = (try? vault.privateFileSyncKey()) != nil
            privateFileSyncEnabled = UserDefaults.standard.bool(forKey: privateFilePreference) && privateFileSyncHasKey
            if privateFileSyncEnabled { privateFileSyncStatus = "Ready to sync" }
            privateFileSyncLast = UserDefaults.standard.object(forKey: "kelvin.icloud.privateFiles.last." + session.account.id) as? Date

            if session.isLocal {
                if await loaded.workspaces().isEmpty { _ = try await loaded.createWorkspace("Personal") }
                initialRestoreComplete = true; cloudStatus = "Stored on this device"
                await reloadSelection(loaded)
            } else {
                await reloadSelection(loaded)
                if workspace == nil { endOperation(operation); await syncCloud(); await refreshVaultCloud() }
                else { initialRestoreComplete = marker != nil; endOperation(operation); Task { @MainActor [weak self] in await self?.syncCloud(); await self?.refreshVaultCloud() } }
            }
        } catch {
            if !Task.isCancelled, !(error is CancellationError) { KelvinDiagnostics.storageOpenFailed() }
            status = KelvinLanguage.text("Unable to open local memory") + ": " + error.localizedDescription
        }
    }
}
