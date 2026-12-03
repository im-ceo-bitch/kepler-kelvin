import Foundation

/// Verified local registry projection. This is not a finalized network view and
/// must never authorize remote access without an authoritative freshness proof.
public struct PersonalDeviceRegistry {
    public let identityPublicKey: Data
    public private(set) var devices: [Data: PersonalDeviceCertificate] = [:]
    public private(set) var revocations: [Data: PersonalDeviceRevocation] = [:]
    public init(identityPublicKey: Data) { self.identityPublicKey = identityPublicKey }
    public mutating func enroll(_ certificate: PersonalDeviceCertificate) throws {
        guard certificate.identityPublicKey == identityPublicKey, certificate.verify() else { throw PersonalIdentityError.invalidCredential }
        let key = certificate.devicePublicKey
        if revocations[key] != nil { return }
        try checkCapacity(key)
        if let old = devices[key] {
            guard old.role == certificate.role else { throw PersonalIdentityError.invalidCredential }
            if !certificate.signature.lexicographicallyPrecedes(old.signature) { return }
        }
        devices[key] = certificate
    }
    public mutating func revoke(_ revocation: PersonalDeviceRevocation) throws {
        guard revocation.identityPublicKey == identityPublicKey, revocation.verify() else { throw PersonalIdentityError.invalidCredential }
        let key = revocation.devicePublicKey
        try checkCapacity(key)
        if let old = revocations[key], !revocation.signature.lexicographicallyPrecedes(old.signature) { return }
        devices.removeValue(forKey: key); revocations[key] = revocation
    }
    public func containsActive(_ key: Data, role: PersonalRole) -> Bool { devices[key]?.role == role && revocations[key] == nil }
    private func checkCapacity(_ key: Data) throws {
        guard devices[key] != nil || revocations[key] != nil || devices.count + revocations.count < 1024 else { throw PersonalIdentityError.unavailable }
    }
    public mutating func merge(_ other: Self) throws {
        guard other.identityPublicKey == identityPublicKey else { throw PersonalIdentityError.invalidCredential }
        var next = self
        for record in other.revocations.values { try next.revoke(record) }
        for record in other.devices.values { try next.enroll(record) }
        self = next
    }
}
