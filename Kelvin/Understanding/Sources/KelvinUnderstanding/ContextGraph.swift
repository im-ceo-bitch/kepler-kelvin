import Foundation

public struct ContextEdge: Equatable, Sendable {
    public let source: String
    public let relation: String
    public let target: String
    public let factID: UUID
    public let category: MemoryCategory
    public let revision: Int
}

// A derived view of confirmed, current facts. The caller must pass one authorized scope.
public enum PersonalContextGraph {
    public static func edges(facts: [MemoryFact], scope: MemoryScope, now: Date = Date()) -> [ContextEdge] {
        facts.filter { $0.scope == scope && $0.status == .confirmed && ($0.expires.map { $0 > now } ?? true) }
            .map { ContextEdge(source: $0.subject, relation: $0.predicate, target: $0.value, factID: $0.id, category: $0.category, revision: $0.revision) }
            .sorted { $0.factID.uuidString < $1.factID.uuidString }
    }
}

public struct PersonalizationProfile: Equatable, Sendable {
    public let communication: String?
    public let routine: String?
    public let profession: String?
    public let goal: String?
    public let tools: String?
    // Advisory only: never use learned preferences to authorize external actions.
    public let autonomyPreference: String?
    public static func derive(facts: [MemoryFact], scope: MemoryScope, now: Date = Date()) -> Self {
        let current = facts.filter { $0.scope == scope && $0.status == .confirmed && MemoryText.canonical($0.subject) == "user" && ($0.expires.map { $0 > now } ?? true) }
        func value(_ key: String, _ category: MemoryCategory) -> String? {
            current.filter { $0.category == category && MemoryText.canonical($0.predicate) == key }.max { $0.modified < $1.modified }?.value
        }
        return Self(communication: value("communication", .preference), routine: value("routine", .behavior), profession: value("profession", .identity), goal: value("goals", .goal), tools: value("tools", .procedural), autonomyPreference: value("autonomy", .preference))
    }
}
