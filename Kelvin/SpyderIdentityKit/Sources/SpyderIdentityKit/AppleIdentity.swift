#if canImport(CryptoKit) && canImport(Security) && canImport(LocalAuthentication) && canImport(BIP39MnemonicKit)
import Foundation
import CryptoKit
import Security
import LocalAuthentication
import BIP39MnemonicKit

public enum SpyderIdentity {
    public static func canonicalPhrase(_ phrase: String) throws -> String {
        let words = phrase.lowercased().split(whereSeparator: \.isWhitespace)
        guard words.count == 24 else { throw IdentityError.invalid }
        let canonical = words.joined(separator: " ")
        guard BIP39.validate(canonical) else { throw IdentityError.invalid }
        return canonical
    }
    public static func generatePhrase() throws -> String { try canonicalPhrase(BIP39.generate(strength: .bits256).phrase) }
    // Preserve Wallet v1 compatibility. Never derive financial keys.
    static func derive(_ canonical: String, purpose: String) throws -> Curve25519.Signing.PrivateKey {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(canonical.utf8)), salt: Data("com.spyder.wallet.root.v1".utf8), info: Data(purpose.utf8), outputByteCount: 32)
        return try Curve25519.Signing.PrivateKey(rawRepresentation: key.withUnsafeBytes { Data($0) })
    }
    static func root(_ phrase: String) throws -> Curve25519.Signing.PrivateKey { try derive(canonicalPhrase(phrase), purpose: "identity-signing.v1") }
    public static func identityID(_ phrase: String) throws -> String { IdentityWire.hex(try root(phrase).publicKey.rawRepresentation) }
    static func controller(_ phrase: String) throws -> Curve25519.Signing.PrivateKey { try derive(canonicalPhrase(phrase), purpose: "network-controller.names.v1") }
    public static func controllerID(_ phrase: String) throws -> String { IdentityWire.hex(try controller(phrase).publicKey.rawRepresentation) }
}
public struct SpyderDeviceCertificate: Codable, Equatable, Sendable {
    public let version: Int, identityPublicKey: Data, devicePublicKey: Data, role: IdentityRole, signature: Data
    public var identityID: String { IdentityWire.hex(identityPublicKey) }
    public var deviceID: String { IdentityWire.hex(devicePublicKey) }
    var message: Data { Data("spyder.personal.device.v1\0".utf8) + identityPublicKey + devicePublicKey + Data([role.code]) }
    public func verify() -> Bool {
        guard version == 1, identityPublicKey.count == 32, devicePublicKey.count == 32, signature.count == 64, identityPublicKey != devicePublicKey,
              let root = try? Curve25519.Signing.PublicKey(rawRepresentation: identityPublicKey), (try? Curve25519.Signing.PublicKey(rawRepresentation: devicePublicKey)) != nil else { return false }
        return root.isValidSignature(signature, for: message)
    }
}
private struct LocalCredential: Codable {
    let certificate: SpyderDeviceCertificate, devicePrivateKey: Data
    func key(role: IdentityRole) throws -> Curve25519.Signing.PrivateKey {
        guard certificate.verify(), certificate.role == role else { throw IdentityError.invalid }
        let k = try Curve25519.Signing.PrivateKey(rawRepresentation: devicePrivateKey)
        guard k.publicKey.rawRepresentation == certificate.devicePublicKey else { throw IdentityError.invalid }; return k
    }
}
public final class SpyderDeviceStore {
    public let role: IdentityRole
    private let service: String
    public init(role: IdentityRole = .kelvin, namespace: String) throws {
        guard !namespace.isEmpty, namespace.utf8.count <= 128, namespace.utf8.allSatisfy({ (33...126).contains($0) }) else { throw IdentityError.invalid }
        self.role = role; service = "com.spyder.identitykit.v1.\(namespace).\(role.rawValue)"
    }
    private func query() -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "device", kSecAttrSynchronizable as String: false]
        #if os(macOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }
    private func read(_ context: LAContext) throws -> LocalCredential? {
        var q = query(); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne; q[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }; guard status == errSecSuccess, let data = result as? Data else { throw IdentityError.keychain(status) }
        let c = try JSONDecoder().decode(LocalCredential.self, from: data); _ = try c.key(role: role); return c
    }
    private func authorize(_ context: LAContext, reason: String) async throws {
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { throw IdentityError.unavailable }; try Task.checkCancellation()
    }
    public func unlock() async throws -> SpyderDeviceCertificate? {
        let ctx = LAContext(); defer { ctx.invalidate() }; try await authorize(ctx, reason: "Unlock Spyder ID"); return try read(ctx)?.certificate
    }
    // Use for both create and restore. A fresh device key is always generated; never replace an existing identity.
    public func enroll(phrase: String) async throws -> SpyderDeviceCertificate {
        let ctx = LAContext(); defer { ctx.invalidate() }; try await authorize(ctx, reason: "Connect Spyder ID")
        let root = try SpyderIdentity.root(phrase), device = Curve25519.Signing.PrivateKey()
        let unsigned = SpyderDeviceCertificate(version: 1, identityPublicKey: root.publicKey.rawRepresentation, devicePublicKey: device.publicKey.rawRepresentation, role: role, signature: Data())
        let certificate = SpyderDeviceCertificate(version: 1, identityPublicKey: unsigned.identityPublicKey, devicePublicKey: unsigned.devicePublicKey, role: role, signature: try root.signature(for: unsigned.message))
        let credential = LocalCredential(certificate: certificate, devicePrivateKey: device.rawRepresentation)
        #if os(macOS)
        let protection = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #else
        let protection = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        #endif
        guard let access = SecAccessControlCreateWithFlags(nil, protection, .userPresence, nil) else { throw IdentityError.unavailable }
        var q = query(); q[kSecAttrAccessControl as String] = access; q[kSecValueData as String] = try JSONEncoder().encode(credential)
        let status = SecItemAdd(q as CFDictionary, nil); if status == errSecDuplicateItem { throw IdentityError.alreadyEnrolled }; guard status == errSecSuccess else { throw IdentityError.keychain(status) }; return certificate
    }
    // Host must supply proof height from locally verified Light Node state, not a remote JSON assertion.
    public func signSession(_ challenge: IdentityChallenge, network: IdentityNetwork, audience: String, expectedIdentity: String, verifiedDevice: VerifiedDeviceState) async throws -> IdentitySessionProof {
        let ctx = LAContext(); defer { ctx.invalidate() }; try await authorize(ctx, reason: "Sign in with Spyder ID")
        guard let c = try read(ctx), c.certificate.identityID == expectedIdentity, verifiedDevice.identity_id == expectedIdentity, verifiedDevice.device_key == c.certificate.deviceID, verifiedDevice.role == role else { throw IdentityError.wrongAccount }
        try verifiedDevice.validate(network: network, now: Date())
        let now = UInt64(Date().timeIntervalSince1970)
        let bytes = try challenge.signingBytes(network: network, identity: expectedIdentity, device: c.certificate.deviceID, role: role, audience: audience, now: now, verifiedHeight: verifiedDevice.height)
        return IdentitySessionProof(challenge: challenge, signature: IdentityWire.hex(try c.key(role: role).signature(for: bytes)))
    }
    // Root signing requires locally verified setup, explicit phrase and local owner authorization.
    public func signSetup(_ plan: VerifiedSetupState, phrase: String, network: IdentityNetwork, requestedName: String? = nil) async throws -> SignedIdentityOperation {
        let ctx = LAContext(); defer { ctx.invalidate() }; try await authorize(ctx, reason: "Approve Spyder identity operation")
        try plan.validate(network: network, now: Date()); guard let p = plan.payload, let c = try read(ctx), plan.identity_id == c.certificate.identityID, plan.device_key == c.certificate.deviceID, plan.role == role else { throw IdentityError.invalid }
        let root = try SpyderIdentity.root(phrase), controller = try SpyderIdentity.controller(phrase), device = try c.key(role: role)
        guard IdentityWire.hex(root.publicKey.rawRepresentation) == c.certificate.identityID else { throw IdentityError.wrongAccount }
        let expectedStages = ["identity_register": "unregistered", "device_enroll": "device_missing", "name_claim": "device_active"]
        guard expectedStages[p.operation.kind] == plan.stage else { throw IdentityError.unverified }
        let name = try requestedName.map(IdentityWire.label)
        let bytes = try p.setupBytes(network: network, identity: c.certificate.identityID, device: c.certificate.deviceID, controller: IdentityWire.hex(controller.publicKey.rawRepresentation), role: role, requestedName: name, height: plan.height)
        let proof: String?
        switch p.operation.kind {
        case "identity_register": proof = IdentityWire.hex(try controller.signature(for: IdentityOperation.proofBytes(bytes)))
        case "device_enroll": proof = IdentityWire.hex(try device.signature(for: IdentityOperation.proofBytes(bytes)))
        case "name_claim": proof = nil
        default: throw IdentityError.invalid
        }
        return SignedIdentityOperation(payload: p, signature: IdentityWire.hex(try root.signature(for: bytes)), key_proof: proof)
    }
}
// Kelvin host adapter: enroll using a device key generated locally, not the master seed.
public extension SpyderDeviceStore {
    private func pendingQuery() -> [String: Any] {
        var q = query(); q[kSecAttrAccount as String] = "pending-device"; return q
    }
    private func pendingKey(_ context: LAContext) throws -> Curve25519.Signing.PrivateKey? {
        var q = pendingQuery(); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne; q[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw IdentityError.keychain(status) }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: data)
    }
    func prepareTrustedDevice() async throws -> String {
        let ctx = LAContext(); defer { ctx.invalidate() }; try await authorize(ctx, reason: "Connect trusted Spyder device")
        guard try read(ctx) == nil else { throw IdentityError.alreadyEnrolled }
        if let pending = try pendingKey(ctx) { return IdentityWire.hex(pending.publicKey.rawRepresentation) }
        let key = Curve25519.Signing.PrivateKey()
        #if os(macOS)
        let protection = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #else
        let protection = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        #endif
        guard let access = SecAccessControlCreateWithFlags(nil, protection, .userPresence, nil) else { throw IdentityError.unavailable }
        var q = pendingQuery(); q[kSecAttrAccessControl as String] = access; q[kSecValueData as String] = key.rawRepresentation
        let status = SecItemAdd(q as CFDictionary, nil); guard status == errSecSuccess else { throw IdentityError.keychain(status) }
        return IdentityWire.hex(key.publicKey.rawRepresentation)
    }
    func acceptTrustedDevice(_ certificate: SpyderDeviceCertificate, verifiedDevice: VerifiedDeviceState, network: IdentityNetwork) async throws {
        let ctx = LAContext(); defer { ctx.invalidate() }; try await authorize(ctx, reason: "Accept trusted Spyder device")
        guard try read(ctx) == nil, let key = try pendingKey(ctx), certificate.verify(), certificate.role == role,
              key.publicKey.rawRepresentation == certificate.devicePublicKey,
              verifiedDevice.identity_id == certificate.identityID, verifiedDevice.device_key == certificate.deviceID, verifiedDevice.role == role else { throw IdentityError.unverified }
        try verifiedDevice.validate(network: network, now: Date())
        let credential = LocalCredential(certificate: certificate, devicePrivateKey: key.rawRepresentation)
        #if os(macOS)
        let protection = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #else
        let protection = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        #endif
        guard let access = SecAccessControlCreateWithFlags(nil, protection, .userPresence, nil) else { throw IdentityError.unavailable }
        var q = query(); q[kSecAttrAccessControl as String] = access; q[kSecValueData as String] = try JSONEncoder().encode(credential)
        let status = SecItemAdd(q as CFDictionary, nil); guard status == errSecSuccess else { throw IdentityError.keychain(status) }
        // The active credential has been committed. A residual pending item cannot authorize a second account.
        _ = SecItemDelete(pendingQuery() as CFDictionary)
    }
}
#endif
