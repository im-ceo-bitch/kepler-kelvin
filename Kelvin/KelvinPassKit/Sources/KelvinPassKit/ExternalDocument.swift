import Foundation

/// A bounded, structurally validated but NOT authenticated external document.
/// This object retains ciphertext only. Opening never imports or decrypts it.
public struct KelvinExternalPass: Sendable, Identifiable {
    public let id = UUID()
    public let filename: String
    public let bytes: Data
    public static let maximumBytes = 50 * 1024 * 1024

    public init(filename: String, bytes: Data) throws {
        guard !bytes.isEmpty, bytes.count <= Self.maximumBytes else { throw KelvinPassError.limitExceeded }
        guard KelvinVaultProjection.claims(bytes) else { throw KelvinPassError.invalidMagic }
        _ = try KelvinPassEnvelope.decode(bytes)
        let base = (filename as NSString).deletingPathExtension
        self.filename = try KelvinVaultProjection.filename(base)
        self.bytes = bytes
    }
}
