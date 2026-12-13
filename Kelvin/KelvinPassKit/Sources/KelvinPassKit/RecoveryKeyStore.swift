#if canImport(Security) && canImport(LocalAuthentication)
import Foundation
import Security
import LocalAuthentication

/// Optional explicit device-local storage. Never automatically stores portable credentials.
/// A copied file remains portable using its password or printed recovery key.
public struct KelvinPassRecoveryKeyStore: Sendable {
    private let service = "com.kelvin.ac.kelvinpass.recovery.v1"
    public init() {}
    private func query(scope: UUID, documentID: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: scope.uuidString + "/" + documentID.uuidString,
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }
    public func saveNew(_ recoveryKey: String, scope: UUID, documentID: UUID) throws {
        var bytes = try KelvinPassSecurityEngine.decodeRecoveryKey(recoveryKey); defer { bytes.kelvinErase() }
        guard let acl = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, nil) else { throw KelvinPassError.keychainFailure }
        var q = query(scope: scope, documentID: documentID)
        q[kSecAttrAccessControl as String] = acl; q[kSecValueData as String] = bytes
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw KelvinPassError.keychainFailure }
    }
    public func read(scope: UUID, documentID: UUID, reason: String) throws -> String {
        let context = LAContext()
        defer { context.invalidate() }
        var q = query(scope: scope, documentID: documentID)
        q[kSecUseAuthenticationContext as String] = context
        q[kSecUseOperationPrompt as String] = reason
        q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, var data = result as? Data, data.count == 32 else { throw KelvinPassError.keychainFailure }
        defer { data.kelvinErase() }
        return "KPR1-" + data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    public func delete(scope: UUID, documentID: UUID) throws {
        let status = SecItemDelete(query(scope: scope, documentID: documentID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KelvinPassError.keychainFailure }
    }
}
#endif
