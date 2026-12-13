import Foundation

/// Errors intentionally exclude input values, filenames and secret fields.
public enum KelvinPassError: Error, Equatable, Sendable {
    case invalidMagic, unsupportedVersion, unsupportedAlgorithm, invalidHeader
    case invalidLength, limitExceeded, truncated, trailingBytes, invalidUTF8
    case invalidValue, duplicateIdentifier, missingReference, cyclicCategory
    case authenticationFailed, cryptoUnavailable, invalidPassword, invalidRecoveryKey, recoveryUnavailable, randomFailure, keychainFailure
    case unsupportedPayloadVersion, unsupportedLegacyFormat, unsupportedInterfaceSchema
}

public enum KelvinPassLimits {
    public static let maxPayloadBytes = 64 * 1024 * 1024
    public static let maxStringBytes = 1024 * 1024
    public static let maxTitleBytes = 4096
    public static let maxRecords = 50_000
    public static let maxCategories = 10_000
    public static let maxFieldsPerRecord = 128
    public static let maxSchemaBytes = 1024 * 1024
    public static let maxCategoryDepth = 64
    public static let maxEnvelopeBytes = maxPayloadBytes + 200
}

struct BinaryReader {
    private let data: Data
    private(set) var offset = 0
    init(_ data: Data) { self.data = data }
    var remaining: Int { data.count - offset }
    mutating func take(_ count: Int) throws -> Data {
        guard count >= 0 else { throw KelvinPassError.invalidLength }
        guard count <= remaining else { throw KelvinPassError.truncated }
        let start = data.index(data.startIndex, offsetBy: offset)
        let end = data.index(start, offsetBy: count)
        offset += count
        return Data(data[start..<end])
    }
    mutating func number<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let bytes = try take(MemoryLayout<T>.size)
        return bytes.reduce(T.zero) { ($0 << 8) | T(truncatingIfNeeded: $1) }
    }
    mutating func count(max: Int) throws -> Int {
        let n = try number(UInt32.self)
        guard UInt64(n) <= UInt64(max) else { throw KelvinPassError.limitExceeded }
        return Int(n)
    }
    mutating func string(max: Int = KelvinPassLimits.maxStringBytes) throws -> String {
        let bytes = try take(count(max: max))
        guard let s = String(data: bytes, encoding: .utf8) else { throw KelvinPassError.invalidUTF8 }
        return s
    }
    mutating func uuid() throws -> UUID {
        let b = Array(try take(16))
        return UUID(uuid: (b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]))
    }
    mutating func bool() throws -> Bool {
        switch try number(UInt8.self) { case 0: return false; case 1: return true; default: throw KelvinPassError.invalidValue }
    }
    mutating func optionalUUID() throws -> UUID? { try bool() ? uuid() : nil }
    func finish() throws { guard remaining == 0 else { throw KelvinPassError.trailingBytes } }
}

struct BinaryWriter {
    private(set) var data = Data()
    let limit: Int
    init(limit: Int = KelvinPassLimits.maxPayloadBytes) { self.limit = limit }
    mutating func append(_ bytes: Data) throws {
        guard bytes.count <= limit - data.count else { throw KelvinPassError.limitExceeded }
        data.append(bytes)
    }
    mutating func number<T: FixedWidthInteger>(_ value: T) throws {
        var be = value.bigEndian
        try append(withUnsafeBytes(of: &be) { Data($0) })
    }
    mutating func count(_ value: Int, max: Int) throws {
        guard value >= 0, value <= max, let n = UInt32(exactly: value) else { throw KelvinPassError.limitExceeded }
        try number(n)
    }
    mutating func string(_ value: String, max: Int = KelvinPassLimits.maxStringBytes) throws {
        try count(value.utf8.count, max: max); try append(Data(value.utf8))
    }
    mutating func uuid(_ value: UUID) throws {
        var u = value.uuid
        try append(withUnsafeBytes(of: &u) { Data($0) })
    }
    mutating func bool(_ value: Bool) throws { try number(UInt8(value ? 1 : 0)) }
    mutating func optionalUUID(_ value: UUID?) throws {
        try bool(value != nil); if let value { try uuid(value) }
    }
}
