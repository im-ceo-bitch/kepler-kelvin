import Foundation
import Security

/// A device-local high-water mark. Never contains the mnemonic, content keys, or plaintext.
/// Not consensus: a clean device has no checkpoint and a multi-version jump has no ancestry proof.
struct PersonalStorageCheckpoint: Codable, Equatable {
    let sequence: UInt64
    let digest: Data
    init(head: PersonalStorageRoot.Head) { sequence = head.sequence; digest = head.digest }
    func validate(_ candidate: PersonalStorageRoot.Head?) throws {
        guard sequence > 0, digest.count == 32 else { throw PersonalStorageError.checkpointUnavailable }
        guard let candidate, candidate.sequence >= sequence else { throw PersonalStorageError.rollback }
        if candidate.sequence == sequence && candidate.digest != digest { throw PersonalStorageError.rollback }
        if candidate.sequence > sequence && candidate.sequence - sequence == 1 && candidate.previous != digest { throw PersonalStorageError.rollback }
    }
}
enum PersonalStorageCheckpointStore {
    // Serializes read/compare/write across clients in this application process.
    private static let lock = NSLock()
    private static func query(_ locator: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.spyder.personal.storage.checkpoint.v1",
            kSecAttrAccount as String: locator, kSecAttrSynchronizable as String: false]
        #if os(macOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }
    private static func load(_ locator: String) throws -> PersonalStorageCheckpoint? {
        var q = query(locator)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data,
              let value = try? JSONDecoder().decode(PersonalStorageCheckpoint.self, from: bytes),
              value.sequence > 0, value.digest.count == 32 else { throw PersonalStorageError.checkpointUnavailable }
        return value
    }
    static func confirmed(locator: String) throws -> PersonalStorageCheckpoint? {
        lock.lock(); defer { lock.unlock() }
        return try load(locator)
    }
    static func validate(locator: String, head: PersonalStorageRoot.Head?) throws {
        lock.lock(); defer { lock.unlock() }
        try load(locator)?.validate(head)
    }
    static func confirm(locator: String, head: PersonalStorageRoot.Head) throws {
        lock.lock(); defer { lock.unlock() }
        let old = try load(locator)
        try old?.validate(head)
        let next = PersonalStorageCheckpoint(head: head)
        if old == next { return }
        let bytes = try JSONEncoder().encode(next)
        var q = query(locator)
        let status: OSStatus
        if old == nil {
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            q[kSecValueData as String] = bytes
            status = SecItemAdd(q as CFDictionary, nil)
        } else {
            status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: bytes] as CFDictionary)
        }
        guard status == errSecSuccess else { throw PersonalStorageError.checkpointUnavailable }
    }
}
