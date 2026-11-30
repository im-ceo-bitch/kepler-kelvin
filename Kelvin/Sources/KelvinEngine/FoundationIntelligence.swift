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
public struct DiscoveryQuestion: Equatable, Sendable {
    public let category: MemoryCategory
    public let text: String
}
public enum DiscoveryEngine {
    /// Local, deterministic interview. Only explicitly supplied answers become records.
    public static func next(workspace: UUID, records: [MemoryRecord], skipped: Set<MemoryCategory> = []) -> DiscoveryQuestion? {
        let known = records.filter { $0.workspaceID == workspace && $0.confirmed }
        let has = Set(known.map(\.category)).union(skipped)
        let business = known.filter { $0.category == .identity || $0.category == .business }.map(\.text).joined(separator: " ").lowercased()
        let accounting = ["бухгалтер", "accountant", "accounting", "hisobchi"].contains { business.contains($0) }
        let engineering = ["developer", "engineer", "программист", "разработчик", "dasturchi"].contains { business.contains($0) }
        let routine = accounting ? "Which recurring reconciliations or reports take the most time?" : engineering ? "Which builds, reviews or deployments repeat most often?" : "Which recurring responsibility takes the most time?"
        let questions: [(MemoryCategory, String)] = [(.identity,"What do you do, and what are your main responsibilities?"),(.routine,routine),(.environment,"Which apps, devices or documents do you use for that work?"),(.goals,"What result would you most like to achieve?"),(.preferences,"How should Kelvin communicate with you?"),(.projects,"Which project should Kelvin help you understand first?")]
        return questions.first { !has.contains($0.0) }.map { DiscoveryQuestion(category: $0.0, text: $0.1) }
    }
    public static func answer(_ question: DiscoveryQuestion, text: String, workspace: UUID) throws -> MemoryRecord {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 100_000 else { throw KelvinError.invalidInput }
        return MemoryRecord(workspaceID: workspace, category: question.category, text: clean, source: "discovery/user", confirmed: true, shareWithModels: false)
    }
}
public enum TrustEngine {
    public static func validateContext(workspace: UUID, records: [MemoryRecord], messages: [Message], protectedValues: [String]) throws {
        guard records.allSatisfy({ $0.workspaceID == workspace && $0.confirmed && $0.shareWithModels }) else { throw KelvinError.denied }
        let texts = messages.map(\.text) + records.map(\.text)
        try rejectSecrets(texts, protectedValues: protectedValues)
    }
    public static func rejectSecrets(_ texts: [String], protectedValues: [String]) throws {
        guard !protectedValues.filter({ !$0.isEmpty }).contains(where: { value in texts.contains { $0.contains(value) } }) else { throw KelvinError.denied }
    }
}
/// Format 2 embeds the canonical structured JSON and a human-readable Markdown view.
/// Markdown is presentation only, never used as import authority.
public struct PortableMemory: Codable, Sendable {
    public let format: String
    public let version: Int
    public let archive: MemoryArchive
    public let markdown: String
    public init(archive: MemoryArchive) {
        format = "kelvin.memory"; version = 2; self.archive = archive
        markdown = (["# \(archive.workspace.name)", "## Memory"] + archive.records.map { "### \($0.category.rawValue)\n\($0.text)" } + ["## Conversations"] + archive.conversations.map { c in "### \(c.title)\n" + c.messages.map { "\($0.role.rawValue): \($0.text)" }.joined(separator: "\n\n") }).joined(separator: "\n\n")
    }
    public static func texts(_ archive: MemoryArchive) -> [String] {
        var result = [archive.workspace.name]
        for record in archive.records { result += [record.text,record.source]; if let key = record.learningKey { result.append(key) }; result += record.revisions.map(\.text) }
        for conversation in archive.conversations { result.append(conversation.title); result += conversation.messages.map(\.text) }
        result += (archive.links ?? []).map(\.relation)
        return result
    }
    public static func decode(_ data: Data) throws -> MemoryArchive {
        guard data.count <= 50_000_000 else { throw KelvinError.invalidInput }
        let decoder = JSONDecoder()
        if let package = try? decoder.decode(Self.self, from: data) {
            guard package.format == "kelvin.memory", package.version == 2 else { throw KelvinError.unsupportedVersion }
            return package.archive
        }
        return try decoder.decode(MemoryArchive.self, from: data)
    }
}

/// Explicit commands are deterministic. They never make network requests.
public enum LocalIntelligence {
    /// A limited, deterministic introduction, not a bundled language model. Never invokes a provider.
    public static func basicReply(_ text: String, workspace: UUID, records: [MemoryRecord]) -> String {
        let input = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let russian = input.range(of: "[а-яё]", options: .regularExpression) != nil
        if ["парол", "password", "api key", "ключ", "vault", "сейф"].contains(where: { input.contains($0) }) { return russian ? "Открой сейф в нижней панели. Секреты лучше вводить в защищённой форме, не в чате." : "Open Vault in the tab bar. Enter secrets in the protected form, not in chat." }
        if ["gemini", "claude", "chatgpt", "модел", "model", "connect"].contains(where: { input.contains($0) }) { return russian ? "Открой «Сервисы», чтобы подключить модель. Базовый Kelvin работает локально и не требует аккаунта." : "Open Services to connect a model. Kelvin Basic stays on this device and needs no provider account." }
        if ["бухгалтер", "accountant", "accounting", "developer", "разработчик", "предприниматель", "business"].contains(where: { input.contains($0) }) { return russian ? "Расскажи, какие задачи повторяются чаще всего. В разделе «Вы → Память» можно сохранить описание работы локально. Для сложного анализа документов можно подключить дополнительную модель в «Сервисах»." : "Which responsibilities repeat most often? Save your work preferences under You → Memory. You can connect an additional model in Services for complex analysis." }
        if let next = DiscoveryEngine.next(workspace: workspace, records: records) { return russian ? "Я Kelvin. Сейчас я работаю в базовом локальном режиме, без внешней модели. Расскажи о своей работе и привычках в разделе «Вы → Память»; там можно подтвердить, что именно мне запомнить." : "I’m Kelvin, currently in basic local mode. My next getting-to-know-you question: \(next.text) Save the answer under You → Memory when you want me to remember it." }
        return russian ? "Я могу помочь с локальной памятью и сейфом. Для свободного диалога и сложных задач подключи модель в «Сервисах»." : "I can guide you to local memory and Vault. Connect a model in Services for open-ended conversation and complex work."
    }
    public static func isLocalCommand(_ text: String) -> Bool { let s = text.trimmingCharacters(in:.whitespacesAndNewlines); return s == "/help" || s == "/memory" || s.hasPrefix("/memory ") || s.hasPrefix("/github ") || s == "/github" }
    public static func execute(_ text: String, workspace: UUID, records: [MemoryRecord]) throws -> String {
        let s = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard isLocalCommand(s) else { throw KelvinError.invalidInput }
        if s == "/help" || s == "/memory" { return "Offline commands:\n/memory <search term> — search the current workspace's confirmed memory.\n/github owner/repo full-commit-sha — prepare a read-only workflow check in Activity.\n/help — show local commands." }
        let term = String(s.dropFirst(8)).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty, term.utf8.count <= 1000 else { throw KelvinError.invalidInput }
        let matches = records.filter { $0.workspaceID == workspace && $0.confirmed && $0.text.localizedCaseInsensitiveContains(term) }.sorted { $0.updatedAt > $1.updatedAt }
        guard !matches.isEmpty else { return "No confirmed local memories match this search." }
        return matches.prefix(8).map { "• [\($0.category.rawValue)] " + String($0.text.prefix(1200)) }.joined(separator:"\n")
    }
}

public struct ConversationRequest: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable { case running, interrupted, failed, cancelled, completed }
    public let id: UUID
    public let workspaceID: UUID
    public let conversationID: UUID
    public let messageID: UUID
    public let createdAt: Date
    public var attemptID: UUID? = nil
    public var phase: Phase
    public var updatedAt: Date
    public init(workspaceID: UUID, conversationID: UUID, messageID: UUID) { id = UUID(); self.workspaceID = workspaceID; self.conversationID = conversationID; self.messageID = messageID; createdAt = Date(); updatedAt = createdAt; phase = .running; attemptID = UUID() }
}
public struct WorkspaceSnapshot: Sendable {
    public let conversations: [Conversation]
    public let records: [MemoryRecord]
    public let links: [MemoryLink]
    public let requests: [ConversationRequest]
}
