import Foundation
import CryptoKit

/// Permanent revocation intent for a single app device key, signed by the recovery root.
/// This is an offline proof only. A consensus-backed registry must publish and enforce it.
/// Re-enrollment must create a fresh device key; there is no "unrevoke" operation.
public struct PersonalDeviceRevocation: Codable, Equatable {
    public let version: Int
    public let identityPublicKey: Data
    public let devicePublicKey: Data
    public let signature: Data
    public var signingMessage: Data {
        Data("spyder.personal.device.revoke.v1\0".utf8) + identityPublicKey + devicePublicKey
    }
    public func verify() -> Bool {
        guard version == 1, identityPublicKey.count == 32, devicePublicKey.count == 32, signature.count == 64,
              let root = try? Curve25519.Signing.PublicKey(rawRepresentation: identityPublicKey) else { return false }
        return root.isValidSignature(signature, for: signingMessage)
    }
    public func revokes(_ certificate: PersonalDeviceCertificate) -> Bool {
        verify() && certificate.verify() && identityPublicKey == certificate.identityPublicKey && devicePublicKey == certificate.devicePublicKey
    }
    /// Root authority only; never delegate this operation to a Kelvin agent.
    public static func sign(phrase: String, target: PersonalDeviceCertificate, expectedIdentityID: String) throws -> Self {
        let canonical = try PersonalIdentity.canonicalPhrase(phrase)
        let root = try PersonalIdentity.root(canonical)
        guard target.verify(), target.identityPublicKey == root.publicKey.rawRepresentation,
              target.identityID == expectedIdentityID else { throw PersonalPairingError.mismatch }
        let unsigned = Self(version: 1, identityPublicKey: target.identityPublicKey, devicePublicKey: target.devicePublicKey, signature: Data())
        return Self(version: 1, identityPublicKey: unsigned.identityPublicKey, devicePublicKey: unsigned.devicePublicKey, signature: try root.signature(for: unsigned.signingMessage))
    }
}
