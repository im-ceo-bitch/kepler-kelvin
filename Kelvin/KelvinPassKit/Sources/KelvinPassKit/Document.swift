import Foundation

public enum KelvinRecordKind: UInt8, CaseIterable, Sendable {
    case account = 1, note, digitalKey, bankCard, authentication, personalText
}
public enum KelvinFieldKind: UInt8, CaseIterable, Sendable {
    case username = 1, password, website, text, secretKey, cardNumber, cardholder, expiry, securityCode, totpSecret, recoveryCode, customText, customSecret
    public var isSecret: Bool {
        switch self {
        case .username, .website, .cardholder, .expiry: return false
        default: return true
        }
    }
}
public struct KelvinField: Equatable, Sendable {
    public let kind: KelvinFieldKind
    public let label: String
    public let value: String
    public init(kind: KelvinFieldKind, label: String, value: String) { self.kind = kind; self.label = label; self.value = value }
}
public struct KelvinCategory: Equatable, Sendable {
    public let id: UUID
    public let parentID: UUID?
    public let title: String
    public init(id: UUID = UUID(), parentID: UUID? = nil, title: String) { self.id = id; self.parentID = parentID; self.title = title }
}
public struct KelvinRecord: Equatable, Sendable {
    public let id: UUID
    public let categoryID: UUID?
    public let kind: KelvinRecordKind
    public let title: String
    public let favorite: Bool
    public let createdAtMilliseconds: Int64
    public let updatedAtMilliseconds: Int64
    public let fields: [KelvinField]
    public init(id: UUID = UUID(), categoryID: UUID? = nil, kind: KelvinRecordKind, title: String, favorite: Bool = false, createdAtMilliseconds: Int64, updatedAtMilliseconds: Int64, fields: [KelvinField]) {
        self.id = id; self.categoryID = categoryID; self.kind = kind; self.title = title; self.favorite = favorite
        self.createdAtMilliseconds = createdAtMilliseconds; self.updatedAtMilliseconds = updatedAtMilliseconds; self.fields = fields
    }
}
public struct KelvinDocumentManifest: Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let createdAtMilliseconds: Int64
    public init(id: UUID = UUID(), title: String, createdAtMilliseconds: Int64) {
        self.id = id; self.title = title; self.createdAtMilliseconds = createdAtMilliseconds
    }
}
/// In-memory plaintext. Not a file format, never persist/log/send to analytics or AI.
public struct KelvinDocument: Equatable, Sendable {
    public let manifest: KelvinDocumentManifest
    public let categories: [KelvinCategory]
    public let records: [KelvinRecord]
    /// Encoded KelvinInterfaceSchema; empty means the legacy default presentation.
    /// Always protected by the payload AEAD when written to a file.
    public let interfaceSchema: Data
    public init(manifest: KelvinDocumentManifest, categories: [KelvinCategory], records: [KelvinRecord], interfaceSchema: Data = Data()) {
        self.manifest = manifest; self.categories = categories; self.records = records; self.interfaceSchema = interfaceSchema
    }
    public func validate() throws {
        func title(_ s: String) throws {
            guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw KelvinPassError.invalidValue }
            guard s.utf8.count <= KelvinPassLimits.maxTitleBytes else { throw KelvinPassError.limitExceeded }
        }
        func timestamp(_ t: Int64) throws {
            // Unix milliseconds, 1970 through year 9999. Avoid overflow in adapters.
            guard (0...253_402_300_799_999).contains(t) else { throw KelvinPassError.invalidValue }
        }
        try title(manifest.title); try timestamp(manifest.createdAtMilliseconds)
        guard categories.count <= KelvinPassLimits.maxCategories, records.count <= KelvinPassLimits.maxRecords,
              interfaceSchema.count <= KelvinPassLimits.maxSchemaBytes else { throw KelvinPassError.limitExceeded }
        let schema = try KelvinInterfaceSchema.decode(interfaceSchema)
        var allIDs: Set<UUID> = [manifest.id]
        var byID: [UUID: KelvinCategory] = [:]
        for c in categories {
            try title(c.title)
            guard allIDs.insert(c.id).inserted else { throw KelvinPassError.duplicateIdentifier }
            byID[c.id] = c
        }
        // Bounded traversal per category; no recursion, cycle detection independent of ordering.
        for c in categories {
            var cursor = c.parentID, visited: Set<UUID> = [c.id]
            while let id = cursor {
                guard let parent = byID[id] else { throw KelvinPassError.missingReference }
                guard visited.insert(id).inserted else { throw KelvinPassError.cyclicCategory }
                guard visited.count <= KelvinPassLimits.maxCategoryDepth else { throw KelvinPassError.limitExceeded }
                cursor = parent.parentID
            }
        }
        var totalTextBytes = manifest.title.utf8.count + categories.reduce(0) { $0 + $1.title.utf8.count }
        for r in records {
            guard allIDs.insert(r.id).inserted else { throw KelvinPassError.duplicateIdentifier }
            if let c = r.categoryID, byID[c] == nil { throw KelvinPassError.missingReference }
            try title(r.title); try timestamp(r.createdAtMilliseconds); try timestamp(r.updatedAtMilliseconds)
            guard r.updatedAtMilliseconds >= r.createdAtMilliseconds, !r.fields.isEmpty else { throw KelvinPassError.invalidValue }
            guard r.fields.count <= KelvinPassLimits.maxFieldsPerRecord else { throw KelvinPassError.limitExceeded }
            totalTextBytes += r.title.utf8.count
            for f in r.fields {
                try title(f.label)
                guard f.value.utf8.count <= KelvinPassLimits.maxStringBytes else { throw KelvinPassError.limitExceeded }
                totalTextBytes += f.label.utf8.count + f.value.utf8.count
                guard totalTextBytes <= KelvinPassLimits.maxPayloadBytes else { throw KelvinPassError.limitExceeded }
            }
        }
        try schema.validateReferences(categories: Set(byID.keys), records: Set(records.map(\.id)))
    }
}
