import Foundation
/// Deterministic retrieval only. No local model, embeddings, or automatic learning.
public enum ContextEngine {
    public static func select(query: String, workspace: UUID, records: [MemoryRecord], byteBudget: Int = 1800) -> [MemoryRecord] {
        func tokens(_ text: String) -> Set<String> { Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
        let terms = tokens(query)
        let candidates = records.filter { $0.workspaceID == workspace && $0.isCurrent && $0.confirmed && $0.shareWithModels }
        var ranked: [(MemoryRecord, Int)] = []
        for record in candidates { let score = terms.intersection(tokens(record.text)).count; if score > 0 { ranked.append((record, score)) } }
        ranked.sort { a, b in if a.1 == b.1 { return a.0.updatedAt > b.0.updatedAt }; return a.1 > b.1 }
        var remaining = byteBudget; var result: [MemoryRecord] = []
        for (record, _) in ranked where record.text.utf8.count + 16 <= remaining { result.append(record); remaining -= record.text.utf8.count + 16 }
        return result
    }
}

/// A provider's verified input limit is optional: the current subscription catalog
/// only exposes eligible model slugs. Never infer capacity from a model's name.
public enum InfiniteContextBudget {
    public static let transportBytes = 262_144
    public static let defaultBytes = 32_768
    public static func bytes(verifiedContextTokens: Int? = nil, reservedOutputTokens: Int = 8192) -> Int {
        guard let tokens = verifiedContextTokens, tokens > 0 else { return defaultBytes }
        // One token per UTF-8 byte is intentionally conservative for ordinary text.
        // The actual provider tokenizer and request overhead may differ.
        let reserve = max(1024, min(reservedOutputTokens, tokens / 2))
        return max(1024, min(transportBytes, tokens - reserve - min(512, tokens / 8)))
    }
}

/// Internal provenance stays local. No UUIDs, files or protected values are encoded in model text.
public struct RelatedContext: Sendable {
    public let conversationID: UUID
    public let messages: [Message]
    public init(conversationID: UUID, messages: [Message]) { self.conversationID = conversationID; self.messages = messages }
}
public struct ContextPlan: Sendable {
    public let prompt: String
    public let memory: [MemoryRecord]
    public let history: [Message]
    public let related: [RelatedContext]
}

public enum GlobalContextSelection {
    public static func terms(_ query: String) -> Set<String> {
        let stop: Set<String> = ["что", "как", "это", "для", "мне", "мы", "вот", "про", "который", "the", "and", "what", "how", "for", "with", "about", "please"]
        return Set(query.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 3 && !stop.contains(String($0)) }.prefix(24).map(String.init))
    }
    public static func score(_ text: String, terms: Set<String>) -> Int {
        guard !terms.isEmpty else { return 0 }
        let words = Set(text.prefix(12_000).lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let exact = terms.intersection(words)
        // Bounded prefix match for inflections and end-of-word typos. This is candidate recall,
        // not a semantic embedding; the provider subsequently selects by meaning.
        let prefixes = Set(words.filter { $0.count >= 5 }.map { String($0.prefix(4)) })
        let fuzzy = terms.subtracting(exact).filter { $0.count >= 5 && prefixes.contains(String($0.prefix(4))) }.count
        return 3 * exact.count + fuzzy
    }
    public static func safeTurn(_ message: Message) -> Bool {
        !message.text.isEmpty && message.passOperation == nil && (message.protectedAttachmentCount ?? 0) == 0 && (message.vaultCardIDs ?? []).isEmpty && (message.vaultDocumentIDs ?? []).isEmpty && (message.attachments ?? []).isEmpty
    }
    // Remove both sides of a protected exchange, even in legacy mixed chats.
    public static func safeHistory(_ history: [Message]) -> [Message] {
        var excluded = Set(history.filter { !safeTurn($0) }.map(\.id))
        var lastUser: UUID?
        for turn in history {
            if turn.role == .user { lastUser = turn.id }
            else if !safeTurn(turn), let user = turn.replyToID ?? lastUser { excluded.insert(user) }
        }
        lastUser = nil
        for turn in history {
            if turn.role == .user { lastUser = turn.id }
            else if let user = turn.replyToID ?? lastUser, excluded.contains(user) { excluded.insert(turn.id) }
        }
        return history.filter { !excluded.contains($0.id) && safeTurn($0) }
    }
    public static func memory(query: String, records: [MemoryRecord], workspace: UUID, before: Date? = nil, permits: @escaping (String) -> Bool) -> [MemoryRecord] {
        let q = terms(query)
        let eligible = records.filter { record in
            record.workspaceID == workspace && record.isCurrent && record.confirmed && record.shareWithModels && (before.map { record.updatedAt <= $0 } ?? true)
        }
        var ranked: [(record: MemoryRecord, score: Int)] = eligible.map { ($0, score($0.text, terms: q)) }
        ranked.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.record.updatedAt != b.record.updatedAt { return a.record.updatedAt > b.record.updatedAt }
            return a.record.id.uuidString < b.record.id.uuidString
        }
        return Array(ranked.lazy.map(\.record).filter { permits($0.text) }.prefix(80))
    }
}
