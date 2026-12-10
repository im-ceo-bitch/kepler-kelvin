import Foundation

// No public init / Decodable conformance: these values are produced by the local verifier.
public struct VerifiedDeviceState: Sendable {
    public let identity_id: String, device_key: String, role: IdentityRole, height: UInt64
    let network: IdentityNetwork, timestamp: UInt64, maxAge: UInt64, maxFuture: UInt64
    func validate(network: IdentityNetwork, now: Date) throws {
        guard self.network == network, height > 0 else { throw IdentityError.unverified }
        try checkFresh(timestamp: timestamp, maxAge: maxAge, maxFuture: maxFuture, now: now)
    }
}
public struct VerifiedSetupState: Sendable {
    public let identity_id: String, device_key: String, role: IdentityRole, height: UInt64, stage: String
    public let active_name: String?, name_available: Bool?, payload: IdentityOperation?
    let network: IdentityNetwork, timestamp: UInt64, maxAge: UInt64, maxFuture: UInt64
    func validate(network: IdentityNetwork, now: Date) throws {
        guard self.network == network, height > 0 else { throw IdentityError.unverified }
        try checkFresh(timestamp: timestamp, maxAge: maxAge, maxFuture: maxFuture, now: now)
    }
}
func checkFresh(timestamp: UInt64, maxAge: UInt64, maxFuture: UInt64, now: Date) throws {
    let time = now.timeIntervalSince1970 * 1000
    guard time.isFinite, time >= 0, time < Double(UInt64.max - 60_000) else { throw IdentityError.invalid }
    let t = UInt64(time)
    guard maxAge > 0, maxFuture <= 60_000, timestamp <= t + maxFuture, (timestamp > t || t - timestamp <= maxAge) else { throw IdentityError.expired }
}
public struct VerifiedName: Sendable { public let name: String, identityID: String, height: UInt64 }
/// Host-specific session endpoints must implement the canonical Rust challenge verifier,
/// atomic single-use nonce and current active-device authorization. No default endpoints fabricated.
public protocol SpyderSessionService {
    associatedtype Session
    func challenge(identity: String, device: String, role: IdentityRole) async throws -> IdentityChallenge
    func exchange(proof: IdentitySessionProof) async throws -> Session
}
#if canImport(CryptoKit) && canImport(Security) && canImport(LocalAuthentication) && canImport(BIP39MnemonicKit)
public extension SpyderDeviceStore {
    func signIn<S: SpyderSessionService>(service: S, network: IdentityNetwork, audience: String, expectedIdentity: String, verifiedDevice: VerifiedDeviceState) async throws -> S.Session {
        try verifiedDevice.validate(network: network, now: Date())
        let challenge = try await service.challenge(identity: expectedIdentity, device: verifiedDevice.device_key, role: role)
        let proof = try await signSession(challenge, network: network, audience: audience, expectedIdentity: expectedIdentity, verifiedDevice: verifiedDevice)
        try Task.checkCancellation()
        return try await service.exchange(proof: proof)
    }
}
#endif
