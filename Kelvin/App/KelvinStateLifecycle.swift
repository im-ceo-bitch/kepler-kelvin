import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    // System intents may open an existing local database without creating or syncing an account.
    // No independent store instance if the foreground state is already loaded.
    func prepareSystemQuickState() async throws {
        try requireVaultSession()
        if store != nil { return }
        guard let lease = beginOperation(.startup) else { throw KelvinError.busy }
        defer { endOperation(lease) }
        let path = KelvinAttachments.accountFolder(session.account.id).appendingPathComponent("memory-v1.enc")
        guard FileManager.default.fileExists(atPath: path.path) else { throw KelvinError.denied }
        let loaded = try await dependencies.openStore(session.account.id, vault)
        let spaces = await loaded.workspaces()
        try requireVaultSession()
        let preferred = UserDefaults.standard.string(forKey: "kelvin.quick.workspace." + session.account.id).flatMap(UUID.init(uuidString:))
        guard let selected = preferred.flatMap({ id in spaces.first(where: { $0.id == id })?.id }) ?? (spaces.count == 1 ? spaces.first?.id : nil) else { throw KelvinError.wrongWorkspace }
        let records = try await loaded.records(selected)
        try requireVaultSession()
        workspaces = spaces
        try await setChats(loaded, workspace: selected, preferred: nil)
        try requireVaultSession()
        memories = records
        store = loaded
        initialRestoreComplete = session.isLocal || marker != nil || workspace != nil
    }
    func requestSecureComposer() { secureComposerRequested = true; secureComposerRequest = UUID() }
    func consumeSecureComposerRequest() -> Bool { let requested = secureComposerRequested; secureComposerRequested = false; return requested }
    // Block background sync and mutations for the duration of account management.
    // Keep unsynced encrypted data on ordinary logout; never silently discard it.
    func manageAccount(identity: KelvinIdentity, delete: Bool) async {
        guard !busy, !loading, !identity.working else { return }
        // Cancel/wait for the owned cloud worker before taking the destructive
        // account lease. Never clear keys/files while a sync may still write.
        guard await pauseSyncForExclusiveOperation() else { return }
        defer { resumeAfterExclusiveOperation() }
        guard !busy, !identity.working, !retired, !Task.isCancelled else { return }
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
            KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear()
        }
    }
    func start() async {
        // SwiftUI can mount the root before scene activation. resumeHost()
        // retries on activation or protected-data availability. Neither event
        // is a storage failure, and neither may bypass the session checks.
        guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }
        // A quick action may already have opened the store. A failed selection must
        // be retried using that same handle, rather than silently returning.
        guard bootstrapPhase != .opening, bootstrapPhase != .restoring,
              !(bootstrapPhase == .ready && store != nil && workspace != nil) else { return }
        guard let operation = beginOperation(.startup) else {
            if workspace == nil { bootstrapPhase = .retryRequired }
            return
        }
        bootstrapPhase = .opening
        defer { endOperation(operation) }
        do {
            try requireInteractiveSession()
            let loaded: MemoryStore
            if let existing = store {
                loaded = existing
            } else {
                // Clear abandoned user-confirmed exports, not the Vault.
                let exportRoot = FileManager.default.temporaryDirectory.appendingPathComponent("KelvinUserFileExports", isDirectory: true)
                try? FileManager.default.removeItem(at: exportRoot)
                let vault = self.vault; let account = session.account.id
                loaded = try await dependencies.openStore(account, vault)
                try requireInteractiveSession()
                store = loaded
            }
            // Quick Access can have opened the same store before the root appears.
            // Initialize these preferences for either path.
            privateFileSyncHasKey = (try? vault.privateFileSyncKey()) != nil
            privateFileSyncEnabled = UserDefaults.standard.bool(forKey: privateFilePreference) && privateFileSyncHasKey
            if privateFileSyncEnabled { privateFileSyncStatus = "Ready to sync" }
            privateFileSyncLast = UserDefaults.standard.object(forKey: "kelvin.icloud.privateFiles.last." + session.account.id) as? Date
            if session.isLocal {
                if await loaded.workspaces().isEmpty { _ = try await loaded.createWorkspace("Personal") }
                initialRestoreComplete = true; cloudStatus = "Stored on this device"
                if await reloadSelection(loaded) { cloudSelectionNeedsReload = false }
                try requireInteractiveSession()
                bootstrapPhase = workspace == nil ? .retryRequired : .ready
            } else {
                if await reloadSelection(loaded) { cloudSelectionNeedsReload = false }
                try requireInteractiveSession()
                initialRestoreComplete = marker != nil || workspace != nil
                bootstrapPhase = workspace != nil ? .ready : passOfflineMode ? .retryRequired : .restoring
                endOperation(operation)
                // All automatic sync triggers enter one coalescing coordinator.
                // Existing encrypted local state remains usable offline.
                if passOfflineMode { cloudStatus = "Offline · stored on device" }
                requestAllSync()
            }
        } catch {
            bootstrapPhase = .retryRequired
            guard !Task.isCancelled, !(error is CancellationError),
                  UIApplication.shared.applicationState == .active,
                  UIApplication.shared.isProtectedDataAvailable else { return }
            // Pass and Vault derive their error and Retry action from this
            // phase. A separate alert can outlive a successful retry.
            KelvinDiagnostics.storageOpenFailed()
        }
    }
}
