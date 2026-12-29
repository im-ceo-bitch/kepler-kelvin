import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    func organizePassDocuments(_ ids: Set<UUID>? = nil, workspace w: UUID, model: String? = nil) async throws {
        guard !busy, !privateFileSyncBusy, workspace == w else { throw KelvinError.denied }
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }
        var changed = false
        defer { endOperation(operation); if changed { vaultDocumentGeneration += 1 } }
        try await authorizeVaultAccess()
        let epoch = vaultAuthorizationEpoch, revision = vaultDocumentGeneration, localVault = vault
        let documents = try await loadPassDocuments(workspace: w)
        let changes = try await KelvinBackground.run {
            let options: [(String, VaultDocumentCategory)] = [("passport", .identity), ("recovery", .recovery),
                ("ticket", .travel), ("invoice", .finance), ("finance", .finance), ("work", .work), ("personal", .personal)]
            let terms = options.map { (LocalVaultIntelligence.searchTerms($0.0), $0.1) }
            var output = [(UUID, VaultDocumentCategory)]()
            for doc in documents where doc.category == nil && (ids?.contains(doc.id) ?? true) {
                try Task.checkCancellation()
                let fields = [doc.title, doc.cardTitle ?? "", doc.caption ?? ""]
                let words = Set(LocalVaultIntelligence.words(fields.joined(separator: " ")))
                let matches = Set(terms.filter { LocalVaultIntelligence.score($0.0, matching: words) > 0 }.map { $0.1 })
                let category = matches.count == 1 ? (matches.first ?? doc.resolvedCategory) : doc.resolvedCategory
                output.append((doc.id, category))
            }
            return output
        }
        for (id, category) in changes {
            try checkTransfer(epoch)
            guard workspace == w, !privateFileSyncBusy, revision == vaultDocumentGeneration else { throw KelvinError.denied }
            try await KelvinBackground.run { try localVault.categorizeDocument(id, workspace: w, category: category) }
            changed = true
        }
        try checkTransfer(epoch)
        guard workspace == w, revision == vaultDocumentGeneration else { throw KelvinError.denied }
    }
    func setPassDocumentCategory(_ id: UUID, workspace w: UUID, category: VaultDocumentCategory) async throws {
        guard !busy, !privateFileSyncBusy, workspace == w else { throw KelvinError.denied }
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }
        defer { endOperation(operation) }
        let epoch = vaultAuthorizationEpoch, localVault = vault
        try await authorizeVaultAccess()
        try checkTransfer(epoch)
        guard workspace == w, !privateFileSyncBusy else { throw KelvinError.denied }
        try await KelvinBackground.run { try localVault.categorizeDocument(id, workspace: w, category: category) }
        vaultDocumentGeneration += 1
    }
    func searchPassDocuments(_ query: String, workspace w: UUID, model: String?) async throws -> [VaultDocumentSummary] {
        let epoch = vaultAuthorizationEpoch, revision = vaultDocumentGeneration
        let documents = try await loadPassDocuments(workspace: w)
        let result = try await KelvinBackground.run { LocalVaultSearch.documents(documents, query: query) }
        try checkTransfer(epoch)
        guard workspace == w, vaultDocumentGeneration == revision else { throw KelvinError.denied }
        return result
    }
    func savePassDocumentExchange(_ values: [VaultDocument], description: String, workspace w: UUID, topic: PassOnlineTopic? = nil, requestID: UUID = UUID()) async throws {
        guard !busy, workspace == w, store != nil, !values.isEmpty, values.allSatisfy({ $0.workspaceID == w }) else { throw KelvinError.denied }
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }; defer { endOperation(operation); vaultDocumentGeneration += 1 }
        let epoch = vaultAuthorizationEpoch
        try await authorizeVaultAccess(); try checkTransfer(epoch)
        guard workspace == w else { throw KelvinError.denied }
        let localVault = vault
        try TrustEngine.rejectSecrets([description] + [topic?.title, topic?.recordTitle].compactMap { $0 }, protectedValues: try await localVault.protectedValues())
        try checkTransfer(epoch)
        guard workspace == w else { throw KelvinError.denied }
        let protectedDocuments = values.map { value in
            var document = value
            document.excludesOnlineContext = true
            return document
        }
        try await Task.detached(priority: .userInitiated) { try localVault.addDocuments(protectedDocuments) }.value
        do {
            try Task.checkCancellation(); try checkTransfer(epoch)
            guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
            let heading = topic?.recordTitle ?? values.first?.cardTitle ?? values.first?.title ?? KelvinLanguage.text("Attachments")
            let user = Message(id: requestID, role: .user, text: description.isEmpty ? KelvinLanguage.text("Attachments") : description)
            var assistant = Message(role: .assistant, text: KelvinLanguage.format("Saved in Vault: %@.", heading))
            assistant.passTopicID = topic?.id; assistant.passTopicTitle = topic?.title
            assistant.passOperation = .savedDocuments; assistant.vaultDocumentIDs = values.map(\.id); assistant.replyToID = user.id
            // Commit before publishing success. Refresh failure must never cause a duplicate retry.
            try await persistVaultExchange(user, assistant, workspace: w, privateChat: true, preferredTitle: values.count == 1 ? values.first?.summary.title : nil)
        } catch {
            // Separate encrypted file and transcript stores cannot share a single transaction.
            // Compensate on a known failure; a process crash can still leave a recoverable orphan.
            let ids = values.map(\.id)
            await Task.detached(priority: .utility) { for id in ids { try? localVault.removeDocument(id, workspace: w, markForSync: false) } }.value
            throw error
        }
    }

    func loadPassDocuments(workspace w: UUID) async throws -> [VaultDocumentSummary] {
        try requireVaultSession(); guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
        let localVault = vault; let epoch = vaultAuthorizationEpoch
        let key = vaultBrowseKey(workspace: w)
        let result: [VaultDocumentSummary]
        if let flight = vaultBrowseFlight, flight.key == key {
            result = try await flight.task.value.documents
        } else if let snapshot = vaultBrowseSnapshot, snapshot.key == key {
            result = snapshot.documents
        } else {
            result = try await KelvinBackground.run { try localVault.listDocuments(workspace: w) }
        }
        try Task.checkCancellation(); try checkTransfer(epoch)
        guard workspace == w, key.documentsRevision == vaultDocumentGeneration else { throw KelvinError.denied }
        return result
    }
    func savePassDocuments(_ documents: [VaultDocument], workspace w: UUID) async throws {
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }; defer { endOperation(operation); vaultDocumentGeneration += 1 }
        try requireInteractiveSession(); guard !privateFileSyncBusy, workspace == w, vaultAuthorized, documents.allSatisfy({ $0.workspaceID == w }) else { throw KelvinError.denied }
        let localVault = vault
        try await Task.detached(priority: .userInitiated) { try localVault.addDocuments(documents) }.value
    }
    func loadPassDocument(_ id: UUID, workspace w: UUID, maximumBytes: Int = VaultDocument.maximumBytes) async throws -> VaultDocument {
        try requireVaultSession(); guard workspace == w, vaultAuthorized,
            maximumBytes > 0, maximumBytes <= VaultDocument.maximumBytes else { throw KelvinError.denied }
        let localVault = vault; let epoch = vaultAuthorizationEpoch, revision = vaultDocumentGeneration
        let document = try await KelvinBackground.run { try localVault.revealDocument(id, workspace: w, maximumBytes: maximumBytes) }
        try Task.checkCancellation(); try checkTransfer(epoch)
        guard workspace == w, revision == vaultDocumentGeneration else { throw KelvinError.denied }
        return document
    }
    func listVaultDocuments(workspace w: UUID) async throws -> [VaultDocumentSummary] {
        try requireInteractiveSession()
        return try await loadPassDocuments(workspace: w)
    }
    func addVaultDocument(_ document: VaultDocument) async throws {
        try await authorizeVaultAccess(); guard !busy, !privateFileSyncBusy, workspace == document.workspaceID else { throw KelvinError.wrongWorkspace }
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }; defer { endOperation(operation); vaultDocumentGeneration += 1 }
        let localVault = vault
        try await KelvinBackground.run { try localVault.addDocument(document) }
    }
    func revealVaultDocument(_ id: UUID, workspace w: UUID) async throws -> VaultDocument {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }
        return try await loadPassDocument(id, workspace: w)
    }
    enum VaultFileMutation: Sendable {
        case rename(String), category(VaultDocumentCategory), duplicate, move(UUID), delete
    }
    // Each selected file is committed independently. On failure the caller receives the
    // completed IDs; never silently retry a copy or remove an unverified source.
    func mutateVaultFiles(_ ids: [UUID], workspace w: UUID, action: VaultFileMutation) async throws -> Set<UUID> {
        guard !ids.isEmpty, Set(ids).count == ids.count, !busy, !privateFileSyncBusy, workspace == w else { throw KelvinError.denied }
        let epoch = try await authorizeTransfer()
        try checkTransfer(epoch)
        guard workspace == w, !privateFileSyncBusy, !busy, let operation = beginOperation(.documents) else { throw KelvinError.busy }
        defer { endOperation(operation); vaultDocumentGeneration += 1 }
        let localVault = vault
        var completed = Set<UUID>()
        for id in ids {
            do {
                try checkTransfer(epoch); guard workspace == w else { throw KelvinError.wrongWorkspace }
                switch action {
                case .rename(let name):
                    let source = try await KelvinBackground.run { try localVault.revealDocument(id, workspace: w) }
                    try checkTransfer(epoch)
                    // Do not change the physical file format or misrepresent a protected pass.
                    let ext = (source.title as NSString).pathExtension
                    let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !base.isEmpty else { throw KelvinError.invalidInput }
                    let filename: String
                    if KelvinVaultProjection.claims(name: source.title, mediaType: source.mediaType) || KelvinVaultProjection.claims(source.bytes) {
                        _ = try KelvinPassEnvelope.decode(source.bytes)
                        filename = try KelvinVaultProjection.filename(base)
                    } else { filename = ext.isEmpty ? base : base + "." + ext }
                    try await KelvinBackground.run { try localVault.renameDocument(id, workspace: w, title: filename) }
                case .category(let category):
                    try await KelvinBackground.run { try localVault.categorizeDocument(id, workspace: w, category: category) }
                case .duplicate, .move:
                    let destination: UUID
                    if case .move(let target) = action {
                        guard target != w, workspaces.contains(where: { $0.id == target }) else { throw KelvinError.wrongWorkspace }
                        destination = target
                    } else { destination = w }
                    let copy = try await KelvinBackground.run {
                        let source = try localVault.revealDocument(id, workspace: w)
                        let copy = try source.copied(to: destination)
                        try localVault.addDocument(copy)
                        let verified = try localVault.revealDocument(copy.id, workspace: destination)
                        guard verified == copy else { throw KelvinError.denied }
                        return copy.id
                    }
                    try checkTransfer(epoch); guard workspace == w else { throw KelvinError.wrongWorkspace }
                    if case .move = action {
                        // If interrupted here, both encrypted copies remain. The source is
                        // never removed before the destination has been read back and verified.
                        try await KelvinBackground.run { try localVault.removeDocument(id, workspace: w) }
                        for prefix in ["kelvin.vault.favorites.", "kelvin.vault.pinned."] {
                            let sourceKey = prefix + session.account.id + "." + w.uuidString
                            let destinationKey = prefix + session.account.id + "." + destination.uuidString
                            var sourceIDs = Set(UserDefaults.standard.stringArray(forKey: sourceKey) ?? [])
                            if sourceIDs.remove(id.uuidString) != nil {
                                var targetIDs = Set(UserDefaults.standard.stringArray(forKey: destinationKey) ?? []); targetIDs.insert(copy.uuidString)
                                UserDefaults.standard.set(targetIDs.sorted(), forKey: destinationKey)
                                UserDefaults.standard.set(sourceIDs.sorted(), forKey: sourceKey)
                            }
                        }
                    }
                case .delete:
                    try await KelvinBackground.run { _ = try localVault.revealDocument(id, workspace: w); try localVault.removeDocument(id, workspace: w) }
                }
                completed.insert(id)
            } catch {
                if completed.isEmpty { throw error }
                return completed
            }
        }
        return completed
    }
    func removeVaultDocument(_ id: UUID, workspace w: UUID) async throws {
        try await authorizeVaultAccess(); guard !busy, !privateFileSyncBusy, workspace == w else { throw KelvinError.wrongWorkspace }; defer { vaultDocumentGeneration += 1 }; try vault.removeDocument(id, workspace: w)
    }
}

// A user-confirmed export session. Files are not part of chat attachments or AI input.
struct FileExportSession: Identifiable, Sendable {
    let id = UUID()
    let folder: URL
    let urls: [URL]
}

extension AppState {
    func prepareVaultFileExport(_ ids: [UUID], workspace w: UUID, encryptedOnly: Bool) async throws -> FileExportSession {
        guard !ids.isEmpty, ids.count <= 100, Set(ids).count == ids.count, workspace == w, !busy, !privateFileSyncBusy else { throw KelvinError.denied }
        let epoch = try await authorizeTransfer()
        try checkTransfer(epoch)
        guard workspace == w, !busy, !privateFileSyncBusy, let operation = beginOperation(.transfer) else { throw KelvinError.busy }
        defer { endOperation(operation) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KelvinUserFileExports", isDirectory: true)
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let localVault = vault
        do {
            // Startup sweeps the dedicated export directory; each live session owns its own subfolder.
            try await KelvinBackground.run {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
            }
            var urls: [URL] = [], total = 0
            for id in ids {
                try checkTransfer(epoch); guard workspace == w else { throw KelvinError.wrongWorkspace }
                let remaining = 100 * 1024 * 1024 - total
                let result = try await KelvinBackground.run { () -> (URL, Int) in
                    let document = try localVault.revealDocument(id, workspace: w)
                    guard document.bytes.count <= remaining else { throw KelvinError.budgetExceeded }
                    if encryptedOnly { _ = try KelvinPassEnvelope.decode(document.bytes) }
                    let name = document.title
                    guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
                          !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw KelvinError.invalidInput }
                    let directory = folder.appendingPathComponent(id.uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete])
                    let url = directory.appendingPathComponent(name)
                    try document.bytes.write(to: url, options: [.atomic, .completeFileProtection])
                    return (url, document.bytes.count)
                }
                urls.append(result.0); total += result.1
            }
            try checkTransfer(epoch); guard workspace == w else { throw KelvinError.wrongWorkspace }
            return FileExportSession(folder: folder, urls: urls)
        } catch { try? FileManager.default.removeItem(at: folder); throw error }
    }
}
