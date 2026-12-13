import Foundation

public enum KelvinPassSecurityEngine {
    public static var supportsArgon2id: Bool { KelvinCrypto.argon2Available }
    /// Explicit interoperable profile; Argon2id is never silently downgraded.
    public static let portableKDF: KelvinPasswordKDF = .pbkdf2SHA256
    public static func generateRecoveryKey() throws -> String {
        var bytes = try KelvinCrypto.random(32); defer { bytes.kelvinErase() }
        return "KPR1-" + bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func decodeRecoveryKey(_ text: String) throws -> Data {
        guard text.hasPrefix("KPR1-"), text.utf8.count == 48 else { throw KelvinPassError.invalidRecoveryKey }
        let body = String(text.dropFirst(5))
        guard body.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              let bytes = Data(base64Encoded: body.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="), bytes.count == 32,
              bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") == body else { throw KelvinPassError.invalidRecoveryKey }
        return bytes
    }
    public static func seal(_ document: KelvinDocument, password: String, recoveryKey: String? = nil, kdf: KelvinPasswordKDF = portableKDF) throws -> Data {
        guard password.count >= 12, password.utf8.count <= 1024 else { throw KelvinPassError.invalidPassword }
        var clear = try KelvinPayloadCodec.encodeForEncryption(document); defer { clear.kelvinErase() }
        var secret = try recoveryKey.map(decodeRecoveryKey); defer { secret?.kelvinErase() }
        var passwordBytes = Data(password.utf8); defer { passwordBytes.kelvinErase() }
        var dek = try KelvinCrypto.random(32); defer { dek.kelvinErase() }
        let header = try KelvinPassHeader(memoryKiB: kdf == .argon2id ? 65_536 : 0, iterations: kdf == .argon2id ? 3 : 600_000, parallelism: 1, salt: KelvinCrypto.random(16), passwordNonce: KelvinCrypto.random(12), payloadNonce: KelvinCrypto.random(12), recoveryNonce: secret == nil ? nil : KelvinCrypto.random(12), ciphertextLength: clear.count, kdf: kdf)
        var kek = try passwordWrappingKey(passwordBytes, header); defer { kek.kelvinErase() }
        let (p, pt) = try KelvinCrypto.seal(dek, key: kek, nonce: header.passwordNonce, aad: KelvinPassEnvelope.wrappingAAD(header: header, slot: .password))
        let passwordSlot = p + pt
        var recoverySlot: Data?
        if let secret = secret, let nonce = header.recoveryNonce {
            var rk = try KelvinCrypto.recoveryWrappingKey(secret, salt: header.salt); defer { rk.kelvinErase() }
            let (r, rt) = try KelvinCrypto.seal(dek, key: rk, nonce: nonce, aad: KelvinPassEnvelope.wrappingAAD(header: header, slot: .recovery))
            recoverySlot = r + rt
        }
        let (cipher, tag) = try KelvinCrypto.seal(clear, key: dek, nonce: header.payloadNonce, aad: KelvinPassEnvelope.payloadAAD(header: header, passwordWrappedKey: passwordSlot, recoveryWrappedKey: recoverySlot))
        return try KelvinPassEnvelope(header: header, passwordWrappedKey: passwordSlot, recoveryWrappedKey: recoverySlot, ciphertext: cipher, authenticationTag: tag).encoded()
    }
    public static func open(_ bytes: Data, password: String) throws -> KelvinDocument {
        try open(try KelvinPassEnvelope.decode(bytes), password: password)
    }
    public static func open(_ envelope: KelvinPassEnvelope, password: String) throws -> KelvinDocument {
        var pw = Data(password.utf8); defer { pw.kelvinErase() }
        var kek = try passwordWrappingKey(pw, envelope.header); defer { kek.kelvinErase() }
        return try decrypt(envelope, key: kek, slot: .password)
    }
    public static func recover(_ bytes: Data, recoveryKey: String) throws -> KelvinDocument {
        let envelope = try KelvinPassEnvelope.decode(bytes)
        guard envelope.recoveryWrappedKey != nil else { throw KelvinPassError.recoveryUnavailable }
        var secret = try decodeRecoveryKey(recoveryKey); defer { secret.kelvinErase() }
        var key = try KelvinCrypto.recoveryWrappingKey(secret, salt: envelope.header.salt); defer { key.kelvinErase() }
        return try decrypt(envelope, key: key, slot: .recovery)
    }
    private static func passwordWrappingKey(_ pw: Data, _ h: KelvinPassHeader) throws -> Data {
        try h.validate(); return try KelvinCrypto.passwordKey(pw, salt: h.salt, kdf: h.kdf, iterations: h.iterations, memory: h.memoryKiB, lanes: h.parallelism)
    }
    private static func decrypt(_ e: KelvinPassEnvelope, key: Data, slot: KelvinPassEnvelope.Slot) throws -> KelvinDocument {
        let wrap: Data, nonce: Data
        switch slot {
        case .password: wrap = e.passwordWrappedKey; nonce = e.header.passwordNonce
        case .recovery: guard let w = e.recoveryWrappedKey, let n = e.header.recoveryNonce else { throw KelvinPassError.recoveryUnavailable }; wrap = w; nonce = n
        }
        var dek = try KelvinCrypto.open(Data(wrap.prefix(32)), tag: Data(wrap.suffix(16)), key: key, nonce: nonce, aad: KelvinPassEnvelope.wrappingAAD(header: e.header, slot: slot)); defer { dek.kelvinErase() }
        var clear = try KelvinCrypto.open(e.ciphertext, tag: e.authenticationTag, key: dek, nonce: e.header.payloadNonce, aad: e.payloadAAD()); defer { clear.kelvinErase() }
        return try KelvinPayloadCodec.decodeAuthenticatedPayload(clear)
    }
}

/// Exact legacy archive in repository 8c6c910: authenticated JSON, not current binary payload.
/// Caller must decode and validate against the application's real KelvinWalletPayload model.
public enum KelvinLegacyArchive {
    public static let magic = Data("KELVINPASS\u{0}1".utf8)
    public static let maximumBytes = 32 * 1024 * 1024
    public static func recognizes(_ bytes: Data) -> Bool { bytes.starts(with: magic) }
    public static func decode<T: Decodable>(_ type: T.Type, from bytes: Data, password: String) throws -> T {
        let hs = magic.count + 16
        guard recognizes(bytes), bytes.count > hs + 28, bytes.count <= maximumBytes else { throw KelvinPassError.invalidLength }
        let header = Data(bytes.prefix(hs)), nonce = Data(bytes.dropFirst(hs).prefix(12)), cipher = Data(bytes.dropFirst(hs+12).dropLast(16)), tag = Data(bytes.suffix(16))
        var pw = Data(password.utf8); defer { pw.kelvinErase() }
        var key = try KelvinCrypto.passwordKey(pw, salt: Data(header.suffix(16)), kdf: .pbkdf2SHA256, iterations: 600_000, memory: 0, lanes: 1); defer { key.kelvinErase() }
        var clear = try KelvinCrypto.open(cipher, tag: tag, key: key, nonce: nonce, aad: header); defer { clear.kelvinErase() }
        do { return try JSONDecoder().decode(type, from: clear) } catch { throw KelvinPassError.invalidValue }
    }
}
