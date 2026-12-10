#if canImport(CryptoKit) && canImport(Security) && canImport(LocalAuthentication) && canImport(BIP39MnemonicKit)
import Foundation
import CryptoKit

/// App adapter. Network configuration is supplied by the host bundle, not by RPC.
public struct SpyderKelvinProfile: Sendable {
    public let identityID: String
    public let domain: String?
    public let deviceID: String
    public let stage: String
    public let height: UInt64
}
public enum SpyderKelvinError: LocalizedError {
    case unavailable, missingDevice, awaitingFinality, setupRequired, blocked, wrongIdentity, notRegistered, serverAhead
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "Spyder Identity network is not configured or the native Light Node is missing."
        case .missingDevice: return "No trusted Spyder device on this iPhone. Connect a device first."
        case .awaitingFinality: return "Operation submitted. Wait for blockchain finality, then continue."
        case .setupRequired: return "This device is not registered yet. Complete enrollment with your trusted Spyder app."
        case .blocked: return "This device has been revoked or has the wrong role."
        case .wrongIdentity: return "The linked Spyder ID does not match this device."
        case .notRegistered: return "No registered identity found for these recovery words. Resume creation only if you started registration before."
        case .serverAhead: return "The server has a newer verified checkpoint. Synchronize again and retry."
        }
    }
}
public actor SpyderKelvinClient {
    private let store: SpyderDeviceStore
    #if canImport(SpyderIdentityLightFFI)
    private let light: SpyderIdentityLightClient
    private let configuration: IdentityLightConfiguration
    #endif
    public static var nativeAvailable: Bool {
        #if canImport(SpyderIdentityLightFFI)
        true
        #else
        false
        #endif
    }
    public init(trustedConfiguration data: Data) throws {
        #if canImport(SpyderIdentityLightFFI)
        let config = try IdentityLightConfiguration.loadTrusted(data)
        configuration = config; light = try SpyderIdentityLightClient(configuration: config)
        store = try SpyderDeviceStore(role: .kelvin, namespace: "com.kelvin.ac")
        #else
        throw SpyderKelvinError.unavailable
        #endif
    }
    public func generateNewPhrase() async throws -> String {
        guard try await store.unlock() == nil else { throw IdentityError.alreadyEnrolled }
        return try SpyderIdentity.generatePhrase()
    }
    public func prepareTrustedDevice() async throws -> String { try await store.prepareTrustedDevice() }
    public func acceptTrustedCertificate(_ data: Data, expectedIdentity: String? = nil) async throws {
        #if canImport(SpyderIdentityLightFFI)
        guard data.count <= 4096 else { throw IdentityError.invalid }
        let cert = try JSONDecoder().decode(SpyderDeviceCertificate.self, from: data)
        guard cert.verify(), cert.role == .kelvin else { throw IdentityError.invalid }
        if let expectedIdentity, expectedIdentity != cert.identityID { throw SpyderKelvinError.wrongIdentity }
        let verified = try await light.verifyDevice(identity: cert.identityID, device: cert.deviceID)
        try await store.acceptTrustedDevice(cert, verifiedDevice: verified, network: configuration.network)
        #else
        throw SpyderKelvinError.unavailable
        #endif
    }
    /// Only a newly created identity; never ask for an existing wallet's master phrase.
    /// The host holds the new phrase in memory only, until registration completes.
    public func advanceNewIdentity(phrase: String, name: String?, recovery: Bool = false, expectedIdentity: String? = nil) async throws -> SpyderKelvinProfile {
        #if canImport(SpyderIdentityLightFFI)
        let identity = try SpyderIdentity.identityID(phrase)
        let controller = try SpyderIdentity.controllerID(phrase)
        if let expectedIdentity, expectedIdentity != identity { throw SpyderKelvinError.wrongIdentity }
        // Recovery cannot register a new identity by accident or overwrite a local credential.
        if recovery {
            let probe = IdentityWire.hex(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
            let existing = try await light.setup(identity: identity, device: probe)
            guard existing.stage != "unregistered" else { throw SpyderKelvinError.notRegistered }
        }
        let certificate: SpyderDeviceCertificate
        if let current = try await store.unlock() {
            guard current.identityID == identity else { throw SpyderKelvinError.wrongIdentity }; certificate = current
        } else { certificate = try await store.enroll(phrase: phrase) }
        let plan = try await light.setup(identity: identity, device: certificate.deviceID, controller: controller, requestedName: name)
        if plan.stage == "device_blocked" { throw SpyderKelvinError.blocked }
        if let operation = plan.payload, ["identity_register", "device_enroll", "name_claim"].contains(operation.operation.kind) {
            let signed = try await store.signSetup(plan, phrase: phrase, network: configuration.network, requestedName: name)
            _ = try await light.submit(signed)
            throw SpyderKelvinError.awaitingFinality
        }
        guard plan.stage == "device_active" else { throw SpyderKelvinError.setupRequired }
        if name != nil && plan.active_name == nil { throw IdentityError.invalid }
        return .init(identityID: identity, domain: plan.active_name, deviceID: certificate.deviceID, stage: plan.stage, height: plan.height)
        #else
        throw SpyderKelvinError.unavailable
        #endif
    }
    public func signIn<S: SpyderSessionService>(service: S, expectedIdentity: String? = nil) async throws -> S.Session {
        #if canImport(SpyderIdentityLightFFI)
        guard let certificate = try await store.unlock() else { throw SpyderKelvinError.missingDevice }
        if let expectedIdentity, expectedIdentity != certificate.identityID { throw SpyderKelvinError.wrongIdentity }
        // Obtain the server minimum height first; the chain may advance between requests.
        let challenge = try await service.challenge(identity: certificate.identityID, device: certificate.deviceID, role: .kelvin)
        let verified = try await light.verifyDevice(identity: certificate.identityID, device: certificate.deviceID)
        guard verified.height >= challenge.minimum_height else { throw SpyderKelvinError.serverAhead }
        let proof = try await store.signSession(challenge, network: configuration.network, audience: "https://api.kelvin.ac", expectedIdentity: certificate.identityID, verifiedDevice: verified)
        try Task.checkCancellation()
        return try await service.exchange(proof: proof)
        #else
        throw SpyderKelvinError.unavailable
        #endif
    }
    /// Explicit name change only; ordinary recovery never renames an identity.
    public func changeDomain(expectedIdentity: String, expectedDomain: String?, name: String, phrase: String) async throws -> String {
        #if canImport(SpyderIdentityLightFFI)
        guard let cert = try await store.unlock(), cert.identityID == expectedIdentity else { throw SpyderKelvinError.wrongIdentity }
        let label = try IdentityWire.label(name)
        let plan = try await light.setup(identity: cert.identityID, device: cert.deviceID, requestedName: label, allowRename: true)
        guard plan.stage == "device_active", plan.active_name == expectedDomain, plan.name_available == true,
              plan.payload?.operation.kind == "name_claim" else { throw IdentityError.invalid }
        let signed = try await store.signSetup(plan, phrase: phrase, network: configuration.network, requestedName: label)
        return try await light.submit(signed)
        #else
        throw SpyderKelvinError.unavailable
        #endif
    }
    public func lookupDomain(_ name: String) async throws -> VerifiedName? {
        #if canImport(SpyderIdentityLightFFI)
        return try await light.resolveName(name)
        #else
        throw SpyderKelvinError.unavailable
        #endif
    }
    public func synchronize() async throws -> IdentitySyncProgress {
        #if canImport(SpyderIdentityLightFFI)
        return try await light.synchronize()
        #else
        throw SpyderKelvinError.unavailable
        #endif
    }
    public func profile(expectedIdentity: String) async throws -> SpyderKelvinProfile {
        #if canImport(SpyderIdentityLightFFI)
        guard let certificate = try await store.unlock() else { throw SpyderKelvinError.missingDevice }
        guard certificate.identityID == expectedIdentity else { throw SpyderKelvinError.wrongIdentity }
        let plan = try await light.setup(identity: certificate.identityID, device: certificate.deviceID)
        guard plan.stage == "device_active" else { throw SpyderKelvinError.blocked }
        return .init(identityID: certificate.identityID, domain: plan.active_name, deviceID: certificate.deviceID, stage: plan.stage, height: plan.height)
        #else
        throw SpyderKelvinError.unavailable
        #endif
    }
}
#endif
