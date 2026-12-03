import Foundation
import Security
import LocalAuthentication

/// App-private, non-synchronizable Keychain. No cross-app access group and no wallet keys.
/// An authenticated local credential does not imply network registration or data restoration.
public enum PersonalIdentityStore {
    private static func query(_ role: PersonalRole) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.spyder.personal.identity.v1." + role.rawValue,
            kSecAttrAccount as String: "device-credential", kSecAttrSynchronizable as String: false]
        #if os(macOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }
    /// Returns nil only for an actual missing item; denial/corruption never acts as absence.
    public static func unlock(role: PersonalRole) throws -> PersonalDeviceCertificate? {
        let context = LAContext()
        context.localizedReason = "Unlock Spyder ID"
        defer { context.invalidate() }
        var q = query(role)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw PersonalIdentityError.keychain(status) }
        guard let credential = try? JSONDecoder().decode(PersonalLocalCredential.self, from: data) else { throw PersonalIdentityError.invalidCredential }
        try credential.validate(role: role)
        return credential.certificate
    }
    /// Add-only, no replacement, no migration of existing local data. Caller must explicitly confirm enrollment.
    public static func enroll(phrase: String, role: PersonalRole) async throws -> PersonalDeviceCertificate {
        let credential = try PersonalIdentity.makeCredential(phrase, role: role)
        return try await install(credential, role: role)
    }
    static func install(_ credential: PersonalLocalCredential, role: PersonalRole, expires: UInt64? = nil) async throws -> PersonalDeviceCertificate {
        try credential.validate(role: role)
        let context = LAContext()
        defer { context.invalidate() }
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Connect Spyder ID to this app") else { throw PersonalIdentityError.unavailable }
        try Task.checkCancellation()
        if let expires, Date().timeIntervalSince1970 >= Double(expires) { throw PersonalPairingError.expired }
        var error: Unmanaged<CFError>?
        #if os(macOS)
        let protection = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #else
        let protection = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        #endif
        guard let access = SecAccessControlCreateWithFlags(nil, protection, .userPresence, &error) else { throw PersonalIdentityError.unavailable }
        var q = query(role)
        q[kSecAttrAccessControl as String] = access
        q[kSecValueData as String] = try JSONEncoder().encode(credential)
        let status = SecItemAdd(q as CFDictionary, nil)
        if status == errSecDuplicateItem { throw PersonalIdentityError.alreadyEnrolled }
        guard status == errSecSuccess else { throw PersonalIdentityError.keychain(status) }
        return credential.certificate
    }
}
