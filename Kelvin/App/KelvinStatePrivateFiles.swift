import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    func disablePrivateFileSync() {
        guard !privateFileSyncBusy else { return }
        privateFileSyncEnabled = false
        UserDefaults.standard.set(false, forKey: privateFilePreference)
        privateFileSyncStatus = "Paused"
    }
    func resumePrivateFileSync() async throws {
        guard let root = try vault.privateFileSyncKey() else { throw KelvinError.noCredential }
        try await configurePrivateFileSync(code: "KVC1-" + kelvinBase64(root), create: false)
    }
    func configurePrivateFileSync(code: String, create: Bool) async throws {
        guard !session.isLocal, !passOfflineMode, !busy, !privateFileSyncBusy else { throw KelvinError.denied }
        let epoch = try await authorizeTransfer()
        guard !busy, !privateFileSyncBusy, !passOfflineMode else { throw KelvinError.busy }
        guard await pauseSyncForExclusiveOperation() else { throw KelvinError.busy }
        defer { resumeAfterExclusiveOperation() }
        try checkFileSetup(epoch)
        guard !busy else { throw KelvinError.busy }
        guard let operation = beginOperation(.privateFiles) else { throw KelvinError.busy }
        defer { endOperation(operation) }
        let root = try KelvinVaultCrypto.root(code)
        if let old = try vault.privateFileSyncKey(), old != root { throw KelvinError.denied }
        let remoteAccount: KelvinAccount = try await KelvinCloudAPI.request("me", token: session.token)
        guard remoteAccount.id == session.account.id else { throw KelvinError.denied }
        try checkTransfer(epoch)
        let engine = KelvinPrivateFileSync(root: root, account: session.account.id, vault: vault)
        try await engine.verifyRoot(create: create) { [weak self] in
            guard let self else { throw CancellationError() }
            try await self.checkFileSetup(epoch)
        }
        try checkTransfer(epoch)
        guard !passOfflineMode else { throw KelvinError.denied }
        try vault.savePrivateFileSyncKey(root)
        privateFileSyncHasKey = true
        UserDefaults.standard.set(true, forKey: privateFilePreference)
        privateFileSyncEnabled = true
        privateFileSyncStatus = "Ready to sync"
    }
    private func checkFileSetup(_ epoch: UUID) throws {
        try checkTransfer(epoch)
        guard !passOfflineMode else { throw CancellationError() }
    }
    private func checkFileSync(_ epoch: UUID) throws {
        try checkTransfer(epoch)
        guard privateFileSyncEnabled, !passOfflineMode else { throw KelvinError.denied }
    }
    func syncPrivateFiles(interactive: Bool = false) async {
        guard privateFileSyncEnabled, !session.isLocal, !passOfflineMode, !sessionExpired,
              !workspaces.isEmpty else { return }
        if interactive {
            do { try await authorizeVaultAccess() }
            catch { if !Task.isCancelled { privateFileSyncStatus = "Paused" }; return }
        }
        guard vaultAuthorized else { return }
        await runSync(.privateFiles) { flight in
            await self.performPrivateFileSync(flight)
        }
    }
    private func performPrivateFileSync(_ flight: KelvinOperationLease) async -> KelvinSyncOutcome {
        let epoch = vaultAuthorizationEpoch
        do {
            try requireSyncFlight(flight)
            try checkFileSync(epoch)
            lastPrivateFileAttempt = Date()
            privateFileSyncStatus = "Syncing encrypted files…"
            guard let root = try vault.privateFileSyncKey() else { throw KelvinError.noCredential }
            let remoteAccount: KelvinAccount = try await KelvinCloudAPI.request("me", token: session.token)
            try requireSyncFlight(flight)
            try checkFileSync(epoch)
            guard remoteAccount.id == session.account.id else { throw KelvinError.denied }
            let engine = KelvinPrivateFileSync(root: root, account: session.account.id, vault: vault)
            let ids = workspaces.map(\.id)
            let check: @Sendable () async throws -> Void = { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.checkFileFlight(flight, epoch: epoch, workspaces: ids)
            }
            try await engine.verifyRoot(create: false, check: check)
            try requireSyncFlight(flight)
            try checkFileSync(epoch)
            // The ledger excludes document writers for this flight. Local reads and
            // normal chat retain their own access; the network no longer owns busy.
            let count = try await engine.run(workspaces: ids, check: check, changed: { [weak self] in
                await self?.privateFilesChanged()
            })
            try requireSyncFlight(flight)
            try checkFileSync(epoch)
            let date = Date()
            privateFileSyncCount = count; privateFileSyncLast = date
            UserDefaults.standard.set(date, forKey: "kelvin.icloud.privateFiles.last." + session.account.id)
            privateFileSyncStatus = "Encrypted files synced"
            return .success
        } catch let failure as KelvinCloudError where failure.status == 401 {
            if Task.isCancelled { return .deferred }
            sessionExpired = true; privateFileSyncStatus = "Session revoked"; return .blocked
        } catch is CancellationError { return .deferred }
        catch is KelvinSyncDeferred { privateFileSyncStatus = "Not synced"; return .deferred }
        catch {
            if Task.isCancelled { return .deferred }
            privateFileSyncStatus = "iCloud sync failed — local data preserved"
            return .retry
        }
    }
    private func checkFileFlight(_ flight: KelvinOperationLease, epoch: UUID, workspaces ids: [UUID]) throws {
        try requireSyncFlight(flight)
        try checkFileSync(epoch)
        guard workspaces.map(\.id) == ids else { throw KelvinSyncDeferred.foreground }
    }
    private func privateFilesChanged() {
        // Partial authenticated installs/deletions can survive interruption.
        // Always invalidate summaries before another view read; never persist data here.
        if !retired { vaultDocumentGeneration += 1 }
    }
}
