import Foundation

/// Versioned, data-only UI language. No URLs, scripts, arbitrary actions or external resources.
public enum KelvinSectionSource: Equatable, Hashable, Sendable {
    case remaining, kind(KelvinRecordKind), category(UUID, includeDescendants: Bool), favorites, record(UUID)
}
public enum KelvinSectionLayout: UInt8, CaseIterable, Sendable { case list = 0, grid = 1 }
public enum KelvinSectionSort: UInt8, CaseIterable, Sendable { case documentOrder = 0, title = 1, newest = 2 }
public enum KelvinDocumentHeaderStyle: UInt8, CaseIterable, Sendable { case summary = 0, compact = 1 }
public struct KelvinInterfaceSection: Equatable, Sendable {
    public let source: KelvinSectionSource
    /// Nil uses a renderer-owned, localized label. Custom labels are literal private text.
    public let title: String?
    public let layout: KelvinSectionLayout
    public let sort: KelvinSectionSort
    public init(source: KelvinSectionSource, title: String? = nil, layout: KelvinSectionLayout = .list, sort: KelvinSectionSort = .documentOrder) {
        self.source = source; self.title = title; self.layout = layout; self.sort = sort
    }
}
public struct KelvinInterfaceSchema: Equatable, Sendable {
    public static let version: UInt16 = 1
    public static let maxSections = 128
    public static let maxLabelBytes = 256
    private static let magic = Data([0x4b, 0x55, 0x49, 0x00]) // KUI NUL
    public let header: KelvinDocumentHeaderStyle
    public let showCounts: Bool
    public let sections: [KelvinInterfaceSection]
    public init(header: KelvinDocumentHeaderStyle = .summary, showCounts: Bool = true, sections: [KelvinInterfaceSection]) {
        self.header = header; self.showCounts = showCounts; self.sections = sections
    }
    /// Empty schema in a Block 01/02 payload resolves to this presentation without modifying the file.
    public static var standard: Self {
        Self(sections: KelvinRecordKind.allCases.map { KelvinInterfaceSection(source: .kind($0)) } + [KelvinInterfaceSection(source: .remaining)])
    }
    private func validateStructure() throws {
        guard !sections.isEmpty, sections.count <= Self.maxSections else { throw KelvinPassError.limitExceeded }
        guard sections.last?.source == .remaining else { throw KelvinPassError.unsupportedInterfaceSchema }
        var seen = Set<KelvinSectionSource>()
        for section in sections {
            guard seen.insert(section.source).inserted else { throw KelvinPassError.unsupportedInterfaceSchema }
            if let title = section.title {
                guard title.utf8.count <= Self.maxLabelBytes else { throw KelvinPassError.limitExceeded }
                guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || [0x202A,0x202B,0x202C,0x202D,0x202E,0x2066,0x2067,0x2068,0x2069,0x200E,0x200F,0x061C].contains($0.value) }) else { throw KelvinPassError.invalidValue }
            }
        }
    }
    func validateReferences(categories: Set<UUID>, records: Set<UUID>) throws {
        try validateStructure()
        for section in sections {
            switch section.source {
            case let .category(id, _): guard categories.contains(id) else { throw KelvinPassError.missingReference }
            case let .record(id): guard records.contains(id) else { throw KelvinPassError.missingReference }
            default: break
            }
        }
    }
    public func encoded() throws -> Data {
        try validateStructure()
        var w = BinaryWriter(limit: KelvinPassLimits.maxSchemaBytes)
        try w.append(Self.magic); try w.number(Self.version); try w.number(header.rawValue); try w.bool(showCounts)
        try w.count(sections.count, max: Self.maxSections)
        for section in sections {
            switch section.source {
            case .remaining: try w.number(UInt8(0))
            case let .kind(kind): try w.number(UInt8(1)); try w.number(kind.rawValue)
            case let .category(id, descendants): try w.number(UInt8(2)); try w.uuid(id); try w.bool(descendants)
            case .favorites: try w.number(UInt8(3))
            case let .record(id): try w.number(UInt8(4)); try w.uuid(id)
            }
            try w.number(section.layout.rawValue); try w.number(section.sort.rawValue)
            try w.bool(section.title != nil)
            if let title = section.title { try w.string(title, max: Self.maxLabelBytes) }
        }
        return w.data
    }
    /// Empty data is the legacy implicit default; nonempty data is strictly versioned.
    public static func decode(_ data: Data) throws -> Self {
        if data.isEmpty { return .standard }
        guard data.count <= KelvinPassLimits.maxSchemaBytes else { throw KelvinPassError.limitExceeded }
        guard data.count >= 6, data.prefix(4) == magic else { throw KelvinPassError.unsupportedInterfaceSchema }
        var r = BinaryReader(data)
        _ = try r.take(4)
        guard try r.number(UInt16.self) == version,
              let header = KelvinDocumentHeaderStyle(rawValue: try r.number(UInt8.self)) else { throw KelvinPassError.unsupportedInterfaceSchema }
        let showCounts = try r.bool()
        let count = try r.count(max: maxSections)
        guard count <= r.remaining / 4 else { throw KelvinPassError.truncated }
        var sections: [KelvinInterfaceSection] = []; sections.reserveCapacity(count)
        for _ in 0..<count {
            let source: KelvinSectionSource
            switch try r.number(UInt8.self) {
            case 0: source = .remaining
            case 1:
                guard let kind = KelvinRecordKind(rawValue: try r.number(UInt8.self)) else { throw KelvinPassError.unsupportedInterfaceSchema }
                source = .kind(kind)
            case 2: source = try .category(r.uuid(), includeDescendants: r.bool())
            case 3: source = .favorites
            case 4: source = try .record(r.uuid())
            default: throw KelvinPassError.unsupportedInterfaceSchema
            }
            guard let layout = KelvinSectionLayout(rawValue: try r.number(UInt8.self)),
                  let sort = KelvinSectionSort(rawValue: try r.number(UInt8.self)) else { throw KelvinPassError.unsupportedInterfaceSchema }
            let title = try r.bool() ? r.string(max: maxLabelBytes) : nil
            sections.append(KelvinInterfaceSection(source: source, title: title, layout: layout, sort: sort))
        }
        try r.finish()
        let schema = Self(header: header, showCounts: showCounts, sections: sections)
        try schema.validateStructure(); return schema
    }
}

public extension KelvinDocument {
    /// Authoring API. Validates both the document and the schema before sealing.
    func withInterface(_ schema: KelvinInterfaceSchema) throws -> KelvinDocument {
        let result = KelvinDocument(manifest: manifest, categories: categories, records: records, interfaceSchema: try schema.encoded())
        try result.validate(); return result
    }
    func resolvedInterface() throws -> KelvinInterfaceSchema {
        try validate(); return try KelvinInterfaceSchema.decode(interfaceSchema)
    }
}
