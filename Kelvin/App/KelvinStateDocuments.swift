import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    func organizePassDocuments(_ ids: Set<UUID>? = nil, workspace w: UUID, model: String? = nil) async throws {
        guard !busy, workspace == w else { throw KelvinError.denied }
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }; defer { endOperation(operation); vaultDocumentGeneration += 1 }
        try await authorizeVaultAccess()
        let epoch = vaultAuthorizationEpoch
        let documents = try await loadPassDocuments(workspace: w)
        for doc in documents where doc.category == nil && (ids?.contains(doc.id) ?? true) {
            try Task.checkCancellation(); try requireVaultSession()
            guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
            let fields = [doc.title, doc.cardTitle ?? "", doc.caption ?? ""]
            let options: [(String, VaultDocumentCategory)] = [("passport", .identity), ("recovery", .recovery), ("ticket", .travel), ("invoice", .finance), ("finance", .finance), ("work", .work), ("personal", .personal)]
            let matches = Set(options.filter { LocalVaultIntelligence.score($0.0, fields) > 0 }.map { $0.1 })
            try vault.categorizeDocument(doc.id, workspace: w, category: matches.count == 1 ? (matches.first ?? doc.resolvedCategory) : doc.resolvedCategory)
        }
    }
    func setPassDocumentCategory(_ id: UUID, workspace w: UUID, category: VaultDocumentCategory) async throws {
        try await authorizeVaultAccess(); guard workspace == w, !busy else { throw KelvinError.denied }
        try vault.categorizeDocument(id, workspace: w, category: category); vaultDocumentGeneration += 1
    }
    func searchPassDocuments(_ query: String, workspace w: UUID, model: String?) async throws -> [VaultDocumentSummary] {
        let documents = try await loadPassDocuments(workspace: w)
        return LocalVaultSearch.documents(documents, query: query)
    }
    func searchPassVault(_ query: String, workspace w: UUID, model: String?) async throws {
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }; defer { endOperation(operation) }
        try await authorizeVaultAccess()
        let epoch = vaultAuthorizationEpoch
        let words = Set(LocalVaultIntelligence.words(query))
        let credentialOnly = !words.isDisjoint(with: ["password", "key"]) && words.isDisjoint(with: ["document", "photo", "archive"])
        let documents = credentialOnly ? [] : try await searchPassDocuments(query, workspace: w, model: nil)
        try requireVaultSession(); guard workspace == w, epoch == vaultAuthorizationEpoch, vaultAuthorized else { throw KelvinError.denied }
        let credentials = LocalVaultSearch.cards(try vault.listItems(workspace: w), query: query)
        let count = documents.count + credentials.count
        let reply = count == 0 ? KelvinLanguage.text("No matching records.") : KelvinLanguage.format("Matching records: %lld.", Int64(count))
        var assistant = Message(role: .assistant, text: reply, vaultCardIDs: credentials.isEmpty ? nil : credentials.map(\.id))
        assistant.vaultDocumentIDs = documents.isEmpty ? nil : documents.map(\.id)
        assistant.passOperation = .search
        try await persistVaultExchange(Message(role: .user, text: query), assistant, workspace: w, privateChat: true)
    }

    // Pass commands stay on device even when a provider is connected.
    func appendPassLocalReply(_ text: String, reply: String, workspace w: UUID) async throws {
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }; defer { endOperation(operation) }
        guard workspace == w else { throw KelvinError.denied }
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        var assistant = Message(role: .assistant, text: reply); assistant.passOperation = .localReply
        try await persistVaultExchange(Message(role: .user, text: text), assistant, workspace: w, privateChat: true)
    }
    func followUpPass(_ text: String, followUp: PassLocalDialogue.FollowUp, workspace w: UUID) async throws {
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }; defer { endOperation(operation) }
        guard workspace == w else { throw KelvinError.denied }
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        let epoch = vaultAuthorizationEpoch
        let history = vaultMessages
        let source = PassLocalDialogue.reference(in: history, for: followUp)
        let documents = try await loadPassDocuments(workspace: w)
        try Task.checkCancellation(); try requireVaultSession()
        guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        let cards = try vault.listItems(workspace: w)
        let docIDs = (source?.vaultDocumentIDs ?? []).filter { id in documents.contains { $0.id == id } }
        let cardIDs = (source?.vaultCardIDs ?? []).filter { id in cards.contains { $0.id == id } }
        let expected = (source?.vaultDocumentIDs?.count ?? 0) + (source?.vaultCardIDs?.count ?? 0)
        let actual = docIDs.count + cardIDs.count
        let reply: String
        if expected == 0 { reply = KelvinLanguage.text("No recent record could be verified. Tell me which item you mean.") }
        else if actual != expected { reply = KelvinLanguage.format("Verified on this device: %lld of %lld records. Other records are unavailable.", Int64(actual), Int64(expected)) }
        else if followUp == .verifySave {
            var categories = Set(documents.filter { docIDs.contains($0.id) }.map { KelvinLanguage.text($0.resolvedCategory.rawValue.capitalized) })
            for card in cards where cardIDs.contains(card.id) { categories.insert(KelvinLanguage.text(card.kind == .password ? "Passwords" : card.kind == .apiKey ? "Access keys" : "Secure notes")) }
            reply = KelvinLanguage.format("Yes. Saved on this device in %@.", categories.sorted().joined(separator: ", "))
        } else { reply = KelvinLanguage.format("Matching records: %lld.", Int64(actual)) }
        var assistant = Message(role: .assistant, text: reply)
        // Confirmation remains a transparent local receipt; show the cards only on request.
        assistant.passOperation = actual > 0 ? .followUp : .localReply
        if followUp == .latestRecord { assistant.vaultCardIDs = cardIDs.isEmpty ? nil : cardIDs; assistant.vaultDocumentIDs = docIDs.isEmpty ? nil : docIDs }
        try await persistVaultExchange(Message(role: .user, text: text), assistant, workspace: w, privateChat: true)
    }
    func savePassDocumentExchange(_ values: [VaultDocument], description: String, workspace w: UUID) async throws {
        guard !busy, workspace == w, let store, !values.isEmpty, values.allSatisfy({ $0.workspaceID == w }) else { throw KelvinError.denied }
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }; defer { endOperation(operation); vaultDocumentGeneration += 1 }
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        let epoch = vaultAuthorizationEpoch
        let localVault = vault
        try await Task.detached(priority: .userInitiated) { try localVault.addDocuments(values) }.value
        do {
            try Task.checkCancellation(); try requireVaultSession()
            guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
            let categories = Set(values.map { KelvinLanguage.text($0.summary.resolvedCategory.rawValue.capitalized) }).sorted().joined(separator: ", ")
            let user = Message(role: .user, text: description.isEmpty ? KelvinLanguage.text("Attachments") : description)
            var assistant = Message(role: .assistant, text: KelvinLanguage.format("Saved on this device in %@.", categories))
            assistant.passOperation = .savedDocuments; assistant.vaultDocumentIDs = values.map(\.id); assistant.replyToID = user.id
            // Commit before publishing success. Refresh failure must never cause a duplicate retry.
            let id = try await store.appendVaultExchange(user: user, assistant: assistant, conversation: passConversation, workspace: w, privateChat: true, separatePrivateThread: true, preferredTitle: values.count == 1 ? values.first?.summary.title : nil)
            passConversation = id
        } catch {
            // Separate encrypted file and transcript stores cannot share a single transaction.
            // Compensate on a known failure; a process crash can still leave a recoverable orphan.
            let ids = values.map(\.id)
            await Task.detached(priority: .utility) { for id in ids { try? localVault.removeDocument(id, workspace: w, markForSync: false) } }.value
            throw error
        }
        do { try await refreshPassHistory(store, workspace: w) } catch {
            if workspace == w, let id = passConversation, let local = try? await store.passTranscript(id, workspace: w) { vaultMessages = local.messages }
            status = "Conversation saved; refresh unavailable"
        }
    }

    func loadPassDocuments(workspace w: UUID) async throws -> [VaultDocumentSummary] {
        try requireVaultSession(); guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
        let localVault = vault; let epoch = vaultAuthorizationEpoch
        let result = try await Task.detached(priority: .userInitiated) { try localVault.listDocuments(workspace: w) }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        guard workspace == w else { throw KelvinError.denied }; return result
    }
    func savePassDocuments(_ documents: [VaultDocument], workspace w: UUID) async throws {
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }; defer { endOperation(operation) }
        try requireInteractiveSession(); guard !privateFileSyncBusy, workspace == w, vaultAuthorized, documents.allSatisfy({ $0.workspaceID == w }) else { throw KelvinError.denied }
        let localVault = vault
        try await Task.detached(priority: .userInitiated) { try localVault.addDocuments(documents) }.value
        vaultDocumentGeneration += 1
    }
    func loadPassDocument(_ id: UUID, workspace w: UUID) async throws -> VaultDocument {
        try requireVaultSession(); guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
        let localVault = vault; let epoch = vaultAuthorizationEpoch
        let document = try await Task.detached(priority: .userInitiated) { try localVault.revealDocument(id, workspace: w) }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        guard workspace == w else { throw KelvinError.denied }; return document
    }
    func listVaultDocuments(workspace w: UUID) async throws -> [VaultDocumentSummary] {
        try requireInteractiveSession(); guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
        let epoch = vaultAuthorizationEpoch, localVault = vault
        let documents = try await KelvinBackground.run { try localVault.listDocuments(workspace: w) }
        try checkTransfer(epoch); guard workspace == w else { throw KelvinError.wrongWorkspace }; return documents
    }
    func addVaultDocument(_ document: VaultDocument) async throws {
        try await authorizeVaultAccess(); guard !busy, !privateFileSyncBusy, workspace == document.workspaceID else { throw KelvinError.wrongWorkspace }
        guard let operation = beginOperation(.documents) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let localVault = vault
        try await KelvinBackground.run { try localVault.addDocument(document) }
        vaultDocumentGeneration += 1
    }
    func revealVaultDocument(_ id: UUID, workspace w: UUID) async throws -> VaultDocument {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }
        let epoch = vaultAuthorizationEpoch, localVault = vault
        let document = try await KelvinBackground.run { try localVault.revealDocument(id, workspace: w) }
        try checkTransfer(epoch); guard workspace == w else { throw KelvinError.wrongWorkspace }; return document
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
        try await authorizeVaultAccess(); guard !busy, !privateFileSyncBusy, workspace == w else { throw KelvinError.wrongWorkspace }; try vault.removeDocument(id, workspace: w); vaultDocumentGeneration += 1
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
