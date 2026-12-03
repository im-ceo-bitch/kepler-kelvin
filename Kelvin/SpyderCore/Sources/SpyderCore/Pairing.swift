import Foundation
import CryptoKit

public enum PersonalPairingError: LocalizedError {
    case invalidCode, expired, mismatch, authentication
    public var errorDescription: String? {
        switch self {
        case .invalidCode: return "Invalid Spyder pairing code."
        case .expired: return "Pairing expired. Start again on the receiving device."
        case .mismatch: return "Spyder identity or device does not match."
        case .authentication: return "Pairing authentication failed. No identity was installed."
        }
    }
}

// v1 is Wallet -> Kelvin only. The root authority remains with the seed holder.
// All wire fields are bounded before cryptographic operations; no mnemonic or financial key is transported.
private enum PairingWire {
    static let lifetime: UInt64 = 300
    static func now() -> UInt64 { UInt64(max(0, Date().timeIntervalSince1970)) }
    static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    static func number(_ value: UInt64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    static func code(_ data: Data) -> String { hash(data).prefix(8).map { String(format: "%02X", $0) }.joined() }
    static func encode<T: Encodable>(_ value: T, prefix: String) throws -> String {
        prefix + (try JSONEncoder().encode(value)).base64EncodedString()
    }
    static func decode<T: Decodable>(_ type: T.Type, _ text: String, prefix: String) throws -> T {
        guard text.utf8.count <= 8192 else { throw PersonalPairingError.invalidCode }
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.hasPrefix(prefix), let bytes = Data(base64Encoded: String(normalized.dropFirst(prefix.count))), bytes.count <= 6144,
              let value = try? JSONDecoder().decode(type, from: bytes) else { throw PersonalPairingError.invalidCode }
        return value
    }
    static func checkTime(_ issued: UInt64, _ expires: UInt64, now: UInt64) throws {
        guard expires > issued, expires - issued == lifetime, issued <= now + 30, now < expires else { throw PersonalPairingError.expired }
    }
    static func key(_ secret: SharedSecret, requestHash: Data, sender: Data) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: requestHash,
            sharedInfo: Data("spyder.personal.pairing.aead.v1\0".utf8) + sender, outputByteCount: 32)
    }
}

struct PairingRequest: Codable {
    let version: Int
    let nonce: Data
    let issued: UInt64
    let expires: UInt64
    let signingKey: Data
    let agreementKey: Data
    let proof: Data
    var message: Data {
        var result = Data("spyder.personal.pairing.request.v1\0".utf8)
        result.append(nonce)
        result.append(PairingWire.number(issued))
        result.append(PairingWire.number(expires))
        result.append(signingKey)
        result.append(agreementKey)
        result.append(PersonalRole.kelvin.code)
        return result
    }
    var digest: Data { PairingWire.hash(message + proof) }
    func validate(now: UInt64) throws {
        guard version == 1, nonce.count == 32, signingKey.count == 32, agreementKey.count == 32, proof.count == 64,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: signingKey), key.isValidSignature(proof, for: message),
              (try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: agreementKey)) != nil else { throw PersonalPairingError.invalidCode }
        try PairingWire.checkTime(issued, expires, now: now)
    }
}

private struct PairingPayload: Codable {
    let certificate: PersonalDeviceCertificate
    let vaultRecoveryKey: Data
    let memoryRecoveryKey: Data
}

private struct PairingResponse: Codable {
    let version: Int
    let requestHash: Data
    let identityKey: Data
    let senderKey: Data
    let sealed: Data
    let signature: Data
    var header: Data { Data("spyder.personal.pairing.response.v1\0".utf8) + requestHash + identityKey + senderKey }
    var message: Data { header + PairingWire.hash(sealed) }
    var confirmationCode: String { PairingWire.code(message + signature) }
}

public struct PersonalPairingOffer {
    public let code: String
    public let confirmationCode: String
}

// Retain only for the current foreground pairing attempt. The receiver's private keys never leave it.
public final class PersonalPairingSession {
    private let signing: Curve25519.Signing.PrivateKey
    private let agreement: Curve25519.KeyAgreement.PrivateKey
    private let request: PairingRequest
    public let requestCode: String
    public let verificationCode: String
    public var isExpired: Bool { PairingWire.now() >= request.expires }
    public convenience init() throws {
        try self.init(signing: .init(), agreement: .init(), nonce: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }, issued: PairingWire.now())
    }
    // Internal deterministic test seam; production always generates independent random keys and nonce.
    init(signing: Curve25519.Signing.PrivateKey, agreement: Curve25519.KeyAgreement.PrivateKey, nonce: Data, issued: UInt64) throws {
        self.signing = signing
        self.agreement = agreement
        guard nonce.count == 32, issued <= UInt64.max - PairingWire.lifetime else { throw PersonalPairingError.invalidCode }
        let unsigned = PairingRequest(version: 1, nonce: nonce, issued: issued, expires: issued + PairingWire.lifetime,
            signingKey: signing.publicKey.rawRepresentation, agreementKey: agreement.publicKey.rawRepresentation, proof: Data())
        let signed = PairingRequest(version: 1, nonce: nonce, issued: issued, expires: unsigned.expires,
            signingKey: unsigned.signingKey, agreementKey: unsigned.agreementKey, proof: try signing.signature(for: unsigned.message))
        request = signed
        requestCode = try PairingWire.encode(signed, prefix: "SPP1-REQ:")
        verificationCode = PairingWire.code(signed.digest)
    }
    public func inspect(responseCode: String) throws -> PersonalPairingApproval {
        try inspect(responseCode: responseCode, now: PairingWire.now())
    }
    func inspect(responseCode: String, now: UInt64) throws -> PersonalPairingApproval {
        try request.validate(now: now)
        let response = try PairingWire.decode(PairingResponse.self, responseCode, prefix: "SPP1-RES:")
        guard response.version == 1, response.requestHash == request.digest, response.identityKey.count == 32,
              response.senderKey.count == 32, response.signature.count == 64, response.sealed.count <= 4096,
              let root = try? Curve25519.Signing.PublicKey(rawRepresentation: response.identityKey),
              root.isValidSignature(response.signature, for: response.message) else { throw PersonalPairingError.authentication }
        let sender = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: response.senderKey)
        let secret = try agreement.sharedSecretFromKeyAgreement(with: sender)
        let key = PairingWire.key(secret, requestHash: request.digest, sender: response.senderKey)
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: response.sealed), using: key, authenticating: response.header)
        let payload = try JSONDecoder().decode(PairingPayload.self, from: clear)
        guard payload.certificate.identityPublicKey == response.identityKey, payload.certificate.devicePublicKey == request.signingKey else { throw PersonalPairingError.mismatch }
        let credential = PersonalLocalCredential(certificate: payload.certificate, devicePrivateKey: signing.rawRepresentation,
            vaultRecoveryKey: payload.vaultRecoveryKey, memoryRecoveryKey: payload.memoryRecoveryKey)
        try credential.validate(role: .kelvin)
        return PersonalPairingApproval(credential: credential, expires: request.expires, confirmationCode: response.confirmationCode)
    }
}

public struct PersonalPairingApproval {
    private let credential: PersonalLocalCredential
    private let expires: UInt64
    public let confirmationCode: String
    public var identityID: String { credential.certificate.identityID }
    fileprivate init(credential: PersonalLocalCredential, expires: UInt64, confirmationCode: String) {
        self.credential = credential; self.expires = expires; self.confirmationCode = confirmationCode
    }
    // Call only after out-of-band comparison of the response confirmation code.
    public func install(confirmedCode: String) async throws -> PersonalDeviceCertificate {
        guard confirmedCode == confirmationCode else { throw PersonalPairingError.mismatch }
        guard PairingWire.now() < expires else { throw PersonalPairingError.expired }
        return try await PersonalIdentityStore.install(credential, role: .kelvin, expires: expires)
    }
}

public enum PersonalPairingIssuer {
    public static func verificationCode(for requestCode: String) throws -> String {
        let request = try PairingWire.decode(PairingRequest.self, requestCode, prefix: "SPP1-REQ:")
        try request.validate(now: PairingWire.now())
        return PairingWire.code(request.digest)
    }
    // Only Wallet calls this after authenticated access to its bound wallet phrase and request-code comparison.
    public static func issue(requestCode: String, confirmedCode: String, phrase: String, expectedIdentityID: String) throws -> PersonalPairingOffer {
        let request = try PairingWire.decode(PairingRequest.self, requestCode, prefix: "SPP1-REQ:")
        try request.validate(now: PairingWire.now())
        guard confirmedCode == PairingWire.code(request.digest) else { throw PersonalPairingError.mismatch }
        let canonical = try PersonalIdentity.canonicalPhrase(phrase)
        let root = try PersonalIdentity.root(canonical)
        guard try PersonalIdentity.identityID(canonical) == expectedIdentityID else { throw PersonalPairingError.mismatch }
        let identity = root.publicKey.rawRepresentation
        let unsigned = PersonalDeviceCertificate(version: 1, identityPublicKey: identity, devicePublicKey: request.signingKey, role: .kelvin, signature: Data())
        let cert = PersonalDeviceCertificate(version: 1, identityPublicKey: identity, devicePublicKey: request.signingKey, role: .kelvin, signature: try root.signature(for: unsigned.signingMessage))
        let payload = PairingPayload(certificate: cert,
            vaultRecoveryKey: PersonalIdentity.derive(canonical, purpose: "vault-recovery.v1").withUnsafeBytes { Data($0) },
            memoryRecoveryKey: PersonalIdentity.derive(canonical, purpose: "kelvin-memory-recovery.v1").withUnsafeBytes { Data($0) })
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let sender = ephemeral.publicKey.rawRepresentation
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: request.agreementKey)
        let key = PairingWire.key(try ephemeral.sharedSecretFromKeyAgreement(with: peer), requestHash: request.digest, sender: sender)
        let draft = PairingResponse(version: 1, requestHash: request.digest, identityKey: identity, senderKey: sender, sealed: Data(), signature: Data())
        guard let sealed = try AES.GCM.seal(JSONEncoder().encode(payload), using: key, authenticating: draft.header).combined else { throw PersonalPairingError.authentication }
        let unsignedResponse = PairingResponse(version: 1, requestHash: request.digest, identityKey: identity, senderKey: sender, sealed: sealed, signature: Data())
        let response = PairingResponse(version: 1, requestHash: request.digest, identityKey: identity, senderKey: sender, sealed: sealed, signature: try root.signature(for: unsignedResponse.message))
        try request.validate(now: PairingWire.now())
        return PersonalPairingOffer(code: try PairingWire.encode(response, prefix: "SPP1-RES:"), confirmationCode: response.confirmationCode)
    }
}
