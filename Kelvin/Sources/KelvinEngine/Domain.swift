import Foundation
public enum KelvinError: Error, Equatable, LocalizedError {
    case invalidInput, wrongWorkspace, missingRecord, unsupportedVersion, noCredential, invalidResponse, http(Int), denied, budgetExceeded, busy
    public var errorDescription: String? {
        switch self { case .http(let status): return "Provider HTTP \(status)"; default: return String(describing: self) }
    }
}
public struct Workspace: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID; public let name: String
    public init(id: UUID = UUID(), name: String) { self.id = id; self.name = name }
}
public enum MemoryCategory: String, Codable, CaseIterable, Sendable {
    case identity, personality, preferences, routine, environment, relationships, goals, business, projects, decisions, episodic, conversation, procedural, skills, automations, research, task
}
public struct MemoryRevision: Codable, Sendable, Equatable { public let text: String; public let date: Date }
public struct MemoryRecord: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID; public let workspaceID: UUID; public let category: MemoryCategory; public let source: String; public let createdAt: Date
    public var learningKey: String? = nil
    public var learningEvent: UUID? = nil
    public var learningBaseID: UUID? = nil
    public var learningBaseUpdatedAt: Date? = nil
    public var text: String; public var updatedAt: Date; public var confirmed: Bool; public var confidence: Double; public var shareWithModels: Bool; public var revisions: [MemoryRevision]
    public init(workspaceID: UUID, category: MemoryCategory, text: String, source: String = "user", confirmed: Bool = true, confidence: Double = 1, shareWithModels: Bool = false) {
        id = UUID(); self.workspaceID = workspaceID; self.category = category; self.text = text; self.source = source; self.confirmed = confirmed; self.confidence = confidence; self.shareWithModels = shareWithModels; createdAt = Date(); updatedAt = createdAt; revisions = []
    }
}
public struct Message: Codable, Identifiable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public let id: UUID; public let role: Role; public let text: String; public let date: Date
    public init(role: Role, text: String) { id = UUID(); self.role = role; self.text = text; date = Date() }
}
public struct Conversation: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID; public let workspaceID: UUID; public var title: String; public var messages: [Message]; public var pinned: Bool? = nil; public var archived: Bool? = nil; public var localOnly: Bool? = nil
    public init(workspaceID: UUID, title: String) { id = UUID(); self.workspaceID = workspaceID; self.title = title; messages = [] }
}
public enum PresenceState: String, Codable, Sendable { case idle, listening, understanding, thinking, speaking, working, searching, waitingForConfirmation, success, error, offline }
public struct MemoryArchive: Codable, Sendable { public let version: Int; public let workspace: Workspace; public let records: [MemoryRecord]; public let conversations: [Conversation]; public var links: [MemoryLink]? = nil }
