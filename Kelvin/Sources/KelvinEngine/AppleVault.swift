#if canImport(Security) && canImport(CryptoKit)
import Foundation
import Security
import CryptoKit
public final class AppleVault: CredentialBroker, @unchecked Sendable {
    private let service = "com.kelvin.ac.vault.v1"
    private let lock = NSLock()
    public init() {}
    private func query(_ account: String) -> [String: Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:account,kSecAttrSynchronizable as String:false] }
    private func read(_ account: String) throws -> Data { var q = query(account); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne; var out: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary,&out); if status == errSecItemNotFound {throw KelvinError.noCredential}; guard status == errSecSuccess, let data = out as? Data else {throw KelvinError.denied}; return data }
    private func save(_ bytes: Data, account: String) throws { let q = query(account); let status = SecItemUpdate(q as CFDictionary,[kSecValueData as String:bytes] as CFDictionary); if status == errSecItemNotFound {var add = q; add[kSecValueData as String] = bytes; add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly; guard SecItemAdd(add as CFDictionary,nil) == errSecSuccess else {throw KelvinError.denied}} else if status != errSecSuccess {throw KelvinError.denied} }
    private func account(_ ref: CredentialRef) -> String { "provider/\(ref.workspace.uuidString)/\(ref.provider.rawValue)" }
    public func set(_ secret: String, ref: CredentialRef) throws { guard !secret.isEmpty, secret.utf8.count <= 8192, !secret.contains("\n"), !secret.contains("\r") else {throw KelvinError.invalidInput}; lock.lock(); defer{lock.unlock()}; try save(Data(secret.utf8),account:account(ref)) }
    public func remove(_ ref: CredentialRef) throws { lock.lock(); defer{lock.unlock()}; let result = SecItemDelete(query(account(ref)) as CFDictionary); guard result == errSecSuccess || result == errSecItemNotFound else {throw KelvinError.denied} }
    public func credential(_ ref: CredentialRef) async throws -> String { try readCredential(ref) }
    private func readCredential(_ ref: CredentialRef) throws -> String {lock.lock(); defer{lock.unlock()}; guard let s = String(data:try read(account(ref)),encoding:.utf8) else {throw KelvinError.denied}; return s}
    public func memoryCipher(existingStore: Bool) throws -> AppleCipher {lock.lock(); defer{lock.unlock()}; let name = "memory-encryption-key"; do {let data = try read(name); guard data.count == 32 else {throw KelvinError.denied}; return AppleCipher(key:SymmetricKey(data:data))} catch KelvinError.noCredential {guard !existingStore else {throw KelvinError.denied}; let key = SymmetricKey(size:.bits256); try save(key.withUnsafeBytes{Data($0)},account:name); return AppleCipher(key:key)} }
}
public struct AppleCipher: DataCipher { private let key: SymmetricKey; fileprivate init(key: SymmetricKey){self.key=key}; public func seal(_ data: Data) throws -> Data {guard let bytes = try AES.GCM.seal(data,using:key).combined else {throw KelvinError.denied}; return bytes}; public func open(_ data: Data) throws -> Data {try AES.GCM.open(AES.GCM.SealedBox(combined:data),using:key)} }
#endif
