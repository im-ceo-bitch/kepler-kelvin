import Foundation

public struct VaultItem: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case password, secureNote, apiKey }
    public let id: UUID, workspaceID: UUID
    public let kind: Kind
    public var title: String
    public let username: String
    public let secret: String
    public var fields: [VaultSecretField]?
    public var serviceName: String?
    public var projectName: String?
    public var purpose: String?
    public var metadataRevision: Int?
    public let createdAt: Date
    public var lastRevealedAt: Date?
    public init(workspace: UUID, kind: Kind, title: String, username: String, secret: String) throws {
        guard !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, title.utf8.count <= 160, username.utf8.count <= 256, !secret.isEmpty, secret.utf8.count <= 8192 else { throw KelvinError.invalidInput }
        id = UUID(); workspaceID = workspace; self.kind = kind; self.title = title; self.username = username; self.secret = secret; createdAt = Date()
    }
    public init(workspace: UUID, title: String, service: String, project: String, fields: [VaultSecretField], classifiedKind: Kind? = nil) throws {
        guard !fields.isEmpty, fields.count <= 12, service.utf8.count <= 120, project.utf8.count <= 120,
              Set(fields.map(\.id)).count == fields.count, fields.allSatisfy({ !$0.label.isEmpty && $0.label.utf8.count <= 80 && !$0.value.isEmpty && $0.value.utf8.count <= 8192 }) else { throw KelvinError.invalidInput }
        try self.init(workspace: workspace, kind: classifiedKind ?? (fields.allSatisfy { $0.label == "Password" } ? .password : .apiKey), title: title, username: "", secret: fields[0].value)
        self.fields = fields; serviceName = service; projectName = project
    }
    public var protectedValues: [String] { fields?.map(\.value) ?? [secret] }
    public var summary: VaultItemSummary { .init(id:id,workspaceID:workspaceID,kind:kind,title:title,username:username,lastRevealedAt:lastRevealedAt,serviceName:serviceName,projectName:projectName,purpose:purpose,fields:fields?.map { .init(id:$0.id,label:$0.label) } ?? [.init(id:id,label:kind == .password ? "Password" : kind == .apiKey ? "Access key" : "Secure note")]) }
}
public struct VaultItemSummary: Equatable, Sendable, Identifiable {
    public let id: UUID, workspaceID: UUID
    public let kind: VaultItem.Kind
    public let title: String
    public let username: String
    public let lastRevealedAt: Date?
    public let serviceName: String?, projectName: String?
    public let purpose: String?
    public let fields: [VaultFieldSummary]
}
public struct VaultSecretField: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var label: String
    public var value: String
    public init(id: UUID = UUID(), label: String = "Password", value: String = "") { self.id = id; self.label = label; self.value = value }
}
public struct VaultFieldSummary: Equatable, Sendable, Identifiable { public let id: UUID; public let label: String }
public enum VaultSearch {
    public static func terms(_ input: String) -> Set<String> {
        let stop: Set<String> = ["найди","найти","покажи","открой","достань","мне","мой","мои","для","от","из","в","сейфе","сейф","хранилище","find","show","open","retrieve","my","for","the","in","vault","ключи","ключ","пароли","пароль","password","passwords","keys","key","access","данные"]
        let words = input.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 && !stop.contains($0) }
        return Set(words.map { word in
            if word.hasPrefix("аутентификац") || word.hasPrefix("авторизац") || ["oauth","authentication","auth","login","signin"].contains(word) { return "oauth" }
            if ["гугл","google"].contains(word) { return "google" }
            if ["келвин","kelvin"].contains(word) { return "kelvin" }
            return word
        })
    }
    public static func rank(_ items: [VaultItemSummary], query: String) -> [VaultItemSummary] {
        let tokens = terms(query)
        guard !tokens.isEmpty else { return items }
        var ranked: [(item: VaultItemSummary, score: Int)] = []
        for item in items {
            let metadata = [item.title, item.serviceName ?? "", item.projectName ?? "", item.purpose ?? "", item.kind.rawValue] + item.fields.map(\.label)
            let score = terms(metadata.joined(separator: " ")).intersection(tokens).count
            if score > 0 { ranked.append((item, score)) }
        }
        ranked.sort { lhs, rhs in
            if lhs.score == rhs.score { return lhs.item.title < rhs.item.title }
            return lhs.score > rhs.score
        }
        return ranked.map { $0.item }
    }
}

/// The document payload is never represented as a chat attachment or a memory record.
public struct VaultDocument: Codable, Sendable, Equatable {
    public static let maximumBytes = 10 * 1024 * 1024
    public let id: UUID
    public let workspaceID: UUID
    public let title: String
    public let mediaType: String
    public let bytes: Data
    public let createdAt: Date
    public init(workspace: UUID, title: String, mediaType: String, bytes: Data) throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 255,
              !bytes.isEmpty, bytes.count <= Self.maximumBytes,
              ["application/pdf", "image/png", "image/jpeg"].contains(mediaType) else { throw KelvinError.invalidInput }
        let valid = mediaType == "application/pdf" ? bytes.starts(with: Data("%PDF-".utf8)) : mediaType == "image/png" ? bytes.starts(with: [137,80,78,71,13,10,26,10]) : bytes.starts(with: [255,216,255])
        guard valid else { throw KelvinError.invalidInput }
        self.id = UUID(); self.workspaceID = workspace; self.title = title; self.mediaType = mediaType; self.bytes = bytes; self.createdAt = Date()
    }
    public var summary: VaultDocumentSummary { .init(id: id, title: title, mediaType: mediaType, byteCount: bytes.count, createdAt: createdAt) }
}
public struct VaultDocumentSummary: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let title: String
    public let mediaType: String
    public let byteCount: Int
    public let createdAt: Date
}

/// Explicit private commands are routed before a chat message can be persisted or sent.
public enum VaultIntent: String, Identifiable, Sendable {
    case savePassword, saveAccess, saveNote, saveDocument, browse
    public var id: String { rawValue }
    public static func detect(_ text: String) -> Self? {
        let s = text.lowercased()
        let vault = ["vault", "сейф", "хранилищ"].contains { s.contains($0) }
        let save = ["save", "store", "сохрани", "запиши", "положи", "добавь", "запомни"].contains { s.contains($0) }
        let find = ["find", "open", "show", "retrieve", "найди", "открой", "покажи", "достань"].contains { s.contains($0) }
        let secret = ["password", "пароль", "пароли", "парол", "api key", "api-ключ", "ключ", "client id", "client secret", "токен", "credentials", "secret"].contains { s.contains($0) }
        guard (vault || secret), save || find else { return nil }
        if find { return .browse }
        if ["document", "pdf", "документ", "файл"].contains(where: { s.contains($0) }) { return .saveDocument }
        if ["api key", "api-ключ", "ключ", "token", "токен", "client id", "client secret", "credentials"].contains(where: { s.contains($0) }) { return .saveAccess }
        return secret ? .savePassword : .saveNote
    }
}

// Cloud v1 syncs immutable credential cards, not documents, provider tokens or memory.
public struct VaultCloudID: Codable, Hashable, Sendable {
    public let workspaceID: UUID
    public let id: UUID
    public init(workspaceID: UUID, id: UUID) { self.workspaceID = workspaceID; self.id = id }
    var sortKey: String { workspaceID.uuidString + "/" + id.uuidString }
}
public struct VaultCloudSnapshot: Codable, Equatable, Sendable {
    public static let maximumBytes = 512 * 1024
    public let version: Int
    public let items: [VaultItem]
    public let deleted: [VaultCloudID]
    public init(items: [VaultItem], deleted: [VaultCloudID]) {
        version = 1
        self.items = items.map { var item = $0; item.lastRevealedAt = nil; return item }.sorted { $0.cloudID.sortKey < $1.cloudID.sortKey }
        self.deleted = deleted.sorted { $0.sortKey < $1.sortKey }
    }
    public func validated() throws -> Self {
        guard version == 1, items.count <= 1024, deleted.count <= 8192,
              Set(items.map(\.cloudID)).count == items.count, Set(deleted).count == deleted.count else { throw KelvinError.invalidInput }
        let tombstones = Set(deleted)
        for item in items {
            guard !tombstones.contains(item.cloudID), !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  item.title.utf8.count <= 160, item.username.utf8.count <= 256, !item.secret.isEmpty, item.secret.utf8.count <= 8192,
                  (item.serviceName ?? "").utf8.count <= 120, (item.projectName ?? "").utf8.count <= 120,
                  (item.purpose ?? "").utf8.count <= 1000, (0...1_000_000).contains(item.metadataRevision ?? 0) else { throw KelvinError.invalidInput }
            if let fields = item.fields {
                guard !fields.isEmpty, fields.count <= 12, fields.first?.value == item.secret,
                      Set(fields.map(\.id)).count == fields.count,
                      fields.allSatisfy({ !$0.label.isEmpty && $0.label.utf8.count <= 80 && !$0.value.isEmpty && $0.value.utf8.count <= 8192 }) else { throw KelvinError.invalidInput }
            }
        }
        return Self(items: items, deleted: deleted)
    }
    public func merged(with other: Self) throws -> Self {
        let left = try validated(), right = try other.validated()
        let tombstones = Set(left.deleted).union(right.deleted)
        var result: [VaultCloudID: VaultItem] = [:]
        for item in left.items + right.items where !tombstones.contains(item.cloudID) {
            if let existing = result[item.cloudID], existing != item {
                // Revisions may change descriptive metadata only; secret material stays immutable.
                guard existing.kind == item.kind, existing.username == item.username, existing.secret == item.secret,
                      existing.fields == item.fields, existing.createdAt == item.createdAt,
                      (existing.metadataRevision ?? 0) != (item.metadataRevision ?? 0) else { throw KelvinError.denied }
                if (existing.metadataRevision ?? 0) > (item.metadataRevision ?? 0) { continue }
            }
            result[item.cloudID] = item
        }
        return try Self(items: Array(result.values), deleted: Array(tombstones)).validated()
    }
}
extension VaultItem {
    public var cloudID: VaultCloudID { .init(workspaceID: workspaceID, id: id) }
}
