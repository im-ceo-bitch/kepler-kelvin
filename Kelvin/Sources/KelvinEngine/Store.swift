import Foundation
public protocol DataCipher: Sendable { func seal(_ data: Data) throws -> Data; func open(_ data: Data) throws -> Data }
public actor MemoryStore {
    private struct State: Codable, Sendable { var version = 1; var workspaces: [Workspace] = []; var records: [MemoryRecord] = []; var conversations: [Conversation] = [] }
    private var state: State; private let file: URL; private let cipher: any DataCipher
    public init(file: URL, cipher: any DataCipher) throws {
        self.file = file; self.cipher = cipher
        if FileManager.default.fileExists(atPath: file.path) { state = try JSONDecoder().decode(State.self, from: cipher.open(Data(contentsOf: file))); guard state.version == 1 else { throw KelvinError.unsupportedVersion } } else { state = State() }
    }
    private func commit(_ next: State) throws {
        let bytes = try cipher.seal(JSONEncoder().encode(next)); try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: file, options: .atomic); state = next
    }
    private func check(_ id: UUID) throws { guard state.workspaces.contains(where: {$0.id == id}) else { throw KelvinError.wrongWorkspace } }
    public func workspaces() -> [Workspace] { state.workspaces }
    public func createWorkspace(_ name: String) throws -> Workspace { guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 120 else { throw KelvinError.invalidInput }; let w = Workspace(name: name); var n = state; n.workspaces.append(w); try commit(n); return w }
    public func records(_ workspace: UUID) throws -> [MemoryRecord] { try check(workspace); return state.records.filter{$0.workspaceID == workspace} }
    public func add(_ record: MemoryRecord, workspace: UUID) throws { try check(workspace); guard record.workspaceID == workspace else { throw KelvinError.wrongWorkspace }; try Self.validate(record); guard !state.records.contains(where: {$0.id == record.id}) else { throw KelvinError.invalidInput }; var n = state; n.records.append(record); try commit(n) }
    private static func validate(_ r: MemoryRecord) throws { guard !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, r.text.utf8.count <= 100_000, (0...1).contains(r.confidence) else { throw KelvinError.invalidInput } }
    public func edit(_ id: UUID, workspace: UUID, text: String, confirmed: Bool, share: Bool) throws { try check(workspace); guard let i = state.records.firstIndex(where: {$0.id == id && $0.workspaceID == workspace}) else { throw KelvinError.missingRecord }; var n = state; n.records[i].revisions.append(.init(text: n.records[i].text, date: n.records[i].updatedAt)); n.records[i].text = text; n.records[i].updatedAt = Date(); n.records[i].confirmed = confirmed; n.records[i].shareWithModels = share; try Self.validate(n.records[i]); try commit(n) }
    public func delete(_ id: UUID, workspace: UUID) throws { try check(workspace); var n = state; n.records.removeAll{$0.id == id && $0.workspaceID == workspace}; guard n.records.count != state.records.count else { throw KelvinError.missingRecord }; try commit(n) }
    public func conversations(_ workspace: UUID) throws -> [Conversation] { try check(workspace); return state.conversations.filter{$0.workspaceID == workspace} }
    public func createConversation(workspace: UUID, title: String) throws -> Conversation { try check(workspace); guard !title.isEmpty, title.count <= 200 else { throw KelvinError.invalidInput }; let c = Conversation(workspaceID: workspace, title: title); var n = state; n.conversations.append(c); try commit(n); return c }
    public func append(_ message: Message, conversation: UUID, workspace: UUID) throws { try check(workspace); guard let i = state.conversations.firstIndex(where: {$0.id == conversation && $0.workspaceID == workspace}) else { throw KelvinError.missingRecord }; guard !message.text.isEmpty, message.text.utf8.count <= 200_000 else { throw KelvinError.invalidInput }; var n = state; n.conversations[i].messages.append(message); try commit(n) }
    public func export(workspace: UUID) throws -> Data { try check(workspace); let w = state.workspaces.first{$0.id == workspace}!; return try JSONEncoder().encode(MemoryArchive(version: 1, workspace: w, records: records(workspace), conversations: conversations(workspace))) }
    public func importArchive(_ data: Data) throws -> Workspace { guard data.count <= 50_000_000 else { throw KelvinError.invalidInput }; let a = try JSONDecoder().decode(MemoryArchive.self, from: data); guard a.version == 1 else { throw KelvinError.unsupportedVersion }; guard !state.workspaces.contains(where: {$0.id == a.workspace.id}), !a.workspace.name.isEmpty, a.workspace.name.count <= 120, a.records.allSatisfy({$0.workspaceID == a.workspace.id}), a.conversations.allSatisfy({$0.workspaceID == a.workspace.id}), Set(a.records.map(\.id)).count == a.records.count, Set(a.conversations.map(\.id)).count == a.conversations.count, Set(a.records.map(\.id)).isDisjoint(with: state.records.map(\.id)), Set(a.conversations.map(\.id)).isDisjoint(with: state.conversations.map(\.id)) else { throw KelvinError.invalidInput }; for r in a.records { try Self.validate(r) }; guard a.conversations.allSatisfy({!$0.title.isEmpty && $0.title.count <= 200 && $0.messages.allSatisfy{!$0.text.isEmpty && $0.text.utf8.count <= 200_000}}) else {throw KelvinError.invalidInput}; var n = state; n.workspaces.append(a.workspace); n.records += a.records.map { var r = $0; r.shareWithModels = false; return r }; n.conversations += a.conversations; try commit(n); return a.workspace }
}
public enum ContextEngine {
    public static func select(query: String, workspace: UUID, records: [MemoryRecord], byteBudget: Int = 4000) -> [MemoryRecord] {
        let words = Set(query.lowercased().split(whereSeparator: {!$0.isLetter && !$0.isNumber}).map(String.init)); guard !words.isEmpty else {return []}
        var ranked: [(MemoryRecord, Int)] = []
        for r in records where r.workspaceID == workspace && r.confirmed && r.shareWithModels {
            let tokens = Set(r.text.lowercased().split(whereSeparator: {!$0.isLetter && !$0.isNumber}).map(String.init))
            let score = words.intersection(tokens).count
            if score > 0 { ranked.append((r, score)) }
        }
        ranked.sort { lhs, rhs in
            if lhs.1 == rhs.1 { return lhs.0.updatedAt > rhs.0.updatedAt }
            return lhs.1 > rhs.1
        }
        var result: [MemoryRecord] = []; var remaining = max(0, byteBudget); for (r, _) in ranked where r.text.utf8.count + 16 <= remaining { result.append(r); remaining -= r.text.utf8.count + 16 }; return result
    }
}
