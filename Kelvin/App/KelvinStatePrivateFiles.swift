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
        try checkTransfer(epoch)
        guard let operation = beginOperation(.privateFiles) else { throw KelvinError.busy }
        defer { endOperation(operation) }
        let root = try KelvinVaultCrypto.root(code)
        if let old = try vault.privateFileSyncKey(), old != root { throw KelvinError.denied }
        let remoteAccount: KelvinAccount = try await KelvinCloudAPI.request("me", token: session.token)
        guard remoteAccount.id == session.account.id else { throw KelvinError.denied }
        try checkTransfer(epoch)
        let engine = KelvinPrivateFileSync(root: root, account: session.account.id, vault: vault)
        try await engine.verifyRoot(create: create)
        try checkTransfer(epoch)
        guard !passOfflineMode else { throw KelvinError.denied }
        try vault.savePrivateFileSyncKey(root)
        privateFileSyncHasKey = true
        UserDefaults.standard.set(true, forKey: privateFilePreference)
        privateFileSyncEnabled = true
        privateFileSyncStatus = "Ready to sync"
    }
    private func checkFileSync(_ epoch: UUID) throws {
        try checkTransfer(epoch)
        guard privateFileSyncEnabled, !passOfflineMode else { throw KelvinError.denied }
    }
    func syncPrivateFiles(interactive: Bool = false) async {
        guard privateFileSyncEnabled, !session.isLocal, !passOfflineMode, !sessionExpired,
              !busy, !privateFileSyncBusy, !workspaces.isEmpty, UIApplication.shared.applicationState == .active else { return }
        if !interactive, let lastPrivateFileAttempt, Date().timeIntervalSince(lastPrivateFileAttempt) < 300 { return }
        do {
            if interactive { try await authorizeVaultAccess() }
            guard !busy, !privateFileSyncBusy, vaultAuthorized else { return }
            let epoch = vaultAuthorizationEpoch
            try checkTransfer(epoch)
            guard let operation = beginOperation(.privateFiles) else { return }; lastPrivateFileAttempt = Date()
            privateFileSyncStatus = "Syncing encrypted files…"
            defer { endOperation(operation); vaultDocumentGeneration += 1 }
            guard let root = try vault.privateFileSyncKey() else { throw KelvinError.noCredential }
            let remoteAccount: KelvinAccount = try await KelvinCloudAPI.request("me", token: session.token)
            guard remoteAccount.id == session.account.id else { throw KelvinError.denied }
            let engine = KelvinPrivateFileSync(root: root, account: session.account.id, vault: vault)
            try await engine.verifyRoot(create: false)
            try checkFileSync(epoch)
            let ids = workspaces.map(\.id)
            let count = try await engine.run(workspaces: ids) { [weak self] in
                guard let self else { throw KelvinError.denied }
                try await self.checkFileSync(epoch)
            }
            try checkFileSync(epoch)
            let date = Date()
            privateFileSyncCount = count; privateFileSyncLast = date
            UserDefaults.standard.set(date, forKey: "kelvin.icloud.privateFiles.last." + session.account.id)
            privateFileSyncStatus = "Encrypted files synced"
        } catch let failure as KelvinCloudError where failure.status == 401 {
            sessionExpired = true; privateFileSyncStatus = "Session revoked"
        } catch {
            privateFileSyncStatus = "iCloud sync failed — local data preserved"
        }
    }
}
