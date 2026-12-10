import Foundation
// Test-only cipher: verifies storage and migration semantics, NOT cryptographic security.
private struct FixtureCipher: DataCipher { func seal(_ data: Data) throws -> Data { data }; func open(_ data: Data) throws -> Data { data } }
@main struct CleanMemoryChecks {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("memory-v1.enc"), w = Workspace(name: "Legacy")
        let r = MemoryRecord(workspaceID: w.id, category: .preferences, text: "Swift", shareWithModels: true)
        var c = Conversation(workspaceID: w.id, title: "Existing"); c.messages = [Message(role: .user, text: "Old message")]
        let old = MemoryState(workspaces: [w], records: [r], conversations: [c]); var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String:Any]
        legacy["localTasks"] = [["obsolete": true]]; try JSONSerialization.data(withJSONObject: legacy).write(to: file)
        let store = try MemoryStore(file: file, cipher: FixtureCipher())
        let records = try await store.records(w.id); precondition(records == [r])
        let chats = try await store.conversations(w.id); precondition(chats == [c])
        precondition(FileManager.default.fileExists(atPath: file.appendingPathExtension("pre-clean-backup").path))
        try await store.appendExchange(user: Message(role: .user, text: "New"), assistant: Message(role: .assistant, text: "Answer"), conversation: c.id, workspace: w.id)
        let reopened = try MemoryStore(file: file, cipher: FixtureCipher())
        let updated = try await reopened.conversations(w.id); precondition(updated[0].messages.count == 3)
        try await reopened.edit(r.id, workspace: w.id, text: "New memory", confirmed: true, share: false)
        let saved = try await reopened.records(w.id); precondition(saved[0].text == "New memory" && !saved[0].shareWithModels)
        print("5 memory persistence and legacy migration checks passed")
    }
}
