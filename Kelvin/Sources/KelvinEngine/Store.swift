import Foundation
public protocol DataCipher: Sendable { func seal(_ data: Data) throws -> Data; func open(_ data: Data) throws -> Data }
public actor MemoryStore {
    private typealias State = MemoryState
    private var state: State
    private let database: EncryptedMemoryDatabase
    public init(file: URL, cipher: any DataCipher) throws {
        let (database, state) = try EncryptedMemoryDatabase.open(file:file,cipher:cipher)
        self.database = database; self.state = state
    }
    private func commit(_ next: State) throws {
        try database.write(from:state,to:next); state = next
    }
    private func check(_ id: UUID) throws { guard state.workspaces.contains(where: {$0.id == id}) else { throw KelvinError.wrongWorkspace } }
    // Account cloud payload excludes private archived chats and all vault/file bytes.
    func cloudState() -> MemoryState { var copy = state; copy.conversations.removeAll { $0.localOnly == true }; return copy }
    func restoreCloud(_ incoming: MemoryState) throws {
        guard incoming.version == 1, !incoming.conversations.contains(where: { $0.localOnly == true }) else { throw KelvinError.invalidResponse }
        let privateChats = state.conversations.filter { $0.localOnly == true }
        var next = incoming
        for w in state.workspaces where privateChats.contains(where: { $0.workspaceID == w.id }) && !next.workspaces.contains(where: { $0.id == w.id }) { next.workspaces.append(w) }
        next.conversations += privateChats
        try commit(next)
    }
    func appendAttachment(_ attachment: KelvinAttachment, conversation: UUID, workspace: UUID) throws {
        try check(workspace)
        guard let i = state.conversations.firstIndex(where: { $0.id == conversation && $0.workspaceID == workspace && $0.localOnly != true }) else { throw KelvinError.wrongWorkspace }
        var next = state; next.conversations[i].messages.append(Message(role: .user, text: "", attachments: [attachment])); try commit(next)
    }
    public func workspaces() -> [Workspace] { state.workspaces }
    public func createWorkspace(_ name: String) throws -> Workspace { guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 120 else { throw KelvinError.invalidInput }; let w = Workspace(name: name); var n = state; n.workspaces.append(w); try commit(n); return w }
    public func records(_ workspace: UUID) throws -> [MemoryRecord] { try check(workspace); return state.records.filter{$0.workspaceID == workspace} }
    public func add(_ record: MemoryRecord, workspace: UUID) throws { try check(workspace); guard record.workspaceID == workspace else { throw KelvinError.wrongWorkspace }; try Self.validate(record); guard !state.records.contains(where: {$0.id == record.id}) else { throw KelvinError.invalidInput }; var n = state; n.records.append(record); try commit(n) }
    private static func validate(_ r: MemoryRecord) throws { guard !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, r.text.utf8.count <= 100_000, r.source.utf8.count <= 1000, r.revisions.allSatisfy({ $0.text.utf8.count <= 100_000 }), r.updatedAt >= r.createdAt, (0...1).contains(r.confidence) else { throw KelvinError.invalidInput } }
    public func edit(_ id: UUID, workspace: UUID, text: String, confirmed: Bool, share: Bool) throws {
        try check(workspace)
        guard let i = state.records.firstIndex(where: {$0.id == id && $0.workspaceID == workspace}) else { throw KelvinError.missingRecord }
        var n = state; let old = n.records[i]
        if old.text != text { n.records[i].revisions.append(.init(text: old.text, date: old.updatedAt)) }
        n.records[i].text = text; n.records[i].updatedAt = Date(); n.records[i].confirmed = confirmed; n.records[i].shareWithModels = confirmed && share
        try Self.validate(n.records[i]); try commit(n)
    }
    public func delete(_ id: UUID, workspace: UUID) throws { try check(workspace); var n = state; n.records.removeAll{$0.id == id && $0.workspaceID == workspace}; n.links?.removeAll { $0.workspaceID == workspace && ($0.from == id || $0.to == id) }; guard n.records.count != state.records.count else { throw KelvinError.missingRecord }; try commit(n) }
    public func conversations(_ workspace: UUID) throws -> [Conversation] { try check(workspace); return state.conversations.filter{$0.workspaceID == workspace} }
    public func createConversation(workspace: UUID, title: String) throws -> Conversation { try check(workspace); guard !title.isEmpty, title.count <= 200 else { throw KelvinError.invalidInput }; let c = Conversation(workspaceID: workspace, title: title); var n = state; n.conversations.append(c); try commit(n); return c }
    public func deleteConversation(_ id: UUID, workspace: UUID) throws {
        try check(workspace)
        guard state.conversations.contains(where: { $0.id == id && $0.workspaceID == workspace }) else { throw KelvinError.missingRecord }
        var n = state; n.conversations.removeAll { $0.id == id && $0.workspaceID == workspace }; try commit(n)
    }
    public func appendExchange(user: Message, assistant: Message, conversation: UUID, workspace: UUID) throws {
        try check(workspace)
        guard user.role == .user, assistant.role == .assistant, !user.text.isEmpty, !assistant.text.isEmpty,
              user.text.utf8.count <= 200_000, assistant.text.utf8.count <= 200_000,
              let i = state.conversations.firstIndex(where: { $0.id == conversation && $0.workspaceID == workspace }),
              !state.conversations[i].messages.contains(where: { $0.id == user.id || $0.id == assistant.id }) else { throw KelvinError.invalidInput }
        var next = state; next.conversations[i].messages += [user, assistant]; try commit(next)
    }
}
