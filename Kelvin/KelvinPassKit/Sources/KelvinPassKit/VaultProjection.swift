import Foundation

/// The host maps explicitly selected Vault records here; no provider credentials or file attachments.
public enum KelvinVaultProjection {
    public static let mimeType = "application/vnd.kelvin.pass"
    public static let fileExtension = "kelvinpass"
    // Legacy files must remain on the legacy recovery path, not the new renderer.
    public static func claims(_ bytes: Data) -> Bool {
        bytes.starts(with: KelvinPassHeader.magic) && !KelvinLegacyArchive.recognizes(bytes)
    }
    public static func claims(name: String, mediaType: String) -> Bool {
        (name as NSString).pathExtension.lowercased() == fileExtension || mediaType.lowercased() == mimeType
    }
    public static func filename(_ input: String) throws -> String {
        var base = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.lowercased().hasSuffix("." + fileExtension) { base.removeLast(fileExtension.count + 1) }
        guard !base.isEmpty, base != ".", base != "..", !base.hasPrefix("."),
              !base.contains("/"), !base.contains("\\"), !base.contains(":"),
              !base.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || [0x202A,0x202B,0x202C,0x202D,0x202E,0x2066,0x2067,0x2068,0x2069,0x200E,0x200F,0x061C].contains($0.value) }) else { throw KelvinPassError.invalidValue }
        let result = base + "." + fileExtension
        guard result.utf8.count <= 255 else { throw KelvinPassError.limitExceeded }
        return result
    }
    public static func milliseconds(_ date: Date) throws -> Int64 {
        let value = date.timeIntervalSince1970 * 1000
        guard value.isFinite, value >= 0, value <= 253_402_300_799_999 else { throw KelvinPassError.invalidValue }
        return Int64(value)
    }
    public enum SourceKind: Sendable { case password, secureNote, accessKey }
    public struct SourceField: Sendable {
        public let label: String
        public let value: String
        public init(label: String, value: String) { self.label = label; self.value = value }
    }
    /// Map the current native Vault card model. Custom field labels are preserved literally;
    /// their values are always secret regardless of the label chosen by the user.
    public static func record(id: UUID, kind: SourceKind, title: String, username: String,
                              secret: String, custom: [SourceField]?, service: String?, project: String?,
                              purpose: String?, createdAt: Date) throws -> KelvinRecord {
        let recordKind: KelvinRecordKind, baseField: KelvinFieldKind, label: String
        switch kind {
        case .password: recordKind = .account; baseField = .password; label = "Password"
        case .accessKey: recordKind = .digitalKey; baseField = .secretKey; label = "Access key"
        case .secureNote: recordKind = .note; baseField = .text; label = "Secure note"
        }
        guard !secret.isEmpty, custom == nil || (custom?.first?.value == secret && custom?.isEmpty == false) else { throw KelvinPassError.invalidValue }
        var fields: [KelvinField] = []
        if !username.isEmpty { fields.append(.init(kind: .username, label: "Username", value: username)) }
        if let service, !service.isEmpty { fields.append(.init(kind: .customText, label: "Service", value: service)) }
        if let project, !project.isEmpty { fields.append(.init(kind: .customText, label: "Project", value: project)) }
        if let purpose, !purpose.isEmpty { fields.append(.init(kind: .customText, label: "Purpose", value: purpose)) }
        if let custom { fields += custom.map { .init(kind: .customSecret, label: $0.label, value: $0.value) } }
        else { fields.append(.init(kind: baseField, label: label, value: secret)) }
        let stamp = try milliseconds(createdAt)
        return KelvinRecord(id: id, categoryID: nil, kind: recordKind, title: title, createdAtMilliseconds: stamp, updatedAtMilliseconds: stamp, fields: fields)
    }
    /// Current Vault only has three native card kinds. Other record kinds are not inferred from labels.
    public static func document(title: String, records: [KelvinRecord], createdAt: Date = Date()) throws -> KelvinDocument {
        guard !records.isEmpty else { throw KelvinPassError.invalidValue }
        let document = KelvinDocument(manifest: .init(title: title, createdAtMilliseconds: try milliseconds(createdAt)), categories: [], records: records, interfaceSchema: try KelvinInterfaceSchema.standard.encoded())
        try document.validate(); return document
    }
}
