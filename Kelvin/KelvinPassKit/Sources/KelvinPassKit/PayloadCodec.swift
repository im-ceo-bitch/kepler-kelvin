import Foundation

/// Deterministic binary payload, for use ONLY within the crypto boundary (Stage 02).
/// Do not write the returned plaintext bytes to disk, export them or attach them to AI prompts.
enum KelvinPayloadCodec {
    private static let version: UInt16 = 1
    static func encodeForEncryption(_ document: KelvinDocument) throws -> Data {
        try document.validate()
        var w = BinaryWriter()
        try w.number(version); try w.uuid(document.manifest.id)
        try w.string(document.manifest.title, max: KelvinPassLimits.maxTitleBytes)
        try w.number(document.manifest.createdAtMilliseconds)
        try w.count(document.categories.count, max: KelvinPassLimits.maxCategories)
        for c in document.categories {
            try w.uuid(c.id); try w.optionalUUID(c.parentID); try w.string(c.title, max: KelvinPassLimits.maxTitleBytes)
        }
        try w.count(document.records.count, max: KelvinPassLimits.maxRecords)
        for r in document.records {
            try w.uuid(r.id); try w.optionalUUID(r.categoryID); try w.number(r.kind.rawValue)
            try w.string(r.title, max: KelvinPassLimits.maxTitleBytes); try w.bool(r.favorite)
            try w.number(r.createdAtMilliseconds); try w.number(r.updatedAtMilliseconds)
            try w.count(r.fields.count, max: KelvinPassLimits.maxFieldsPerRecord)
            for f in r.fields {
                try w.number(f.kind.rawValue); try w.string(f.label, max: KelvinPassLimits.maxTitleBytes); try w.string(f.value)
            }
        }
        try w.count(document.interfaceSchema.count, max: KelvinPassLimits.maxSchemaBytes); try w.append(document.interfaceSchema)
        return w.data
    }
    /// Caller must authenticate ciphertext before invoking this function. No authentication is performed here.
    static func decodeAuthenticatedPayload(_ bytes: Data) throws -> KelvinDocument {
        guard bytes.count <= KelvinPassLimits.maxPayloadBytes else { throw KelvinPassError.limitExceeded }
        var r = BinaryReader(bytes)
        guard try r.number(UInt16.self) == version else { throw KelvinPassError.unsupportedPayloadVersion }
        let manifest = try KelvinDocumentManifest(id: r.uuid(), title: r.string(max: KelvinPassLimits.maxTitleBytes), createdAtMilliseconds: r.number(Int64.self))
        let categoryCount = try r.count(max: KelvinPassLimits.maxCategories)
        // Minimum encoded category 21 bytes; avoid preallocating from impossible counts.
        guard categoryCount <= r.remaining / 21 else { throw KelvinPassError.truncated }
        var categories: [KelvinCategory] = []; categories.reserveCapacity(categoryCount)
        for _ in 0..<categoryCount {
            categories.append(try KelvinCategory(id: r.uuid(), parentID: r.optionalUUID(), title: r.string(max: KelvinPassLimits.maxTitleBytes)))
        }
        let recordCount = try r.count(max: KelvinPassLimits.maxRecords)
        guard recordCount <= r.remaining / 43 else { throw KelvinPassError.truncated }
        var records: [KelvinRecord] = []; records.reserveCapacity(recordCount)
        for _ in 0..<recordCount {
            let id = try r.uuid(), category = try r.optionalUUID()
            guard let kind = KelvinRecordKind(rawValue: try r.number(UInt8.self)) else { throw KelvinPassError.invalidValue }
            let title = try r.string(max: KelvinPassLimits.maxTitleBytes), favorite = try r.bool()
            let created = try r.number(Int64.self), updated = try r.number(Int64.self)
            let fieldCount = try r.count(max: KelvinPassLimits.maxFieldsPerRecord)
            guard fieldCount <= r.remaining / 9 else { throw KelvinPassError.truncated }
            var fields: [KelvinField] = []; fields.reserveCapacity(fieldCount)
            for _ in 0..<fieldCount {
                guard let fk = KelvinFieldKind(rawValue: try r.number(UInt8.self)) else { throw KelvinPassError.invalidValue }
                fields.append(try KelvinField(kind: fk, label: r.string(max: KelvinPassLimits.maxTitleBytes), value: r.string()))
            }
            records.append(KelvinRecord(id: id, categoryID: category, kind: kind, title: title, favorite: favorite, createdAtMilliseconds: created, updatedAtMilliseconds: updated, fields: fields))
        }
        let schema = try r.take(r.count(max: KelvinPassLimits.maxSchemaBytes)); try r.finish()
        let document = KelvinDocument(manifest: manifest, categories: categories, records: records, interfaceSchema: schema)
        try document.validate(); return document
    }
}
