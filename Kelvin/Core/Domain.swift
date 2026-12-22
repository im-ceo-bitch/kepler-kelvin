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
    // Local Pass ordinary turns explicitly opted into future active-chat context. Legacy and protected turns remain nil.
    public var passContextApproved: Bool? = nil
    // Optional fields keep existing encrypted rows and backups decodable.
    // These are local topic anchors, never included as IDs in provider prompts.
    public var passTopicID: UUID? = nil
    public var passTopicTitle: String? = nil
    public var passRememberedFact: String? = nil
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

// Local titles: never send a transcript or credential to a model to name a chat.
enum KelvinDiscussionTitle {
    static func service(_ text: String) -> String? {
        let words = Set(LocalVaultIntelligence.words(text))
        let services: [(String, [String])] = [
            ("GitHub", ["github", "гитхаб", "гитхаба"]), ("Supabase", ["supabase", "супабейс"]),
            ("Apple", ["apple", "эпл", "айклауд", "icloud"]), ("Google", ["google", "gmail"]),
            ("Vercel", ["vercel"]), ("Cloudflare", ["cloudflare"]), ("GitLab", ["gitlab"]),
            ("AWS", ["aws", "amazon"]), ("Telegram", ["telegram", "телеграм", "телеграма"]),
            ("OpenAI", ["openai", "chatgpt"]), ("Microsoft", ["microsoft", "outlook"]),
            ("Wi-Fi", ["wifi", "вайфай"]), ("Instagram", ["instagram", "инстаграм"]),
            ("SSH", ["ssh"]), ("Docker", ["docker"]), ("Figma", ["figma", "фигма"])
        ]
        return services.first { !words.isDisjoint(with: $0.1) }?.0
    }
    // Preserve user-provided account/project descriptors, without instruction filler.
    static func accountDescriptor(_ text: String, service: String) -> String {
        let stop: Set<String> = ["save", "store", "add", "my", "the", "for", "of", "a", "an", "to", "from", "this", "is", "password", "passwords", "key", "keys", "api", "token", "account", "login", "credentials", "access", "сохрани", "сохранить", "запомни", "добавь", "это", "мой", "мои", "мне", "от", "для", "на", "в", "с", "пароль", "пароля", "пароли", "ключ", "ключи", "ключа", "токен", "аккаунт", "аккаунта", "доступ", "логин", "гитхаб", "гитхаба", "супабейс", "гугл", "гугла", "телеграм", "телеграма", "фигма"]
        return text.split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map(String.init).filter { word in
            !stop.contains(word.lowercased()) && word.caseInsensitiveCompare(service) != .orderedSame && Self.service(word) == nil && word.count <= 28 && !word.contains(where: \.isNumber)
        }.prefix(3).joined(separator: " ")
    }
    static func compact(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).prefix(9)
        return String(words.joined(separator: " ").prefix(72))
    }
    static func title(user: Message, assistant: Message, preferred: String? = nil) -> String {
        if let preferred, !compact(preferred).isEmpty { return compact(preferred) }
        if let service = service(user.text) {
            let words = Set(LocalVaultIntelligence.words(user.text))
            if words.contains("password") { return service + " — Password" }
            if words.contains("key") { return service + " — Access key" }
            return service
        }
        if assistant.passOperation == .savedDocuments { return "Documents" }
        if assistant.passOperation == .savedCard || user.protectedAttachmentCount != nil { return "Protected entry" }
        if assistant.passOperation == .search { return "Search Vault" }
        if assistant.passOperation != nil { return "Private entry" }
        let clean = compact(user.text)
        return clean.isEmpty ? "New chat" : clean
    }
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


// One visible chronology across legacy threads and bounded storage segments.
// A topic is an index into that chronology, not a destination conversation.
struct PassTopic: Equatable, Sendable, Identifiable {
    let id: UUID
    var title: String
    var firstAnchor: UUID
    var latestAnchor: UUID
    var lastActivity: Date
    var count: Int
}
struct PassUnifiedSnapshot: Sendable {
    let messages: [Message]
    let topics: [PassTopic]
    let appendSegment: UUID?
    let topicByMessage: [UUID: UUID]
}
enum PassUnifiedIndex {
    static func build(_ segments: [Conversation]) -> PassUnifiedSnapshot {
        var found: [UUID: (Message, Int)] = [:]
        var topics: [UUID: PassTopic] = [:]
        var topicByMessage: [UUID: UUID] = [:]
        var firstDates: [UUID: Date] = [:]
        var sequence = 0
        for segment in segments {
            var lastUser: Message?
            for message in segment.messages {
                if message.role == .user { lastUser = message }
                guard found[message.id] == nil else { continue }
                found[message.id] = (message, sequence); sequence += 1
                if message.role == .user { continue }
                let proposed = message.replyToID ?? lastUser?.id ?? message.id
                let anchor = found[proposed] == nil ? message.id : proposed
                let topicID = message.passTopicID ?? segment.id
                topicByMessage[message.id] = topicID; topicByMessage[anchor] = topicID
                let title = message.passTopicTitle ?? (segment.title == "Vault" ? "Previous discussions" : segment.title)
                if var topic = topics[topicID] {
                    topic.count += 1
                    if let first = firstDates[topicID], message.date < first { topic.firstAnchor = anchor; firstDates[topicID] = message.date }
                    if message.date >= topic.lastActivity {
                        topic.latestAnchor = anchor; topic.lastActivity = message.date; topic.title = title
                    }
                    topics[topicID] = topic
                } else {
                    firstDates[topicID] = message.date
                    topics[topicID] = .init(id: topicID, title: title, firstAnchor: anchor, latestAnchor: anchor, lastActivity: message.date, count: 1)
                }
            }
        }
        let ordered = found.values.sorted { a,b in
            a.0.date == b.0.date ? a.1 < b.1 : a.0.date < b.0.date
        }.map { $0.0 }
        return .init(messages: ordered, topics: topics.values.sorted {
            if $0.lastActivity != $1.lastActivity { return $0.lastActivity > $1.lastActivity }
            return $0.id.uuidString < $1.id.uuidString
        }, appendSegment: segments.last(where: { $0.archived != true && ConversationPolicy.permits($0.messages.count) })?.id, topicByMessage: topicByMessage)
    }
}
