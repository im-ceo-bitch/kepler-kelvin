import Foundation

/// This token is issued only by a successful security-engine open/recover call.
/// It is not a continuing authorization grant. The host must release it on lock.
public struct KelvinAuthenticatedDocument: Sendable {
    public let document: KelvinDocument
    internal init(_ document: KelvinDocument) { self.document = document }
}
public extension KelvinPassSecurityEngine {
    static func openForRendering(_ bytes: Data, password: String) throws -> KelvinAuthenticatedDocument {
        KelvinAuthenticatedDocument(try open(bytes, password: password))
    }
    static func recoverForRendering(_ bytes: Data, recoveryKey: String) throws -> KelvinAuthenticatedDocument {
        KelvinAuthenticatedDocument(try recover(bytes, recoveryKey: recoveryKey))
    }
}

public struct KelvinRenderedSection: Sendable, Identifiable {
    public let id: Int
    public let definition: KelvinInterfaceSection
    public let recordIDs: [UUID]
}

/// Immutable in-memory presentation index; it cannot execute document instructions.
/// Each record belongs to exactly one rendered section, first selector wins.
/// Category browser is a separate view, not another copy of the records.
public struct KelvinDocumentPresentation: Sendable {
    public let schema: KelvinInterfaceSchema
    public let manifest: KelvinDocumentManifest
    public let sections: [KelvinRenderedSection]
    public let recordOrder: [UUID]
    private let recordsByID: [UUID: KelvinRecord]
    private let categoriesByID: [UUID: KelvinCategory]
    private let categoryChildren: [UUID?: [UUID]]
    private let categoryRecords: [UUID?: [UUID]]
    public init(_ authenticated: KelvinAuthenticatedDocument) throws {
        try self.init(validatedDocument: authenticated.document)
    }
    internal init(validatedDocument document: KelvinDocument) throws {
        let schema = try document.resolvedInterface()
        self.schema = schema; manifest = document.manifest
        recordsByID = Dictionary(uniqueKeysWithValues: document.records.map { ($0.id, $0) })
        let categories = Dictionary(uniqueKeysWithValues: document.categories.map { ($0.id, $0) })
        categoriesByID = categories
        recordOrder = document.records.map(\.id)
        categoryChildren = Dictionary(grouping: document.categories, by: \.parentID).mapValues { $0.map(\.id) }
        categoryRecords = Dictionary(grouping: document.records, by: \.categoryID).mapValues { $0.map(\.id) }
        var kindIndex: [KelvinRecordKind: Int] = [:], recordIndex: [UUID: Int] = [:]
        var exactCategory: [UUID: Int] = [:], subtreeCategory: [UUID: Int] = [:]
        var favoriteIndex: Int?, remaining = schema.sections.count - 1
        for (i, section) in schema.sections.enumerated() {
            switch section.source {
            case let .kind(kind): kindIndex[kind] = i
            case let .record(id): recordIndex[id] = i
            case let .category(id, descendants): if descendants { subtreeCategory[id] = i } else { exactCategory[id] = i }
            case .favorites: favoriteIndex = i
            case .remaining: remaining = i
            }
        }
        // Precompute category precedence once (at most 64 ancestor steps per category).
        var categoryIndex: [UUID: Int] = [:]
        for c in document.categories {
            var best = exactCategory[c.id] ?? remaining, cursor: UUID? = c.id
            while let id = cursor {
                if let index = subtreeCategory[id] { best = min(best, index) }
                cursor = categories[id]?.parentID
            }
            categoryIndex[c.id] = best
        }
        var buckets = Array(repeating: [KelvinRecord](), count: schema.sections.count)
        for record in document.records {
            var i = min(recordIndex[record.id] ?? remaining, kindIndex[record.kind] ?? remaining)
            if let category = record.categoryID { i = min(i, categoryIndex[category] ?? remaining) }
            if record.favorite, let favoriteIndex { i = min(i, favoriteIndex) }
            buckets[i].append(record)
        }
        sections = schema.sections.enumerated().map { i, section in
            let ordered: [KelvinRecord]
            switch section.sort {
            case .documentOrder: ordered = buckets[i]
            case .title: ordered = buckets[i].enumerated().sorted { a,b in
                a.element.title == b.element.title ? a.offset < b.offset : a.element.title < b.element.title
            }.map(\.element)
            case .newest: ordered = buckets[i].enumerated().sorted { a,b in
                a.element.updatedAtMilliseconds == b.element.updatedAtMilliseconds ? a.offset < b.offset : a.element.updatedAtMilliseconds > b.element.updatedAtMilliseconds
            }.map(\.element)
            }
            return KelvinRenderedSection(id: i, definition: section, recordIDs: ordered.map(\.id))
        }
    }
    public func record(_ id: UUID) -> KelvinRecord? { recordsByID[id] }
    public func category(_ id: UUID) -> KelvinCategory? { categoriesByID[id] }
    public func childCategories(of id: UUID?) -> [UUID] { categoryChildren[id] ?? [] }
    public func records(in id: UUID?) -> [UUID] { categoryRecords[id] ?? [] }
    /// Searches only record titles, category titles and field labels, never secret values.
    /// Results remain in document order; query length is bounded and cancellation is cooperative.
    public static func boundedSearchQuery(_ query: String) -> String {
        // Avoid unbounded grapheme clusters or paste input; preserve whole UTF-8 scalars.
        if query.utf8.count <= 1024 { return String(query.prefix(256)) }
        var bytes = Data(query.utf8.prefix(1024))
        while !bytes.isEmpty, String(data: bytes, encoding: .utf8) == nil { bytes.removeLast() }
        return String(String(decoding: bytes, as: UTF8.self).prefix(256))
    }
    public func search(_ query: String) -> [UUID] {
        let query = Self.boundedSearchQuery(query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var matches: [UUID] = []
        var matchingCategories = Set<UUID>()
        func contains(_ string: String) -> Bool { string.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        for (id, category) in categoriesByID {
            if Task.isCancelled { return [] }
            if contains(category.title) { matchingCategories.insert(id) }
        }
        for id in recordOrder {
            if Task.isCancelled { return [] }
            guard let r = recordsByID[id] else { continue }
            if contains(r.title) || r.categoryID.map({ matchingCategories.contains($0) }) == true || r.fields.contains(where: { contains($0.label) }) { matches.append(id) }
        }
        return matches
    }
}
