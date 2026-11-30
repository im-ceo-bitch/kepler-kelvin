import Foundation

public struct VaultItem: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case password, secureNote, apiKey }
    public let id: UUID, workspaceID: UUID
    public let kind: Kind
    public let title: String, username: String
    public let secret: String
    public let createdAt: Date
    public var lastRevealedAt: Date?
    public init(workspace: UUID, kind: Kind, title: String, username: String, secret: String) throws {
        guard !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, title.utf8.count <= 160, username.utf8.count <= 256, !secret.isEmpty, secret.utf8.count <= 8192 else { throw KelvinError.invalidInput }
        id = UUID(); workspaceID = workspace; self.kind = kind; self.title = title; self.username = username; self.secret = secret; createdAt = Date()
    }
    public var summary: VaultItemSummary { .init(id:id,workspaceID:workspaceID,kind:kind,title:title,username:username,lastRevealedAt:lastRevealedAt) }
}
public struct VaultItemSummary: Equatable, Sendable, Identifiable {
    public let id: UUID, workspaceID: UUID
    public let kind: VaultItem.Kind
    public let title: String, username: String
    public let lastRevealedAt: Date?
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
        let save = ["save", "store", "сохрани", "запиши", "положи", "добавь"].contains { s.contains($0) }
        let find = ["find", "open", "show", "retrieve", "найди", "открой", "покажи", "достань"].contains { s.contains($0) }
        let secret = ["password", "пароль", "пароли", "api key", "api-ключ", "ключ доступа", "токен"].contains { s.contains($0) }
        guard (vault || secret), save || find else { return nil }
        if find { return .browse }
        if ["document", "pdf", "документ", "файл"].contains(where: { s.contains($0) }) { return .saveDocument }
        if ["api key", "api-ключ", "ключ", "token", "токен"].contains(where: { s.contains($0) }) { return .saveAccess }
        return secret ? .savePassword : .saveNote
    }
}
