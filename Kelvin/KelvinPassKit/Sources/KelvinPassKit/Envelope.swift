import Foundation

public enum KelvinPasswordKDF: UInt8, Sendable { case argon2id = 1, pbkdf2SHA256 = 2 }

public struct KelvinPassHeader: Equatable, Sendable {
    public static let magic = Data("KELVINPASS".utf8)
    public static let fixedLength = 76
    public static let majorVersion: UInt8 = 1
    public static let minorVersion: UInt8 = 0
    public let kdf: KelvinPasswordKDF
    public let memoryKiB: UInt32
    public let iterations: UInt32
    public let parallelism: UInt16
    public let salt: Data
    public let passwordNonce: Data
    public let payloadNonce: Data
    public let recoveryNonce: Data?
    public let ciphertextLength: Int
    public init(memoryKiB: UInt32, iterations: UInt32, parallelism: UInt16, salt: Data, passwordNonce: Data, payloadNonce: Data, recoveryNonce: Data? = nil, ciphertextLength: Int, kdf: KelvinPasswordKDF = .argon2id) throws {
        self.kdf = kdf
        self.memoryKiB = memoryKiB; self.iterations = iterations; self.parallelism = parallelism
        self.salt = salt; self.passwordNonce = passwordNonce; self.payloadNonce = payloadNonce
        self.recoveryNonce = recoveryNonce; self.ciphertextLength = ciphertextLength
        try validate()
    }
    /// Bounds are a parser/DoS policy, not final KDF tuning. Stage 02 must benchmark.
    public func validate() throws {
        switch kdf {
        case .argon2id:
            guard (1...4).contains(parallelism), (3...10).contains(iterations),
                  (65_536...262_144).contains(memoryKiB), memoryKiB % (4 * UInt32(parallelism)) == 0 else { throw KelvinPassError.invalidHeader }
        case .pbkdf2SHA256:
            guard memoryKiB == 0, parallelism == 1, (600_000...1_200_000).contains(iterations) else { throw KelvinPassError.invalidHeader }
        }
        guard salt.count == 16, passwordNonce.count == 12, payloadNonce.count == 12,
              recoveryNonce == nil || recoveryNonce?.count == 12 else { throw KelvinPassError.invalidHeader }
        guard (1...KelvinPassLimits.maxPayloadBytes).contains(ciphertextLength) else { throw KelvinPassError.invalidLength }
        guard passwordNonce != payloadNonce, recoveryNonce != passwordNonce, recoveryNonce != payloadNonce else { throw KelvinPassError.invalidHeader }
    }
    /// Exact AAD prefix used for key-wrap operations. No secret or user metadata here.
    public func encoded() throws -> Data {
        try validate()
        var w = BinaryWriter(limit: Self.fixedLength + 12)
        try w.append(Self.magic); try w.number(Self.majorVersion); try w.number(Self.minorVersion)
        try w.number(UInt8(1)); try w.number(kdf.rawValue)
        try w.number(UInt16(recoveryNonce == nil ? 0 : 1))
        try w.number(memoryKiB); try w.number(iterations); try w.number(parallelism); try w.number(UInt16(0))
        try w.append(salt); try w.append(passwordNonce); try w.append(payloadNonce)
        try w.number(UInt64(ciphertextLength))
        if let recoveryNonce { try w.append(recoveryNonce) }
        return w.data
    }
    static func read(_ r: inout BinaryReader) throws -> Self {
        guard try r.take(magic.count) == magic else { throw KelvinPassError.invalidMagic }
        let major = try r.number(UInt8.self), minor = try r.number(UInt8.self)
        guard major == majorVersion, minor == minorVersion else { throw KelvinPassError.unsupportedVersion }
        let cipher = try r.number(UInt8.self), kdfID = try r.number(UInt8.self)
        guard cipher == 1, let kdf = KelvinPasswordKDF(rawValue: kdfID) else { throw KelvinPassError.unsupportedAlgorithm }
        let flags = try r.number(UInt16.self)
        guard flags == 0 || flags == 1 else { throw KelvinPassError.invalidHeader }
        let memory = try r.number(UInt32.self), iterations = try r.number(UInt32.self), lanes = try r.number(UInt16.self)
        guard try r.number(UInt16.self) == 0 else { throw KelvinPassError.invalidHeader }
        let salt = try r.take(16), password = try r.take(12), payload = try r.take(12)
        let length = try r.number(UInt64.self)
        guard length <= UInt64(KelvinPassLimits.maxPayloadBytes), length > 0 else { throw KelvinPassError.invalidLength }
        let recovery = flags == 1 ? try r.take(12) : nil
        return try Self(memoryKiB: memory, iterations: iterations, parallelism: lanes, salt: salt, passwordNonce: password, payloadNonce: payload, recoveryNonce: recovery, ciphertextLength: Int(length), kdf: kdf)
    }
}

/// Structurally valid but NOT authenticated until KelvinPassSecurityEngine verifies the GCM tags.
/// This API never encrypts and must never receive plaintext in ciphertext parameters.
public struct KelvinPassEnvelope: Equatable, Sendable {
    public let header: KelvinPassHeader
    public let passwordWrappedKey: Data // 32-byte ciphertext + 16-byte tag
    public let recoveryWrappedKey: Data?
    public let ciphertext: Data
    public let authenticationTag: Data
    init(header: KelvinPassHeader, passwordWrappedKey: Data, recoveryWrappedKey: Data? = nil, ciphertext: Data, authenticationTag: Data) throws {
        guard passwordWrappedKey.count == 48, authenticationTag.count == 16,
              ciphertext.count == header.ciphertextLength,
              (header.recoveryNonce != nil) == (recoveryWrappedKey != nil),
              recoveryWrappedKey == nil || recoveryWrappedKey?.count == 48 else { throw KelvinPassError.invalidLength }
        self.header = header; self.passwordWrappedKey = passwordWrappedKey; self.recoveryWrappedKey = recoveryWrappedKey
        self.ciphertext = ciphertext; self.authenticationTag = authenticationTag
    }
    public enum Slot: UInt8, Sendable { case password = 1, recovery = 2 }
    public static func wrappingAAD(header: KelvinPassHeader, slot: Slot) throws -> Data {
        guard slot != .recovery || header.recoveryNonce != nil else { throw KelvinPassError.invalidHeader }
        var bytes = try header.encoded(); bytes.append(slot.rawValue); return bytes
    }
    public static func payloadAAD(header: KelvinPassHeader, passwordWrappedKey: Data, recoveryWrappedKey: Data?) throws -> Data {
        guard passwordWrappedKey.count == 48,
              (header.recoveryNonce != nil) == (recoveryWrappedKey != nil),
              recoveryWrappedKey == nil || recoveryWrappedKey?.count == 48 else { throw KelvinPassError.invalidLength }
        var bytes = try header.encoded(); bytes.append(passwordWrappedKey)
        if let recoveryWrappedKey { bytes.append(recoveryWrappedKey) }
        return bytes
    }
    public func payloadAAD() throws -> Data { try Self.payloadAAD(header: header, passwordWrappedKey: passwordWrappedKey, recoveryWrappedKey: recoveryWrappedKey) }
    func encoded() throws -> Data {
        var w = BinaryWriter(limit: KelvinPassLimits.maxEnvelopeBytes)
        try w.append(payloadAAD()); try w.append(ciphertext); try w.append(authenticationTag)
        return w.data
    }
    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= KelvinPassLimits.maxEnvelopeBytes else { throw KelvinPassError.limitExceeded }
        var r = BinaryReader(data)
        let header = try KelvinPassHeader.read(&r)
        let expected = 48 + (header.recoveryNonce == nil ? 0 : 48) + header.ciphertextLength + 16
        guard r.remaining >= expected else { throw KelvinPassError.truncated }
        guard r.remaining == expected else { throw KelvinPassError.trailingBytes }
        let password = try r.take(48)
        let recovery = header.recoveryNonce == nil ? nil : try r.take(48)
        let ciphertext = try r.take(header.ciphertextLength), tag = try r.take(16)
        try r.finish()
        return try Self(header: header, passwordWrappedKey: password, recoveryWrappedKey: recovery, ciphertext: ciphertext, authenticationTag: tag)
    }
}

public enum KelvinPassFormat {
    public static let fileExtension = "kelvinpass"
    /// Magic recognition only, not proof of valid structure or authenticity.
    public static func recognizes(_ bytes: Data) -> Bool { bytes.starts(with: KelvinPassHeader.magic) && !KelvinLegacyArchive.recognizes(bytes) }
}
