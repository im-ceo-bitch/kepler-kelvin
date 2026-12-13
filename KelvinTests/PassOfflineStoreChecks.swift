import Foundation
private struct FixtureCipher: DataCipher {
    func seal(_ data: Data) throws -> Data { Data(data.map { $0 ^ 0xA5 }) }
    func open(_ data: Data) throws -> Data { try seal(data) }
}
@main struct PassOfflineStoreChecks {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("memory")
        let store = try MemoryStore(file: file, cipher: FixtureCipher())
        let empty = await store.workspaces(); precondition(empty.isEmpty)
        let w = try await store.createWorkspace("Personal")
        let id = UUID()
        let request = Message(role: .user, text: "Find document")
        var response = Message(role: .assistant, text: "LOCAL_ONLY_RECEIPT")
        response.vaultDocumentIDs = [id]
        _ = try await store.appendVaultExchange(user: request, assistant: response, conversation: nil, workspace: w.id, privateChat: true)
        let reopened = try MemoryStore(file: file, cipher: FixtureCipher())
        let local = try await reopened.privateTranscript(w.id); precondition(local.last?.vaultDocumentIDs == [id])
        let cloud = await reopened.cloudState(); precondition(cloud.conversations.isEmpty)
        let projected = VaultDialogueContext.project(local, receipt: { _ in nil }, permits: { _ in true })
        precondition(projected.isEmpty)
        precondition(!GlobalContextSelection.safeTurn(response))
        do { _ = try await store.appendVaultExchange(user: request, assistant: response, conversation: nil, workspace: w.id, privateChat: false); fatalError("private reference allowed in ordinary chat") } catch KelvinError.invalidInput {}
        var duplicate = response; duplicate.vaultDocumentIDs = [id,id]
        do { _ = try await store.appendVaultExchange(user: request, assistant: duplicate, conversation: nil, workspace: w.id, privateChat: true); fatalError("duplicate reference allowed") } catch KelvinError.invalidInput {}
        // Typed receipt survives process restart and never enters the account cloud snapshot.
        let saveUser = Message(role: .user, text: "Save fixture archive")
        var saveReceipt = Message(role: .assistant, text: "Saved fixture archive")
        saveReceipt.replyToID = saveUser.id; saveReceipt.passOperation = .savedDocuments; saveReceipt.vaultDocumentIDs = [id]
        _ = try await reopened.appendVaultExchange(user: saveUser, assistant: saveReceipt, conversation: nil, workspace: w.id, privateChat: true)
        let afterSave = try MemoryStore(file: file, cipher: FixtureCipher())
        let restored = try await afterSave.privateTranscript(w.id)
        precondition(restored.last?.passOperation == .savedDocuments && restored.last?.replyToID == saveUser.id)
        precondition(PassLocalDialogue.reference(in: restored, for: .verifySave)?.vaultDocumentIDs == [id])
        let afterSaveCloud = await afterSave.cloudState(); precondition(afterSaveCloud.conversations.isEmpty)
        var localOnly = Message(role: .assistant, text: "Local clarification"); localOnly.passOperation = .localReply
        do { _ = try await afterSave.appendVaultExchange(user: Message(role: .user, text: "x"), assistant: localOnly, conversation: nil, workspace: w.id, privateChat: false); fatalError("Local operation allowed in ordinary chat") } catch KelvinError.invalidInput {}
        precondition(VaultDialogueContext.project(restored, receipt: { _ in fatalError("Local receipt forwarded") }, permits: { _ in true }).isEmpty)
        let document = try VaultDocument(workspace: w.id, title: "work.zip", mediaType: "application/zip", bytes: Data([80,75,3,4]), cardTitle: nil, caption: "Project archive")
        precondition(document.summary.resolvedCategory == .archives && document.summary.matches("project"))
        var categorized = document.summary; categorized.category = .work
        let encoded = try JSONEncoder().encode(categorized)
        let decoded = try JSONDecoder().decode(VaultDocumentSummary.self, from: encoded)
        precondition(decoded == categorized && decoded.resolvedCategory == .work)
        precondition(!(String(decoding: encoded, as: UTF8.self).contains("\"bytes\"")))
        let large = try VaultDocument(workspace: w.id, title: "large.bin", mediaType: "application/octet-stream", bytes: Data(repeating: 0, count: 11 * 1024 * 1024))
        precondition(large.summary.byteCount == 11 * 1024 * 1024 && VaultDocument.maximumBytes == 50 * 1024 * 1024)
        print("Local profile store, persistence, private document references, cloud exclusion, category metadata and larger attachment checks passed")
    }
}
