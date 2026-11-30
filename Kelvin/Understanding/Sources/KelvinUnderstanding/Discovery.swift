import Foundation

public struct DiscoveryPrompt: Equatable, Sendable {
    public let predicate: String
    public let category: MemoryCategory
    public let question: String
}
public enum DiscoveryEngine {
    // Explicit opt-in discovery only: no covert capture, no inference from assistant output.
    public static func next(facts: [MemoryFact], scope: MemoryScope, language: String, now: Date = Date()) -> DiscoveryPrompt? {
        let prompts: [(String, MemoryCategory, String, String, String)] = [
            ("profession", .identity, "Чем ты занимаешься?", "What do you do?", "Nima ish bilan shug‘ullanasiz?"),
            ("goals", .goal, "Какую цель ты сейчас считаешь главной?", "What is your main goal now?", "Hozir asosiy maqsadingiz nima?"),
            ("routine", .behavior, "Какие задачи повторяются чаще всего?", "Which tasks do you repeat most often?", "Qaysi vazifalarni tez-tez takrorlaysiz?"),
            ("tools", .procedural, "Какими инструментами ты пользуешься?", "Which tools do you use?", "Qaysi vositalardan foydalanasiz?"),
            ("communication", .preference, "Как тебе удобнее получать ответы?", "How do you prefer to receive answers?", "Javoblarni qanday olishni afzal ko‘rasiz?"),
            ("autonomy", .preference, "Какие действия всегда требуют твоего подтверждения?", "Which actions should always require your approval?", "Qaysi amallar doimo tasdiqlanishi kerak?")
        ]
        let known = Set(facts.filter { $0.scope == scope && $0.status == .confirmed && MemoryText.canonical($0.subject) == "user" && ($0.expires.map { $0 > now } ?? true) }.map { MemoryText.canonical($0.predicate) })
        guard let p = prompts.first(where: { !known.contains($0.0) }) else { return nil }
        let q = language.hasPrefix("uz") ? p.4 : language.hasPrefix("ru") ? p.2 : p.3
        return DiscoveryPrompt(predicate: p.0, category: p.1, question: q)
    }
    public static func candidate(answer: String, prompt: DiscoveryPrompt, event: UUID, date: Date = Date()) -> MemoryInput {
        MemoryInput(category: prompt.category, subject: "user", predicate: prompt.predicate, value: answer, source: .init(kind: .user, event: event, date: date))
    }
}

public enum ExplicitLearning {
    public struct Proposal: Sendable {
        public let input: MemoryInput
        public let requiresReview: Bool
    }
    // Narrow, deterministic extraction. Unknown/free-form facts are not silently persisted.
    // Caller supplies only a genuine user message, not assistant responses or tool content.
    public static func propose(userMessage: String, event: UUID, date: Date = Date()) -> Proposal? {
        let text = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 4096, !MemoryText.containsLikelySecret(text), !text.contains("\n") else { return nil }
        let patterns: [(String, MemoryCategory, String)] = [
            (#"(?i)^(?:запомни(?:,|:)?\s+)?(?:я работаю|моя профессия\s*[-—:])\s+(.+)$"#, .identity, "profession"),
            (#"(?i)^(?:запомни(?:,|:)?\s+)?я предпочитаю\s+(.+)$"#, .preference, "communication"),
            (#"(?i)^моя цель\s*[-—:]\s*(.+)$"#, .goal, "goals"),
            (#"(?i)^(?:remember(?:,|:)?\s+)?i work as\s+(.+)$"#, .identity, "profession"),
            (#"(?i)^(?:remember(?:,|:)?\s+)?i prefer\s+(.+)$"#, .preference, "communication"),
            (#"(?i)^(?:исправление|поправка)[:：]\s*(?:я предпочитаю|отвечай)\s+(.+)$"#, .preference, "communication"),
            (#"(?i)^отвечай(?: мне)?\s+(кратко|подробно|по-русски|по-английски|без эмодзи)[.!]?$"#, .preference, "communication"),
            (#"(?i)^(?:correction:\s*)?please answer\s+(briefly|in detail|in English|in Russian|without emojis)[.!]?$"#, .preference, "communication"),
            (#"(?i)^men\s+(.+?)\s+javoblarni afzal ko[‘’ʻ']raman[.!]?$"#, .preference, "communication"),
            (#"(?i)^my goal is\s+(.+)$"#, .goal, "goals"),
            (#"(?i)^men\s+(.+)\s+bo[‘’ʻ']lib ishlayman[.!]?$"#, .identity, "profession")
        ]
        for (pattern, category, predicate) in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern), let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range(at: 1), in: text) else { continue }
            let value = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!")))
            guard !value.isEmpty, !value.contains("?"), !MemoryText.containsLikelySecret(value) else { return nil }
            return Proposal(input: MemoryInput(category: category, subject: "user", predicate: predicate, value: value, source: .init(kind: .user, event: event, date: date)), requiresReview: true)
        }
        return nil
    }
}
