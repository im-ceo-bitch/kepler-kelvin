import Foundation

struct Workspace: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
}
struct Message: Identifiable, Codable, Equatable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    var role: Role
    var text: String
    var date = Date()
    var incomplete = false
}
struct Conversation: Identifiable, Codable, Equatable {
    var id = UUID()
    var workspace: UUID?
    var title: String
    var pinned = false
    var archived: Bool? = nil
    var modified = Date()
    var messages: [Message] = []
}
struct MemoryRecord: Identifiable, Codable, Equatable {
    var id = UUID()
    var workspace: UUID?
    var category: String
    var text: String
    var source = "Пользователь"
    var modified = Date()
    var shareWithModel = false
    var revisions: [MemoryRevision]? = nil
}
struct MemoryRevision: Codable, Equatable {
    var text: String
    var category: String
    var date: Date
}
struct Preferences: Codable, Equatable {
    var name = ""
    var tone = "Кратко и по делу"
    var runtime = "iPhone"
    var appearance = "dark"
    var onboarded = false
    var shareMemory = false
}
struct Archive: Codable, Equatable {
    var schema = 1
    var workspaces: [Workspace] = []
    var conversations: [Conversation] = []
    var memories: [MemoryRecord] = []
    var discovery: [String: String] = [:]
    var preferences = Preferences()
    func validate() throws {
        guard schema == 1, workspaces.count <= 500, conversations.count <= 10000, memories.count <= 50000 else { throw DomainError.invalidArchive }
        let ids = Set(workspaces.map(\.id))
        guard ids.count == workspaces.count,
              Set(conversations.map(\.id)).count == conversations.count,
              Set(memories.map(\.id)).count == memories.count,
              conversations.allSatisfy({ c in (c.workspace == nil || ids.contains(c.workspace!)) && Set(c.messages.map(\.id)).count == c.messages.count }),
              memories.allSatisfy({ $0.workspace == nil || ids.contains($0.workspace!) }) else { throw DomainError.invalidArchive }
    }
    mutating func deleteWorkspace(_ id: UUID) {
        workspaces.removeAll { $0.id == id }; conversations.removeAll { $0.workspace == id }; memories.removeAll { $0.workspace == id }
    }
    static func migrated(workspaces: [Workspace], drafts: [String], discovery: [String:String]) -> Archive {
        var result = Archive(); result.workspaces = workspaces; result.discovery = discovery
        let names = ["role":"Профессия","routine":"Рутина","pain":"Что отнимает время?","tools":"Инструменты","boundaries":"Границы автоматизации"]
        for (old,new) in names where discovery[new] == nil { if let answer=discovery[old] { result.discovery[new]=answer } }
        result.conversations = drafts.map { Conversation(title: String($0.prefix(60)), messages: [Message(role: .user, text: $0)]) }
        return result
    }
}
enum DomainError: LocalizedError {
    case invalidArchive, invalidModel, noKey, invalidResponse, http(Int), truncated, tooLarge, missing, locked
    var errorDescription: String? {
        switch self {
        case .invalidArchive: return "Архив повреждён или не поддерживается."
        case .invalidModel: return "Укажи действительный идентификатор модели."
        case .noKey: return "Подключи API-ключ в Connections."
        case .invalidResponse: return "Некорректный ответ сервиса."
        case .http(let n): return "Сервис вернул HTTP \(n). Проверь доступ, модель и лимиты."
        case .truncated: return "Поток ответа прерван. Результат не завершён."
        case .tooLarge: return "Превышен допустимый размер данных."
        case .missing: return "Запись не найдена."
        case .locked: return "Доступ к защищённому хранилищу не предоставлен."
        }
    }
}
enum ContextEngine {
    static func history(_ conversation: Conversation, maxCharacters: Int = 24000) -> [Message] {
        var budget = maxCharacters; var result: [Message] = []
        for m in conversation.messages.reversed() where !m.incomplete && !m.text.isEmpty {
            if m.text.count > budget { break }
            budget -= m.text.count; result.append(m)
        }
        return result.reversed()
    }
    static func relevant(_ archive: Archive, workspace: UUID?, query: String, limit: Int = 8) -> [MemoryRecord] {
        guard archive.preferences.shareMemory else { return [] }
        let words = Set(query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 2 })
        var scored: [(record: MemoryRecord, score: Int)] = []
        for r in archive.memories where r.workspace == workspace && r.shareWithModel && !r.text.isEmpty {
            let terms = Set(r.text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            let score = words.intersection(terms).count
            if score > 0 { scored.append((r,score)) }
        }
        scored.sort { a,b in a.score == b.score ? a.record.modified > b.record.modified : a.score > b.score }
        return scored.prefix(limit).map { $0.record }
    }
}
