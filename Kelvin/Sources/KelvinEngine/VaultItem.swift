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
