import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    func checkTransfer(_ epoch: UUID) throws {
        try requireVaultSession()
        guard vaultAuthorized, epoch == vaultAuthorizationEpoch,
              UIApplication.shared.applicationState == .active, !sessionExpired else { throw KelvinError.denied }
    }
    func authorizeTransfer() async throws -> UUID {
        try requireInteractiveSession()
        let epoch = vaultAuthorizationEpoch
        try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
        try await awaitActiveAfterAuthentication(epoch)
        guard epoch == vaultAuthorizationEpoch, UIApplication.shared.applicationState == .active, !sessionExpired else { throw KelvinError.denied }
        vaultAuthorized = true
        return epoch
    }
    // Account-scoped local operation history. Never contains filenames, passwords, keys or record titles.
    struct KelvinTransferEvent: Codable, Identifiable {
        enum Kind: String, Codable {
            case export, imported, created
            var title: String {
                switch self { case .export: return "Encrypted export"; case .imported: return "Record import"; case .created: return "Document created" }
            }
            var symbol: String {
                switch self { case .export: return "arrow.up.doc"; case .imported: return "arrow.down.doc"; case .created: return "doc.badge.plus" }
            }
        }
        let id: UUID
        let date: Date
        let kind: Kind
    }
    var transferHistoryKey: String { "kelvin.transfer.history.v1." + session.account.id }
    var kelvinTransferHistory: [KelvinTransferEvent] {
        guard let bytes = UserDefaults.standard.data(forKey: transferHistoryKey), bytes.count <= 64 * 1024,
              let entries = try? JSONDecoder().decode([KelvinTransferEvent].self, from: bytes) else { return [] }
        return Array(entries.prefix(50))
    }
    func recordKelvinTransfer(_ kind: KelvinTransferEvent.Kind) {
        guard !sessionExpired, KelvinSessionStore.read() == session else { return }
        let entries = Array(([KelvinTransferEvent(id: UUID(), date: Date(), kind: kind)] + kelvinTransferHistory).prefix(50))
        if let bytes = try? JSONEncoder().encode(entries) { objectWillChange.send(); UserDefaults.standard.set(bytes, forKey: transferHistoryKey) }
    }
    // Export exactly the selected credential cards in the active workspace.
    func createVaultKelvinPass(ids: Set<UUID>, workspace w: UUID, title: String, filename: String, password: String, recoveryKey: String? = nil) async throws {
        guard workspace == w, !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        let name = try KelvinVaultProjection.filename(filename)
        let epoch = try await authorizeTransfer()
        guard workspace == w, !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        try checkTransfer(epoch)
        guard let operation = beginOperation(.transfer) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let localVault = vault
        let encrypted = try await Task.detached(priority: .userInitiated) {
            let items = try localVault.selectedItems(ids, workspace: w)
            let document = try KelvinNativeTransfer.document(title: title, items: items)
            return try KelvinPassSecurityEngine.seal(document, password: password, recoveryKey: recoveryKey, kdf: .pbkdf2SHA256)
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        guard workspace == w, !privateFileSyncBusy else { throw KelvinError.denied }
        let document = try VaultDocument(workspace: w, title: name, mediaType: KelvinVaultProjection.mimeType, bytes: encrypted)
        try vault.addDocument(document); vaultDocumentGeneration += 1; recordKelvinTransfer(.created)
    }
    func renameVaultKelvinPass(_ id: UUID, workspace w: UUID, filename: String) async throws {
        guard workspace == w, !busy, !privateFileSyncBusy else { throw KelvinError.busy }
        let name = try KelvinVaultProjection.filename(filename)
        let epoch = try await authorizeTransfer()
        try checkTransfer(epoch)
        guard workspace == w, !busy, !privateFileSyncBusy else { throw KelvinError.busy }
        let document = try vault.revealDocument(id, workspace: w)
        guard KelvinVaultProjection.claims(document.bytes) else { throw KelvinError.invalidInput }
        _ = try KelvinPassEnvelope.decode(document.bytes)
        // Only the external filename changes. The encrypted payload and manifest remain byte-identical.
        try vault.renameDocument(id, workspace: w, title: name); vaultDocumentGeneration += 1
    }
    // Block 02: shared engine entry points for the future Document Viewer / Transfer UI.
    // No document is stored in chat state. Callers must discard unlocked documents on lock/background.
    func sealKelvinPassDocument(_ document: KelvinPassKit.KelvinDocument, password: String, recoveryKey: String? = nil) async throws -> Data {
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        let epoch = try await authorizeTransfer()
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        try checkTransfer(epoch)
        guard let operation = beginOperation(.transfer) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let bytes = try await Task.detached(priority: .userInitiated) {
            try KelvinPassSecurityEngine.seal(document, password: password, recoveryKey: recoveryKey, kdf: .pbkdf2SHA256)
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        return bytes
    }
    func openKelvinPassDocument(_ bytes: Data, password: String? = nil, recoveryKey: String? = nil) async throws -> KelvinPassKit.KelvinDocument {
        guard (password == nil) != (recoveryKey == nil) else { throw KelvinError.invalidInput }
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        let epoch = try await authorizeTransfer()
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        try checkTransfer(epoch)
        guard let operation = beginOperation(.transfer) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let document = try await Task.detached(priority: .userInitiated) {
            if let password { return try KelvinPassSecurityEngine.open(bytes, password: password) }
            guard let recoveryKey else { throw KelvinError.invalidInput }
            return try KelvinPassSecurityEngine.recover(bytes, recoveryKey: recoveryKey)
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        return document
    }
    // Block 03: authenticated presentation for the native renderer. Viewer (Block 05)
    // must drop the presentation on vault/session lock and honor renderer onLock.
    // Block 05: revalidate the host authorization independently of the document password.
    func kelvinDocumentAuthorizationToken(workspace w: UUID) -> UUID? {
        guard workspace == w, (try? checkTransfer(vaultAuthorizationEpoch)) != nil else { return nil }
        return vaultAuthorizationEpoch
    }
    func openKelvinPassPresentation(_ bytes: Data, password: String? = nil, recoveryKey: String? = nil) async throws -> KelvinDocumentPresentation {
        guard (password == nil) != (recoveryKey == nil) else { throw KelvinError.invalidInput }
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        let epoch = try await authorizeTransfer()
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        try checkTransfer(epoch)
        guard let operation = beginOperation(.transfer) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let presentation = try await Task.detached(priority: .userInitiated) {
            let authenticated: KelvinAuthenticatedDocument
            if let password { authenticated = try KelvinPassSecurityEngine.openForRendering(bytes, password: password) }
            else if let recoveryKey { authenticated = try KelvinPassSecurityEngine.recoverForRendering(bytes, recoveryKey: recoveryKey) }
            else { throw KelvinError.invalidInput }
            return try KelvinDocumentPresentation(authenticated)
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        return presentation
    }
    // The review count must come from exactly the snapshot we seal. Do not
    // estimate it from the selected space or read the Keychain twice.
    func exportWallet(password: String, recoveryKey: String? = nil) async throws -> (bytes: Data, count: Int, epoch: UUID) {
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        let epoch = try await authorizeTransfer()
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        try checkTransfer(epoch)
        guard let operation = beginOperation(.transfer) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let localVault = vault
        let result = try await Task.detached(priority: .userInitiated) {
            let snapshot = try localVault.cloudSnapshot()
            let document = try KelvinNativeTransfer.document(title: "Kelvin Wallet", items: snapshot.items)
            let sealed = try KelvinPassSecurityEngine.seal(document, password: password, recoveryKey: recoveryKey, kdf: .pbkdf2SHA256)
            guard sealed.count <= VaultDocument.maximumBytes else { throw KelvinError.budgetExceeded }
            return (sealed, snapshot.items.count)
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        return (result.0, result.1, epoch)
    }
    // Preview and commit use the authorization epoch of an already authenticated document.
    // No second biometric prompt while the decrypted renderer is visible.
    func previewKelvinImport(_ presentation: KelvinDocumentPresentation, ids: Set<UUID>, target: UUID, token: UUID) throws -> KelvinNativeTransfer.Plan {
        try checkTransfer(token)
        guard workspace == target, !busy, !vaultCloudBusy, !privateFileSyncBusy, !ids.isEmpty else { throw KelvinError.busy }
        let records = presentation.recordOrder.filter { ids.contains($0) }.compactMap { presentation.record($0) }
        guard records.count == ids.count else { throw KelvinError.invalidInput }
        return try KelvinNativeTransfer.plan(records: records, local: vault.cloudSnapshot(), workspaces: Set(workspaces.map(\.id)), fallback: target)
    }
    func commitKelvinImport(_ plan: KelvinNativeTransfer.Plan, target: UUID, token: UUID) throws -> Int {
        try checkTransfer(token)
        guard workspace == target, !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        guard let operation = beginOperation(.transfer) else { throw KelvinError.busy }; defer { endOperation(operation) }
        do { try vault.applyPortableImport(plan) }
        catch { vaultCloudGeneration += 1; throw error }
        scheduleVaultSync()
        if plan.report.added > 0 { recordKelvinTransfer(.imported) }
        return plan.report.added
    }
    // Legacy .pass import remains supported and additive; conflicts reject the legacy operation.
    func importWallet(data: Data, password: String) async throws -> Int {
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy, let target = workspace else { throw KelvinError.busy }
        let epoch = try await authorizeTransfer()
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy, target == workspace else { throw KelvinError.busy }
        try checkTransfer(epoch)
        guard let operation = beginOperation(.transfer) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let payload = try await Task.detached(priority: .userInitiated) {
            let decoded = try KelvinLegacyArchive.decode(KelvinWalletPayload.self, from: data, password: password)
            _ = try decoded.checked(); return decoded
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        let local = try vault.cloudSnapshot()
        let merged = try payload.merging(into: local, workspaces: Set(workspaces.map(\.id)), fallback: target)
        let plan = KelvinNativeTransfer.Plan(baseline: local, result: merged, report: .init(added: merged.items.count - local.items.count))
        do { try vault.applyPortableImport(plan) }
        catch { vaultCloudGeneration += 1; throw error }
        scheduleVaultSync(); if plan.report.added > 0 { recordKelvinTransfer(.imported) }; return plan.report.added
    }
}
