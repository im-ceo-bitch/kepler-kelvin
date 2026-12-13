import Foundation
public enum KelvinError: Error, Equatable, LocalizedError {
    case invalidInput, wrongWorkspace, missingRecord, unsupportedVersion, noCredential, invalidResponse, http(Int), denied, budgetExceeded, busy, conversationLimit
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
    public var sourceConversationIDs: [UUID]? = nil
    public var sourceMessageID: UUID? = nil
    public var supersedesID: UUID? = nil
    public var replacementUpdatedAt: Date? = nil
    public var supersededByID: UUID? = nil
    public var suggestedRelatedIDs: [UUID]? = nil
    public var isCurrent: Bool { supersededByID == nil }
    public var text: String; public var updatedAt: Date; public var confirmed: Bool; public var confidence: Double; public var shareWithModels: Bool; public var revisions: [MemoryRevision]
    public init(workspaceID: UUID, category: MemoryCategory, text: String, source: String = "user", confirmed: Bool = true, confidence: Double = 1, shareWithModels: Bool = false) {
        id = UUID(); self.workspaceID = workspaceID; self.category = category; self.text = text; self.source = source; self.confirmed = confirmed; self.confidence = confidence; self.shareWithModels = shareWithModels; createdAt = Date(); updatedAt = createdAt; revisions = []
    }
}
public struct KelvinAttachment: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID; public let name: String; public let byteCount: Int; public let type: String; public let sha256: String
    public init(id: UUID = UUID(), name: String, byteCount: Int, type: String, sha256: String) { self.id = id; self.name = name; self.byteCount = byteCount; self.type = type; self.sha256 = sha256 }
}
public struct AnswerSource: Codable, Equatable, Sendable {
    public let kind: String; public let title: String; public let url: String?; public let recordID: UUID?
    public init(kind: String, title: String, url: String? = nil, recordID: UUID? = nil) { self.kind = kind; self.title = title; self.url = url; self.recordID = recordID }
}
public struct Message: Codable, Identifiable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public let id: UUID; public let role: Role; public let text: String; public let date: Date
    public var responseModel: String? = nil
    public var answerSources: [AnswerSource]? = nil
    public var alternativeOfID: UUID? = nil
    public var replyToID: UUID? = nil
    public var feedback: Int? = nil
    public var checklistState: [String: Bool]? = nil
    public var voiceTone: KelvinTone? = nil
    public var attachments: [KelvinAttachment]? = nil
    // Only opaque Vault record IDs and a count; never ciphertext or secret values.
    public var vaultCardIDs: [UUID]? = nil
    public var vaultDocumentIDs: [UUID]? = nil
    public var protectedAttachmentCount: Int? = nil
    public enum PassOperation: String, Codable, Sendable { case savedDocuments, savedCard, search, localReply, followUp }
    public var passOperation: PassOperation? = nil
    public init(id: UUID = UUID(), role: Role, text: String, date: Date = Date(), voiceTone: KelvinTone? = nil, attachments: [KelvinAttachment]? = nil, vaultCardIDs: [UUID]? = nil, protectedAttachmentCount: Int? = nil) { self.id = id; self.role = role; self.text = text; self.date = date; self.voiceTone = voiceTone; self.attachments = attachments; self.vaultCardIDs = vaultCardIDs; self.protectedAttachmentCount = protectedAttachmentCount }

}
public struct Conversation: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID; public let workspaceID: UUID; public var title: String; public var messages: [Message]; public var pinned: Bool? = nil; public var archived: Bool? = nil; public var localOnly: Bool? = nil; public var vaultOnly: Bool? = nil
    // Tombstones contain only opaque identity and deletion policy; no transcript or title.
    public var deletedAt: Date? = nil
    public var forgetContext: Bool? = nil
    public var continuedFrom: UUID? = nil
    public var continuedThrough: UUID? = nil
    public init(id: UUID = UUID(), workspaceID: UUID, title: String) { self.id = id; self.workspaceID = workspaceID; self.title = title; messages = [] }
}
public struct MemoryArchive: Codable, Sendable { public let version: Int; public let workspace: Workspace; public let records: [MemoryRecord]; public let conversations: [Conversation]; public var links: [MemoryLink]? = nil }

public enum KelvinTone: String, Codable, Sendable { case calm, happy, amused, surprised, caring, serious, thoughtful, confident }

public enum ConversationPolicy {
    public static let pageSize = 30
    public static let warning = 900
    public static let limit = 1000
    public static func permits(_ count: Int, adding: Int = 2) -> Bool { count >= 0 && adding >= 0 && count <= limit && adding <= limit - count }
}
public struct ConversationSummary: Identifiable, Equatable, Sendable {
    public let id: UUID; public let title: String; public let count: Int; public let lastActivity: Date; public let pinned: Bool; public let archived: Bool; public let localOnly: Bool
    public init(_ chat: Conversation) { id = chat.id; title = chat.title; count = chat.messages.count; lastActivity = chat.messages.last?.date ?? .distantPast; pinned = chat.pinned == true; archived = chat.archived == true; localOnly = chat.localOnly == true }
}

// Pure installation binding policy. A missing or mismatched marker never restores a bound session.
public enum KelvinInstallationPolicy {
    public static func mayRestore(marker: UUID?, binding: UUID?, migrated: Bool, previousScope: String?, account: String?) -> Bool {
        guard let account, previousScope == account else { return false }
        if let marker, let binding { return marker == binding }
        // One-time migration of installations predating the marker. Both the sandbox
        // scope and old Keychain account must agree; a fresh install has no scope.
        return marker == nil && binding == nil && !migrated
    }
}
