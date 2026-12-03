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

/// SPP memory bundle: all structured workspaces, no duplicated Markdown or active runtime credentials.
/// Supports legacy single-workspace exports. Limits match the SPP2 plaintext bound.
public struct PersonalMemoryBundle: Codable, Sendable {
    public struct SkillDrafts: Codable, Sendable {
        public let workspaceID: UUID
        public let plans: [LearningPlan]
        public init(workspaceID: UUID, plans: [LearningPlan]) { self.workspaceID = workspaceID; self.plans = plans }
    }
    public let format: String
    public let version: Int
    public let archives: [MemoryArchive]
    public let skillDrafts: [SkillDrafts]?
    public static let maximumBytes = 8_000_000
    public init(archives: [MemoryArchive], skillDrafts: [SkillDrafts] = []) {
        format = "kelvin.personal.memory"; version = skillDrafts.isEmpty ? 1 : 2; self.archives = archives
        self.skillDrafts = skillDrafts.isEmpty ? nil : skillDrafts
    }
    public static func validatePlans(_ plans: [LearningPlan]) throws {
        guard plans.count <= 200 else { throw KelvinError.budgetExceeded }
        var keys = Set<String>()
        for plan in plans {
            try plan.validate()
            guard keys.insert(plan.name + ":" + plan.description).inserted else { throw KelvinError.invalidInput }
        }
    }
    public static func read(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw KelvinError.invalidInput }
        let decoder = JSONDecoder()
        // A declared bundle must decode as such; never fall back to a legacy archive on a malformed bundle.
        struct Header: Decodable { let format: String? }
        let bundle: Self
        if try decoder.decode(Header.self, from: data).format == "kelvin.personal.memory" {
            bundle = try decoder.decode(Self.self, from: data)
            guard bundle.version == 1 || bundle.version == 2 else { throw KelvinError.unsupportedVersion }
            guard (bundle.version == 1 && bundle.skillDrafts == nil) || (bundle.version == 2 && bundle.skillDrafts != nil) else { throw KelvinError.invalidInput }
        } else { bundle = Self(archives: [try PortableMemory.decode(data)]) }
        let archives = bundle.archives
        let workspaces = Set(archives.map { $0.workspace.id })
        guard !archives.isEmpty, archives.count <= 128, workspaces.count == archives.count else { throw KelvinError.invalidInput }
        let drafts = bundle.skillDrafts ?? []
        guard drafts.count <= archives.count, Set(drafts.map(\.workspaceID)).count == drafts.count else { throw KelvinError.invalidInput }
        for draft in drafts {
            guard workspaces.contains(draft.workspaceID), !draft.plans.isEmpty else { throw KelvinError.invalidInput }
            try validatePlans(draft.plans)
        }
        return bundle
    }
    public static func decode(_ data: Data) throws -> [MemoryArchive] { try read(data).archives }
    /// Manual publication must not erase an entire remote workspace because this
    /// device was only partially restored. Intentional remote workspace deletion
    /// needs a separate, explicitly authorized operation (not supported here).
    public static func validateReplacement(previous: Data, next: Data) throws {
        let old = try read(previous), new = try read(next)
        guard Set(old.archives.map { $0.workspace.id }).isSubset(of: Set(new.archives.map { $0.workspace.id })) else { throw KelvinError.denied }
    }
    public var protectedTexts: [String] {
        archives.flatMap(PortableMemory.texts) + (skillDrafts ?? []).flatMap { $0.plans.map(\.name) }
    }
}

/// Explicit commands are deterministic. They never make network requests.
public enum LocalIntelligence {
    /// A limited, deterministic introduction, not a bundled language model. Never invokes a provider.
    /// A bounded offline conversation, not an LLM. Never echoes private memory or claims an external action.
    public static func basicReply(_ text: String, workspace: UUID, records: [MemoryRecord], history: [Message] = [], language: String? = nil, humor: Double = 0.55) -> String {
        let input = text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        let russian = input.range(of: "[а-яё]", options: .regularExpression) != nil || language == "ru-RU"
        func say(_ ru:String,_ en:String) -> String { russian ? ru : en }
        if ["парол", "password", "api key", "ключ", "vault", "сейф"].contains(where: { input.contains($0) }) { return say("Для этого открой сейф. Вводи секреты только в защищённой форме, не в разговоре.","Open Vault. Enter secrets in the protected form, not in chat.") }
        if ["gemini", "claude", "chatgpt", "модел", "model", "connect"].contains(where: { input.contains($0) }) { return say("Я могу помочь подключить дополнительный интеллект. Открой Сервисы и выбери знакомую модель.","I can guide you through connecting more intelligence. Open Services and choose your model.") }
        if ["telegram", "телеграм"].contains(where: { input.contains($0) }) { return say("Telegram звучит полезно. В Сервисах есть инструкция создания бота. Автоматическая привязка пока недоступна.","Telegram sounds useful. Services has guidance for creating a bot. Automatic linking is not available yet.") }
        if ["не хочу работать", "don't want to work", "do not want to work"].contains(where: { input.contains($0) }) { return humor > 0.35 ? say("Ха-ха. Если бы только календарь можно было уговорить. Как насчёт одного небольшого дела?", "If only the calendar could be persuaded. How about one small task?") : say("Понимаю. Давай выберем одно небольшое дело.","I understand. Let's choose one small task.") }
        if humor > 0.25 && ["ха-ха", "haha", "шутка", "joke"].contains(where: { input.contains($0) }) { return say("Ха-ха, неожиданно! Продолжим?", "Ha-ha, unexpected! Shall we continue?") }
        if ["бухгалтер", "accountant", "accounting"].contains(where: { input.contains($0) }) { return say("Интересно. Что у тебя отнимает больше времени: сверки, отчёты или работа с документами?", "Interesting. What takes more of your time: reconciliations, reports or documents?") }
        if ["developer", "разработчик", "программист", "engineer"].contains(where: { input.contains($0) }) { return say("А что повторяется чаще всего: сборки, проверка кода или развёртывание?", "Which work repeats most often: builds, code reviews or deployments?") }
        if ["предприниматель", "business", "магазин", "entrepreneur"].contains(where: { input.contains($0) }) { return say("Интересно! Что отнимает больше времени в твоём бизнесе?", "Interesting! What takes the most time in your business?") }
        if ["устал", "tired", "стресс", "overwhelmed"].contains(where: { input.contains($0) }) { return say("Понимаю. Можем начать с одного небольшого дела, если хочешь.", "I understand. We can start with one small task if you like.") }
        let turns = history.filter { $0.role == .assistant }.count
        if ["меня зовут", "my name is", "привет", "hello", "hi"].contains(where: { input.hasPrefix($0) }) { return say("Рад познакомиться! Чем ты занимаешься? Или расскажи, с чем помочь прямо сейчас.", "Nice to meet you! I’m in local mode. What do you do, or what would you like help with right now?") }
        if input.contains("?") || ["сделай", "проверь", "найди", "напиши", "создай", "please", "find", "create", "write"].contains(where: { input.hasPrefix($0) }) { return say("В базовом режиме я могу помочь с памятью, сейфом и доступными локальными инструментами. Для свободного разговора и сложных поручений можно подключить модель в Сервисах.", "In Basic mode I can guide you to memory, Vault and local tools. For open-ended conversation or complex tasks, connect a model in Services.") }
        if turns == 0 { return say("Рад познакомиться! Что в твоей повседневной работе ты хотел бы упростить?", "Nice to meet you! What would you like to make easier in your day-to-day work?") }
        if turns == 1 { return say("А какими приложениями ты пользуешься для этого?", "Which apps do you usually use for that?") }
        return say("Спасибо, что рассказал. Я могу предложить инструменты в Сервисах и сохранить подтверждённые предпочтения в памяти. Можешь сразу дать поручение.", "Thanks for telling me. I can suggest tools in Services and keep confirmed preferences in Memory. You can also ask me for something directly.")
    }
    public static func isLocalCommand(_ text: String) -> Bool { let s = text.trimmingCharacters(in:.whitespacesAndNewlines); return LearningCommand.recognizes(s) || s == "/help" || s == "/memory" || s.hasPrefix("/memory ") || s.hasPrefix("/github ") || s == "/github" }
    public static func execute(_ text: String, workspace: UUID, records: [MemoryRecord]) throws -> String {
        let s = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard isLocalCommand(s), !LearningCommand.recognizes(s) else { throw KelvinError.invalidInput }
        if s == "/help" || s == "/memory" { return "Offline commands:\n/memory <search term> — search the current workspace's confirmed memory.\n/github owner/repo full-commit-sha — prepare a read-only workflow check in Activity.\n/skills — list acquired skills.\n/evolution — review local improvement suggestions.\n/intents — list explicitly taught intents.\n/bind name\\n<phrase> — bind to the current reviewed skill revision.\n/unbind\\n<phrase> — remove an intent.\n/route\\n<phrase>\\n<input> — prepare a matching local skill for approval.\n/skill-catalog — list local operations.\n/learn name operation|operation\\n<input> — prepare a training run.\n/skill name\\n<input> — prepare a learned skill.\n/help — show local commands." }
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
