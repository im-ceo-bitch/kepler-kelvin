import Foundation

/// Integrate only the actual existing .pass decoder, after inspecting its source and crypto.
/// Implementations MUST authenticate legacy bytes before returning a plaintext document.
public protocol KelvinLegacyPassDecoder {
    func recognizes(_ bytes: Data) -> Bool
    func decodeAuthenticated(_ bytes: Data, password: String) throws -> KelvinDocument
}
public enum KelvinPassInput: Equatable, Sendable {
    case currentEnvelope(KelvinPassEnvelope)
    case legacyCandidate
}
public enum KelvinPassRouter {
    /// Never fall back to legacy on an invalid current envelope. No reliance on filename suffix.
    public static func classify(_ bytes: Data, legacy: KelvinLegacyPassDecoder? = nil) throws -> KelvinPassInput {
        guard bytes.count <= KelvinPassLimits.maxEnvelopeBytes else { throw KelvinPassError.limitExceeded }
        if KelvinLegacyArchive.recognizes(bytes) {
            guard legacy?.recognizes(bytes) == true else { throw KelvinPassError.unsupportedLegacyFormat }; return .legacyCandidate
        }
        if KelvinPassFormat.recognizes(bytes) { return .currentEnvelope(try KelvinPassEnvelope.decode(bytes)) }
        if legacy?.recognizes(bytes) == true { return .legacyCandidate }
        throw KelvinPassError.unsupportedLegacyFormat
    }
    public static func migrateLegacy(_ bytes: Data, password: String, using decoder: KelvinLegacyPassDecoder) throws -> KelvinDocument {
        guard case .legacyCandidate = try classify(bytes, legacy: decoder) else { throw KelvinPassError.unsupportedLegacyFormat }
        let document = try decoder.decodeAuthenticated(bytes, password: password)
        try document.validate()
        return document // must be encrypted by Stage 02 before persistence
    }
}
