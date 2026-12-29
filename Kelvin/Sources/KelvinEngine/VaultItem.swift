import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

public struct VaultImageGeometry: Codable, Sendable, Equatable {
    public let width: Int
    public let height: Int
    public var aspectRatio: Double? {
        guard width > 0, height > 0, width <= 32768, height <= 32768,
              width <= 120_000_000 / height else { return nil }
        return Double(width) / Double(height)
    }
    static func read(_ bytes: Data) -> Self? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        let orientation = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let rotated = (5...8).contains(orientation)
        let result = Self(width: rotated ? h : w, height: rotated ? w : h)
        return result.aspectRatio == nil ? nil : result
        #else
        return nil
        #endif
    }
}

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
    // Preserve record identity on portable import, even into a different local workspace.
    init(relocating source: VaultItem, to workspace: UUID) {
        id = source.id; workspaceID = workspace; kind = source.kind; title = source.title
        username = source.username; secret = source.secret; fields = source.fields
        serviceName = source.serviceName; projectName = source.projectName; purpose = source.purpose
        excludesOnlineContext = source.excludesOnlineContext
        metadataRevision = source.metadataRevision; createdAt = source.createdAt; lastRevealedAt = nil
    }
    // Explicit initializer for validated portable records; never used to bypass the import validator.
    fileprivate init(portableID: UUID, workspace: UUID, kind: Kind, title: String, username: String, secret: String, fields: [VaultSecretField]?, service: String?, project: String?, purpose: String?, revision: Int?, created: Date) {
        id = portableID; workspaceID = workspace; self.kind = kind; self.title = title; self.username = username; self.secret = secret
        self.fields = fields; serviceName = service; projectName = project; self.purpose = purpose; metadataRevision = revision; createdAt = created; lastRevealedAt = nil
    }
    public var protectedValues: [String] { fields?.map(\.value) ?? [secret] }
    public var summary: VaultItemSummary { .init(id:id,workspaceID:workspaceID,kind:kind,title:title,username:username,lastRevealedAt:lastRevealedAt,serviceName:serviceName,projectName:projectName,purpose:purpose,fields:fields?.map { .init(id:$0.id,label:$0.label) } ?? [.init(id:id,label:kind == .password ? "Password" : kind == .apiKey ? "Access key" : "Secure note")], excludesOnlineContext: excludesOnlineContext) }
    /// Pass receipts may be organized once without sharing metadata on later turns.
    /// Optional for decoding previously encrypted records.
    public var excludesOnlineContext: Bool? = nil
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
    /// Pass receipts may be organized once without sharing metadata on later turns.
    /// Optional for decoding previously encrypted records.
    public var excludesOnlineContext: Bool? = nil
}
public struct VaultSecretField: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var label: String
    public var value: String
    public init(id: UUID = UUID(), label: String = "Password", value: String = "") { self.id = id; self.label = label; self.value = value }
}
public struct VaultFieldSummary: Equatable, Sendable, Identifiable { public let id: UUID; public let label: String }
/// Presentation state only: never stores plaintext, never serializes to history.
public struct VaultRevealWindow: Sendable {
    public static let duration: TimeInterval = 30
    public private(set) var token = UUID()
    public private(set) var field: UUID?
    public private(set) var deadline: Date?
    public init() {}
    public mutating func begin(_ field: UUID) -> UUID {
        reset(); self.field = field; return token
    }
    @discardableResult public mutating func complete(_ request: UUID, now: Date = Date()) -> Bool {
        guard request == token, field != nil, deadline == nil else { return false }
        deadline = now.addingTimeInterval(Self.duration); return true
    }
    public func permits(_ field: UUID, now: Date = Date()) -> Bool {
        self.field == field && (deadline.map { now < $0 } ?? false)
    }
    public mutating func reset() { token = UUID(); field = nil; deadline = nil }
}

/// The document payload is never represented as a chat attachment or a memory record.
public struct VaultDocument: Codable, Sendable, Equatable, Identifiable {
    public static let maximumBytes = 50 * 1024 * 1024
    public let id: UUID
    public let workspaceID: UUID
    // Original filename; a user-entered card title is separate and optional.
    public private(set) var title: String
    public let mediaType: String
    public let bytes: Data
    public let createdAt: Date
    public var cardTitle: String? = nil
    public var caption: String? = nil
    public var imageGeometry: VaultImageGeometry? = nil
    public init(workspace: UUID, title: String, mediaType: String, bytes: Data, cardTitle: String? = nil, caption: String? = nil) throws {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = cardTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 255,
              !name.contains("/"), !name.contains("\\"), !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !bytes.isEmpty, bytes.count <= Self.maximumBytes,
              !mediaType.isEmpty, mediaType.utf8.count <= 255,
              (heading?.utf8.count ?? 0) <= 1000, (description?.utf8.count ?? 0) <= 16000 else { throw KelvinError.invalidInput }
        // Preserve the legacy signature checks. Other file types are opaque, never executable.
        if mediaType == "application/pdf", !bytes.starts(with: Data("%PDF-".utf8)) { throw KelvinError.invalidInput }
        if mediaType == "image/png", !bytes.starts(with: [137,80,78,71,13,10,26,10]) { throw KelvinError.invalidInput }
        if mediaType == "image/jpeg", !bytes.starts(with: [255,216,255]) { throw KelvinError.invalidInput }
        self.id = UUID(); self.workspaceID = workspace; self.title = name; self.mediaType = mediaType; self.bytes = bytes; self.createdAt = Date()
        self.cardTitle = heading.flatMap { $0.isEmpty ? nil : $0 }
        self.caption = description.flatMap { $0.isEmpty ? nil : $0 }
        if mediaType.hasPrefix("image/") { imageGeometry = VaultImageGeometry.read(bytes) }
    }
    func renamed(to title: String) throws -> Self {
        // Reuse the canonical filename validation; do not replace the record's identity.
        let validated = try Self(workspace: workspaceID, title: title, mediaType: mediaType, bytes: bytes, cardTitle: cardTitle, caption: caption)
        var result = self; result.title = validated.title; return result
    }
    /// A copy has a new identity; its bytes and user metadata remain unchanged.
    func copied(to workspace: UUID) throws -> Self {
        var result = try Self(workspace: workspace, title: title, mediaType: mediaType, bytes: bytes, cardTitle: cardTitle, caption: caption)
        result.excludesOnlineContext = excludesOnlineContext
        result.category = category; result.imageGeometry = imageGeometry ?? result.imageGeometry
        return result
    }
    public var summary: VaultDocumentSummary { .init(id: id, title: title, mediaType: mediaType, byteCount: bytes.count, createdAt: createdAt, cardTitle: cardTitle, caption: caption, category: category, imageGeometry: imageGeometry, excludesOnlineContext: excludesOnlineContext) }
    public var category: VaultDocumentCategory? = nil
    /// Pass receipts may be organized once without sharing metadata on later turns.
    /// Optional for decoding previously encrypted records.
    public var excludesOnlineContext: Bool? = nil
}
public enum VaultDocumentCategory: String, Codable, Sendable, CaseIterable {
    case photos, documents, archives, other, work, personal, travel, finance, identity, recovery
    static func organized(_ mediaType: String, name: String, description: String) -> Self {
        let fields = [name, description]
        let options: [(String, Self)] = [("passport", .identity), ("recovery", .recovery), ("ticket", .travel), ("invoice", .finance), ("finance", .finance), ("work", .work), ("personal", .personal)]
        let matches = Set(options.filter { LocalVaultIntelligence.score($0.0, fields) > 0 }.map { $0.1 })
        let specific = matches.subtracting([.work, .personal])
        if specific.count == 1, let category = specific.first { return category }
        return matches.count == 1 ? (matches.first ?? inferred(mediaType, name: name)) : inferred(mediaType, name: name)
    }
    static func inferred(_ mediaType: String, name: String) -> Self {
        if mediaType.hasPrefix("image/") { return .photos }
        let ext = (name as NSString).pathExtension.lowercased()
        if ["zip", "rar", "7z", "tar", "gz"].contains(ext) { return .archives }
        if mediaType.hasPrefix("text/") || ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "csv", "pages", "numbers", "key"].contains(ext) { return .documents }
        return .other
    }
}
public struct VaultDocumentSummary: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let title: String
    public let mediaType: String
    public let byteCount: Int
    public let createdAt: Date
    public var cardTitle: String? = nil
    public var caption: String? = nil
    public var category: VaultDocumentCategory? = nil
    public var imageGeometry: VaultImageGeometry? = nil
    public var resolvedCategory: VaultDocumentCategory { category ?? .inferred(mediaType, name: title) }
    public func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty || LocalVaultIntelligence.score(q, [title, cardTitle ?? "", caption ?? "", resolvedCategory.rawValue]) > 0
    }
    /// Pass receipts may be organized once without sharing metadata on later turns.
    /// Optional for decoding previously encrypted records.
    public var excludesOnlineContext: Bool? = nil
}

/// UI actions, selected explicitly or by the model, never by keyword matching.
public enum VaultIntent: String, Identifiable, Sendable {
    case savePassword, saveAccess, saveNote, saveDocument, browse
    public var id: String { rawValue }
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
        for var item in left.items + right.items where !tombstones.contains(item.cloudID) {
            if var existing = result[item.cloudID], existing != item {
                // An older client can edit metadata while dropping unknown keys.
                // An exclusion survives regardless of revision or merge order.
                if existing.excludesOnlineContext == true || item.excludesOnlineContext == true {
                    existing.excludesOnlineContext = true
                    item.excludesOnlineContext = true
                    result[item.cloudID] = existing
                    if existing == item { continue }
                }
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

// Rank only local, non-secret summary fields. Keep type inference small for the
// iOS Release compiler and preserve deterministic ordering and the ten-result cap.
enum LocalVaultSearch {
    static func cards(_ items: [VaultItemSummary], query: String) -> [VaultItemSummary] {
        let rank: ([String]) -> Int = LocalVaultIntelligence.ranker(query)
        var ranked: [(item: VaultItemSummary, score: Int)] = []
        for item in items {
            var fields: [String] = [item.title, item.serviceName ?? "", item.projectName ?? "", item.purpose ?? "", item.kind.rawValue, item.kind == .password ? "password account" : item.kind == .secureNote ? "note" : "key"]
            for field in item.fields { fields.append(field.label) }
            let score: Int = rank(fields)
            if score > 0 { ranked.append((item: item, score: score)) }
        }
        ranked.sort { left, right in
            if left.score != right.score { return left.score > right.score }
            return left.item.id.uuidString < right.item.id.uuidString
        }
        return ranked.prefix(10).map { $0.item }
    }

    static func documents(_ items: [VaultDocumentSummary], query: String) -> [VaultDocumentSummary] {
        let rank: ([String]) -> Int = LocalVaultIntelligence.ranker(query)
        var ranked: [(item: VaultDocumentSummary, score: Int)] = []
        for item in items {
            let fields: [String] = [item.title, item.cardTitle ?? "", item.caption ?? "", item.resolvedCategory.rawValue, VaultDocumentCategory.inferred(item.mediaType, name: item.title).rawValue, "document"]
            let score: Int = rank(fields)
            if score > 0 { ranked.append((item: item, score: score)) }
        }
        ranked.sort { left, right in
            if left.score != right.score { return left.score > right.score }
            return left.item.id.uuidString < right.item.id.uuidString
        }
        return ranked.prefix(10).map { $0.item }
    }
}

/// Portable wallet imports are additive; the archive never carries deletion instructions.
struct KelvinWalletPayload: Codable, Sendable {
    let version: Int
    let items: [VaultItem]
    init(items: [VaultItem]) { version = 1; self.items = items }
    func checked() throws -> [VaultItem] {
        guard version == 1 else { throw KelvinError.unsupportedVersion }
        return try VaultCloudSnapshot(items: items, deleted: []).validated().items
    }
    func merging(into local: VaultCloudSnapshot, workspaces: Set<UUID>, fallback: UUID) throws -> VaultCloudSnapshot {
        guard workspaces.contains(fallback) else { throw KelvinError.wrongWorkspace }
        let existing = try local.validated()
        var byID = Dictionary(uniqueKeysWithValues: existing.items.map { ($0.cloudID, $0) })
        let deleted = Set(existing.deleted)
        for source in try checked() {
            // If an earlier import relocated this record, keep it there and avoid a duplicate.
            let matches = byID.values.filter { $0.id == source.id }
            guard matches.count <= 1 else { throw KelvinError.denied }
            // Preserve local deletion decisions even if a portable archive changes context.
            guard !deleted.contains(where: { $0.id == source.id }) else { continue }
            let target = matches.count == 1 ? matches[0].workspaceID : (workspaces.contains(source.workspaceID) ? source.workspaceID : fallback)
            let item = VaultItem(relocating: source, to: target)
            guard !deleted.contains(item.cloudID) else { continue }
            if let old = byID[item.cloudID] {
                // Never replace existing secret material or metadata during import.
                guard old.kind == item.kind, old.username == item.username, old.secret == item.secret,
                      old.fields == item.fields, old.createdAt == item.createdAt else { throw KelvinError.denied }
            } else { byID[item.cloudID] = item }
        }
        return try VaultCloudSnapshot(items: Array(byID.values), deleted: existing.deleted).validated()
    }
}

/// The index is encrypted before CloudKit sees it. Digests identify immutable ciphertext assets.
struct KelvinFileRef: Codable, Equatable, Sendable {
    let digest: String
    let parts: Int
    var valid: Bool {
        guard (1...10).contains(parts), digest.utf8.count == 43 else { return false }
        return digest.utf8.allSatisfy { byte in
            if (65...90).contains(byte) || (97...122).contains(byte) { return true }
            return (48...57).contains(byte) || byte == 45 || byte == 95
        }
    }
}
struct KelvinFileIndex: Codable, Equatable, Sendable {
    var version = 1
    var files: [String: KelvinFileRef] = [:]
    var deleted: Set<String> = []
    func checked() throws -> Self {
        guard version == 1, files.count <= 10000, deleted.count <= 50000,
              Set(files.keys).isDisjoint(with: deleted),
              (Array(files.keys) + Array(deleted)).allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }),
              files.values.allSatisfy(\.valid) else { throw KelvinError.invalidInput }
        return self
    }
    static func merge(local: Self, remote: Self, baseline: Self?) throws -> Self {
        _ = try local.checked(); _ = try remote.checked(); if let baseline { _ = try baseline.checked() }
        var result = Self(); result.deleted = local.deleted.union(remote.deleted)
        let ids = Set(local.files.keys).union(remote.files.keys)
        for id in ids {
            let l = local.files[id], r = remote.files[id], b = baseline?.files[id]
            if result.deleted.contains(id) {
                // A deletion racing an edit is a conflict, not a silent data loss.
                if let l, remote.deleted.contains(id), l != b { throw KelvinError.denied }
                if let r, local.deleted.contains(id), r != b { throw KelvinError.denied }
                continue
            }
            if let l, let r, l != r {
                if l == b { result.files[id] = r }
                else if r == b { result.files[id] = l }
                else { throw KelvinError.denied }
            } else { result.files[id] = l ?? r }
        }
        return try result.checked()
    }
}

#if canImport(KelvinPassKit)
import KelvinPassKit

/// Native card metadata is carried inside the authenticated payload, not the public header.
/// Secret values occur only in the projected fields. Earlier Block 04 documents remain readable.
enum KelvinNativeTransfer {
    static let metadataLabel = "Kelvin native metadata v1"
    private struct Metadata: Codable {
        let version: Int
        let workspace: UUID
        let created: Date
        let username: String
        let service: String?
        let project: String?
        let purpose: String?
        let revision: Int?
        let fieldIDs: [UUID]?
        let excludesOnlineContext: Bool?
    }
    static func projection(_ item: VaultItem) throws -> KelvinRecord {
        let kind: KelvinVaultProjection.SourceKind
        switch item.kind { case .password: kind = .password; case .apiKey: kind = .accessKey; case .secureNote: kind = .secureNote }
        return try KelvinVaultProjection.record(id: item.id, kind: kind, title: item.title, username: item.username, secret: item.secret,
            custom: item.fields?.map { .init(label: $0.label, value: $0.value) }, service: item.serviceName, project: item.projectName, purpose: item.purpose, createdAt: item.createdAt)
    }
    static func record(_ item: VaultItem) throws -> KelvinRecord {
        _ = try VaultCloudSnapshot(items: [item], deleted: []).validated()
        let p = try projection(item)
        let metadata = Metadata(version: 1, workspace: item.workspaceID, created: item.createdAt, username: item.username,
            service: item.serviceName, project: item.projectName, purpose: item.purpose, revision: item.metadataRevision, fieldIDs: item.fields?.map(\.id),
            excludesOnlineContext: item.excludesOnlineContext)
        let encoded = try JSONEncoder().encode(metadata).base64EncodedString()
        return KelvinRecord(id: p.id, categoryID: nil, kind: p.kind, title: p.title, createdAtMilliseconds: p.createdAtMilliseconds,
            updatedAtMilliseconds: p.updatedAtMilliseconds, fields: p.fields + [.init(kind: .customText, label: metadataLabel, value: encoded)])
    }
    static func document(title: String, items: [VaultItem]) throws -> KelvinPassKit.KelvinDocument {
        // The native Vault snapshot is bounded to 1024 records. Empty wallets are valid backups.
        let checked = try VaultCloudSnapshot(items: items, deleted: []).validated().items
        let doc = KelvinPassKit.KelvinDocument(manifest: .init(title: title, createdAtMilliseconds: try KelvinVaultProjection.milliseconds(Date())), categories: [], records: try checked.map(record), interfaceSchema: try KelvinInterfaceSchema.standard.encoded())
        try doc.validate(); return doc
    }
    private static func fieldID(_ id: UUID, _ index: Int) -> UUID {
        var b = id.uuid; b.15 ^= UInt8(index + 1); b.14 ^= 0xA5; return UUID(uuid: b)
    }
    static func decode(_ r: KelvinRecord, fallback: UUID) throws -> VaultItem {
        // Refuse fields the current Vault cannot represent instead of silently dropping data.
        guard r.categoryID == nil, !r.favorite, r.updatedAtMilliseconds == r.createdAtMilliseconds else { throw KelvinError.invalidInput }
        let kind: VaultItem.Kind, base: KelvinFieldKind
        switch r.kind { case .account: kind = .password; base = .password; case .note: kind = .secureNote; base = .text; case .digitalKey: kind = .apiKey; base = .secretKey; default: throw KelvinError.invalidInput }
        var fs = r.fields
        var meta: Metadata?
        if let last = fs.last, last.kind == .customText, last.label == metadataLabel {
            guard last.value.utf8.count <= 16_384, let bytes = Data(base64Encoded: last.value) else { throw KelvinError.invalidInput }
            let decoded = try JSONDecoder().decode(Metadata.self, from: bytes)
            guard decoded.version == 1 else { throw KelvinError.unsupportedVersion }; meta = decoded; fs.removeLast()
        }
        var username = "", service: String?, project: String?, purpose: String?
        if fs.first?.kind == .username, fs.first?.label == "Username" { username = fs.removeFirst().value }
        if fs.first?.kind == .customText, fs.first?.label == "Service" { service = fs.removeFirst().value }
        if fs.first?.kind == .customText, fs.first?.label == "Project" { project = fs.removeFirst().value }
        if fs.first?.kind == .customText, fs.first?.label == "Purpose" { purpose = fs.removeFirst().value }
        guard let first = fs.first, !first.value.isEmpty else { throw KelvinError.invalidInput }
        let custom: [VaultSecretField]?
        if fs.allSatisfy({ $0.kind == .customSecret }) {
            guard fs.count <= 12, meta == nil || meta?.fieldIDs?.count == fs.count else { throw KelvinError.invalidInput }
            custom = fs.enumerated().map { index, field in .init(id: meta?.fieldIDs?[index] ?? fieldID(r.id, index), label: field.label, value: field.value) }
        } else {
            guard fs.count == 1, first.kind == base, meta?.fieldIDs == nil else { throw KelvinError.invalidInput }; custom = nil
        }
        var item = VaultItem(portableID: r.id, workspace: meta?.workspace ?? fallback, kind: kind, title: r.title, username: meta?.username ?? username,
            secret: first.value, fields: custom, service: meta == nil ? service : meta?.service, project: meta == nil ? project : meta?.project,
            purpose: meta == nil ? purpose : meta?.purpose, revision: meta?.revision, created: meta?.created ?? Date(timeIntervalSince1970: Double(r.createdAtMilliseconds) / 1000))
        item.excludesOnlineContext = meta?.excludesOnlineContext
        _ = try VaultCloudSnapshot(items: [item], deleted: []).validated()
        let projected = try projection(item)
        // Float round-tripping of old millisecond timestamps can differ by one millisecond.
        guard projected.fields == Array(r.fields.dropLast(meta == nil ? 0 : 1)),
              meta == nil || projected.createdAtMilliseconds == r.createdAtMilliseconds else { throw KelvinError.invalidInput }
        return item
    }
    struct Report: Equatable, Sendable {
        var added = 0, duplicates = 0, conflicts = 0, deleted = 0, unsupported = 0, relocated = 0
    }
    struct Plan: Equatable, Sendable {
        let baseline: VaultCloudSnapshot
        let result: VaultCloudSnapshot
        let report: Report
    }
    /// Portable transaction boundary for the native storage adapter. Writes must be create-only.
    /// A process kill cannot be caught; a subsequent import safely detects already inserted IDs.
    static func insertAdditions(_ plan: Plan, current: VaultCloudSnapshot,
                                insert: (VaultCloudID, Data) throws -> Void,
                                rollback: (VaultCloudID) throws -> Void) throws {
        let local = try current.validated()
        guard local == plan.baseline else { throw KelvinError.denied }
        let result = try plan.result.validated()
        let existing = Dictionary(uniqueKeysWithValues: local.items.map { ($0.cloudID, $0) })
        let next = Dictionary(uniqueKeysWithValues: result.items.map { ($0.cloudID, $0) })
        guard result.deleted == local.deleted, existing.allSatisfy({ next[$0.key] == $0.value }) else { throw KelvinError.denied }
        let additions = try result.items.filter { existing[$0.cloudID] == nil }.map { ($0.cloudID, try JSONEncoder().encode($0)) }
        guard additions.count == plan.report.added else { throw KelvinError.denied }
        var inserted: [VaultCloudID] = []
        do {
            for (id, bytes) in additions { try insert(id, bytes); inserted.append(id) }
        } catch {
            var rollbackFailed = false
            for id in inserted.reversed() { do { try rollback(id) } catch { rollbackFailed = true } }
            if rollbackFailed { throw KelvinError.denied }
            throw error
        }
    }
    // Keep existing cards and tombstones. Conflicts and unsupported records require explicit review.
    static func plan(records: [KelvinRecord], local: VaultCloudSnapshot, workspaces: Set<UUID>, fallback: UUID) throws -> Plan {
        let local = try local.validated()
        guard workspaces.contains(fallback), records.count <= KelvinPassLimits.maxRecords, Set(records.map(\.id)).count == records.count else { throw KelvinError.invalidInput }
        let existing = Dictionary(grouping: local.items, by: \.id)
        let deletedIDs = Set(local.deleted.map(\.id))
        var additions: [VaultItem] = [], report = Report()
        for r in records {
            let source: VaultItem
            do { source = try decode(r, fallback: fallback) } catch { report.unsupported += 1; continue }
            if deletedIDs.contains(r.id) { report.deleted += 1; continue }
            if let matches = existing[r.id] {
                if matches.count == 1, let old = matches.first {
                    let moved = VaultItem(relocating: source, to: old.workspaceID)
                    if old == moved { report.duplicates += 1; continue }
                    // A Block 04 projection lacked exact field IDs and timestamps. Compare the
                    // original authenticated projection to the existing record without replacing it.
                    if !(r.fields.last?.kind == .customText && r.fields.last?.label == metadataLabel), (try? projection(old)) == r { report.duplicates += 1; continue }
                }
                report.conflicts += 1; continue
            }
            let destination = workspaces.contains(source.workspaceID) ? source.workspaceID : fallback
            if destination != source.workspaceID { report.relocated += 1 }
            additions.append(VaultItem(relocating: source, to: destination)); report.added += 1
        }
        let result = try VaultCloudSnapshot(items: local.items + additions, deleted: local.deleted).validated()
        return Plan(baseline: local, result: result, report: report)
    }
}
#endif
