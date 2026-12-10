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
        guard records.allSatisfy({ $0.workspaceID == workspace && $0.isCurrent && $0.confirmed && $0.shareWithModels }) else { throw KelvinError.denied }
        let texts = messages.map(\.text) + records.map(\.text)
        try rejectSecrets(texts, protectedValues: protectedValues)
    }
    public static func rejectSecrets(_ texts: [String], protectedValues: [String]) throws {
        guard !texts.contains(where: { $0.range(of: #"KVC1-[A-Za-z0-9_-]{43}"#, options: .regularExpression) != nil }) else { throw KelvinError.denied }
        guard !protectedValues.filter({ !$0.isEmpty }).contains(where: { value in texts.contains { $0.contains(value) } }) else { throw KelvinError.denied }
    }
}

/// Local, explicit import of the active text branch of a ChatGPT export.
/// No account credentials, network calls, tools, hidden messages or binary assets.
struct ChatGPTImportPlan: Sendable {
    let conversations: [Conversation]
    let skipped: Int
    var messageCount: Int { conversations.reduce(0) { $0 + $1.messages.count } }
}
enum ChatGPTExportImport {
    static let maximumBytes = 48 * 1024 * 1024
    private struct Export: Decodable {
        let id: String?
        let conversation_id: String?
        let title: String?
        let create_time: Double?
        let current_node: String?
        let mapping: [String: Node]
    }
    private struct Node: Decodable { let parent: String?; let message: Turn? }
    private struct Turn: Decodable {
        struct Author: Decodable { let role: String }
        struct Content: Decodable {
            let content_type: String?
            let parts: [Part]?
        }
        struct Metadata: Decodable { let is_visually_hidden_from_conversation: Bool? }
        let id: String?; let author: Author; let create_time: Double?; let content: Content; let metadata: Metadata?
    }
    private enum Part: Decodable {
        case text(String), other
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let s = try? value.decode(String.self) { self = .text(s) } else { self = .other }
        }
    }
    // Namespaced deterministic UUIDs allow repeat imports and keep deletion tombstones effective.
    // XOR is only an ID mapping, not a cryptographic operation.
    private static func namespaced(_ id: UUID, segment: Int, message: Bool) -> UUID {
        var bytes = withUnsafeBytes(of: id.uuid) { Array($0) }
        let namespace: [UInt8] = message ? [0x6d,0x65,0x73,0x67] : [0x63,0x68,0x61,0x74]
        for i in 0..<4 { bytes[i] ^= namespace[i] }
        for i in 0..<4 { bytes[12+i] ^= UInt8(truncatingIfNeeded: segment >> (i*8)) }
        return UUID(uuid: (bytes[0],bytes[1],bytes[2],bytes[3],bytes[4],bytes[5],bytes[6],bytes[7],bytes[8],bytes[9],bytes[10],bytes[11],bytes[12],bytes[13],bytes[14],bytes[15]))
    }
    static func permits(_ value: String, protectedValues: [String]) -> Bool {
        guard (try? TrustEngine.rejectSecrets([value], protectedValues: protectedValues)) != nil else { return false }
        // Conservative heuristic; not a promise that arbitrary credentials can be detected.
        let pattern = #"(?i)(-----BEGIN [A-Z ]*PRIVATE KEY-----|\b(?:sk-[a-z0-9_-]{12,}|gh[pousr]_[a-z0-9]{16,}|AIza[a-z0-9_-]{20,}|GOCSPX-[a-z0-9_-]{12,}|github_pat_[a-z0-9_]{12,}|AKIA[A-Z0-9]{16})\b|(?:password|passcode|client.secret|api.key|seed.phrase|recovery.phrase|token|secret|пароль|токен|сид-фраза|код разблокировки)\s*[:=]\s*\S+|\bBearer\s+[a-z0-9._~+/-]{8,}|\beyJ[a-z0-9_-]{6,}\.[a-z0-9_-]{6,}\.[a-z0-9_-]{6,}\b|https?://[^\s/@]+:[^\s/@]+@)"#
        return value.range(of: pattern, options: .regularExpression) == nil
    }
    static func parse(_ data: Data, workspace: UUID, protectedValues: [String]) throws -> ChatGPTImportPlan {
        guard data.count <= maximumBytes else { throw KelvinError.budgetExceeded }
        let exports = try JSONDecoder().decode([Export].self, from: data)
        guard exports.count <= 10_000 else { throw KelvinError.budgetExceeded }
        var chats: [Conversation] = [], skipped = 0, seen = Set<UUID>()
        for item in exports {
            try Task.checkCancellation()
            guard let raw = item.conversation_id ?? item.id, let sourceID = UUID(uuidString: raw), let leaf = item.current_node, item.mapping.count <= 100_000, seen.insert(sourceID).inserted else { skipped += 1; continue }
            var chain: [Turn] = [], visited = Set<String>(), cursor: String? = leaf, valid = true
            while let key = cursor {
                guard visited.insert(key).inserted, let node = item.mapping[key] else { valid = false; break }
                if let turn = node.message { chain.append(turn) }; cursor = node.parent
            }
            guard valid else { skipped += 1; continue }
            var messages: [Message] = [], messageIDs = Set<UUID>()
            let title = String((item.title ?? "ChatGPT").prefix(150))
            guard permits(title, protectedValues: protectedValues), title.utf8.count <= 760 else { skipped += 1; continue }
            for turn in chain.reversed() {
                guard let role = Message.Role(rawValue: turn.author.role), turn.metadata?.is_visually_hidden_from_conversation != true else { continue }
                guard turn.content.content_type == "text" || turn.content.content_type == "multimodal_text" else { continue }
                let text = (turn.content.parts ?? []).compactMap { part -> String? in if case .text(let value) = part { return value }; return nil }.joined(separator: "\n")
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                guard let rawID = turn.id, let id = UUID(uuidString: rawID), messageIDs.insert(id).inserted, text.utf8.count <= 200_000, permits(text, protectedValues: protectedValues) else { valid = false; break }
                let timestamp = turn.create_time ?? item.create_time ?? 0
                guard timestamp.isFinite, abs(timestamp) < 253_402_300_799 else { valid = false; break }
                messages.append(Message(id: namespaced(id, segment: 0, message: true), role: role, text: text, date: Date(timeIntervalSince1970: timestamp)))
            }
            guard valid, !messages.isEmpty else { skipped += 1; continue }
            for start in stride(from: 0, to: messages.count, by: ConversationPolicy.limit) {
                let part = start / ConversationPolicy.limit
                let name = title.isEmpty ? "ChatGPT" : title
                var chat = Conversation(id: namespaced(sourceID, segment: part, message: false), workspaceID: workspace, title: messages.count > ConversationPolicy.limit ? "\(name) · \(part + 1)" : name)
                chat.messages = Array(messages[start..<min(start + ConversationPolicy.limit, messages.count)])
                chats.append(chat)
            }
        }
        guard chats.count <= 10_000 else { throw KelvinError.budgetExceeded }
        return ChatGPTImportPlan(conversations: chats, skipped: skipped)
    }
}
