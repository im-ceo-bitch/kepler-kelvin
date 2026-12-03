import Foundation
import CryptoKit
import BIP39MnemonicKit

public enum PersonalIdentityError: LocalizedError {
    case invalidPhrase, invalidCredential, alreadyEnrolled, unavailable, keychain(Int32)
    public var errorDescription: String? {
        switch self {
        case .invalidPhrase: return "A valid 24-word English BIP-39 recovery phrase is required."
        case .invalidCredential: return "The local identity credential failed validation. No data was replaced."
        case .alreadyEnrolled: return "This app already has a Spyder ID. Unlock it; existing identity was not replaced."
        case .unavailable: return "Protected identity storage or device authentication is unavailable."
        case .keychain(let status): return "Protected identity storage error (\(status))."
        }
    }
}

public enum PersonalRole: String, Codable, CaseIterable {
    case wallet, kelvin
    var code: UInt8 { self == .wallet ? 1 : 2 }
}

/// Public, offline device enrollment proof. Not a network session or finality proof.
public struct PersonalDeviceCertificate: Codable, Equatable {
    public let version: Int
    public let identityPublicKey: Data
    public let devicePublicKey: Data
    public let role: PersonalRole
    public let signature: Data
    public var identityID: String { identityPublicKey.map { String(format: "%02x", $0) }.joined() }
    public var signingMessage: Data {
        Data("spyder.personal.device.v1\0".utf8) + identityPublicKey + devicePublicKey + Data([role.code])
    }
    public func verify() -> Bool {
        guard version == 1, identityPublicKey.count == 32, devicePublicKey.count == 32, signature.count == 64,
              let root = try? Curve25519.Signing.PublicKey(rawRepresentation: identityPublicKey),
              (try? Curve25519.Signing.PublicKey(rawRepresentation: devicePublicKey)) != nil else { return false }
        return root.isValidSignature(signature, for: signingMessage)
    }
}

/// Compatibility profile: preserve the existing Wallet v1 identity and vault derivation
/// for 24-word phrases. Do not use a wallet transaction signing key as an identity key.
public enum PersonalIdentity {
    public static func canonicalPhrase(_ phrase: String) throws -> String {
        let words = phrase.lowercased().split(whereSeparator: \.isWhitespace)
        guard words.count == 24 else { throw PersonalIdentityError.invalidPhrase }
        let canonical = words.joined(separator: " ")
        guard BIP39.validate(canonical) else { throw PersonalIdentityError.invalidPhrase }
        return canonical
    }
    public static func generatePhrase() throws -> String {
        try canonicalPhrase(BIP39.generate(strength: .bits256).phrase)
    }
    static func derive(_ canonical: String, purpose: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(canonical.utf8)),
            salt: Data("com.spyder.wallet.root.v1".utf8), info: Data(purpose.utf8), outputByteCount: 32)
    }
    static func root(_ canonical: String) throws -> Curve25519.Signing.PrivateKey {
        try Curve25519.Signing.PrivateKey(rawRepresentation: derive(canonical, purpose: "identity-signing.v1").withUnsafeBytes { Data($0) })
    }
    public static func identityID(_ phrase: String) throws -> String {
        try root(canonicalPhrase(phrase)).publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined()
    }
    static func makeCredential(_ phrase: String, role: PersonalRole, device: Curve25519.Signing.PrivateKey = .init()) throws -> PersonalLocalCredential {
        let canonical = try canonicalPhrase(phrase)
        let signing = try root(canonical)
        let unsigned = PersonalDeviceCertificate(version: 1, identityPublicKey: signing.publicKey.rawRepresentation, devicePublicKey: device.publicKey.rawRepresentation, role: role, signature: Data())
        let signed = PersonalDeviceCertificate(version: 1, identityPublicKey: unsigned.identityPublicKey, devicePublicKey: unsigned.devicePublicKey, role: role, signature: try signing.signature(for: unsigned.signingMessage))
        // Keep recovery domains separate. No mnemonic, wallet seed or root signing private key is persisted here.
        return PersonalLocalCredential(certificate: signed, devicePrivateKey: device.rawRepresentation,
            vaultRecoveryKey: derive(canonical, purpose: "vault-recovery.v1").withUnsafeBytes { Data($0) },
            memoryRecoveryKey: role == .kelvin ? derive(canonical, purpose: "kelvin-memory-recovery.v1").withUnsafeBytes { Data($0) } : nil)
    }
}

// Deliberately internal: the application API exposes only public certificate metadata.
struct PersonalLocalCredential: Codable {
    let certificate: PersonalDeviceCertificate
    let devicePrivateKey: Data
    let vaultRecoveryKey: Data
    let memoryRecoveryKey: Data?
    func validate(role: PersonalRole) throws {
        guard certificate.role == role, certificate.verify(), vaultRecoveryKey.count == 32,
              (role == .kelvin ? memoryRecoveryKey?.count == 32 : memoryRecoveryKey == nil),
              let device = try? Curve25519.Signing.PrivateKey(rawRepresentation: devicePrivateKey),
              device.publicKey.rawRepresentation == certificate.devicePublicKey else { throw PersonalIdentityError.invalidCredential }
    }
}
