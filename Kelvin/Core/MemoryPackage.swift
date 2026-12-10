import Foundation

/// Explicit user-defined relationship; never inferred as a confirmed fact.
public struct MemoryLink: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let workspaceID: UUID
    public let from: UUID
    public let to: UUID
    public let relation: String
    public init(id: UUID = UUID(), workspaceID: UUID, from: UUID, to: UUID, relation: String) {
        self.id = id; self.workspaceID = workspaceID; self.from = from; self.to = to; self.relation = relation
    }
}
public enum PersonalContextGraph {
    public static func validate(_ link: MemoryLink, records: [MemoryRecord], workspace: UUID) throws {
        guard link.workspaceID == workspace, link.from != link.to,
              !link.relation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, link.relation.utf8.count <= 240 else { throw KelvinError.invalidInput }
        let ids = Set(records.filter { $0.workspaceID == workspace }.map(\.id))
        guard ids.contains(link.from), ids.contains(link.to) else { throw KelvinError.wrongWorkspace }
    }
    public static func neighbors(of id: UUID, workspace: UUID, records: [MemoryRecord], links: [MemoryLink]) -> [MemoryRecord] {
        let valid = records.filter { $0.workspaceID == workspace }
        guard valid.contains(where: { $0.id == id }) else { return [] }
        let connected = Set(links.filter { $0.workspaceID == workspace && ($0.from == id || $0.to == id) }.map { $0.from == id ? $0.to : $0.from })
        return valid.filter { connected.contains($0.id) }
    }
}
public enum TrustEngine {
    public static func validateContext(workspace: UUID, records: [MemoryRecord], messages: [Message], protectedValues: [String]) throws {
        guard records.allSatisfy({ $0.workspaceID == workspace && $0.confirmed && $0.shareWithModels }) else { throw KelvinError.denied }
        let texts = messages.map(\.text) + records.map(\.text)
        try rejectSecrets(texts, protectedValues: protectedValues)
    }
    public static func rejectSecrets(_ texts: [String], protectedValues: [String]) throws {
        guard !texts.contains(where: { $0.range(of: #"KVC1-[A-Za-z0-9_-]{43}"#, options: .regularExpression) != nil }) else { throw KelvinError.denied }
        guard !protectedValues.filter({ !$0.isEmpty }).contains(where: { value in texts.contains { $0.contains(value) } }) else { throw KelvinError.denied }
    }
}
