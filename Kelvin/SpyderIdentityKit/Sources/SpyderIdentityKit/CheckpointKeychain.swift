#if canImport(Security)
import Foundation
import Security

/// Synchronous callback storage, serialized across instances in this process.
/// No other process may write these records. ThisDeviceOnly prevents migration via normal
/// backups, not rollback by a privileged attacker or deletion of all local state.
/// A trusted external minimum height and explicit recovery procedure are still
/// required. Never reset automatically on a Keychain error or missing record.
public final class SpyderCheckpointKeychain: @unchecked Sendable {
    private static let lock = NSLock()
    public enum Failure: Error { case keychain(OSStatus), malformed, missing }
    private let anchor: SpyderCheckpointAnchor
    private let service = "com.spyder.identitykit.checkpoint.v1"
    private let account: String
    private var seenCheckpoint = false
    public init(anchor: SpyderCheckpointAnchor) {
        self.anchor = anchor
        self.account = "\(anchor.chain_id):\(anchor.genesis_hash):\(anchor.validator_set_hash)"
    }
    private func query() -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
        #if os(macOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }
    public func restore(floor: UInt64, requireExisting: Bool) throws -> SpyderCheckpointRecord? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let record = try restoreLocked(floor: floor, requireExisting: requireExisting || seenCheckpoint)
        if record != nil { seenCheckpoint = true }
        return record
    }
    private func restoreLocked(floor: UInt64, requireExisting: Bool) throws -> SpyderCheckpointRecord? {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound {
            if requireExisting || floor > 0 { throw Failure.missing }; return nil
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = result as? Data, data.count <= 16 * 1024,
              let checkpoint = try? JSONDecoder().decode(SpyderCheckpointRecord.self, from: data) else { throw Failure.malformed }
        try SpyderCheckpointPolicy.validate(checkpoint, anchor: anchor, floor: floor)
        return checkpoint
    }
    /// Call after successful Rust verification; don't publish trust before this
    /// returns. An explicit enrollment/recovery path must authorize first write.
    public func persistVerified(_ next: SpyderCheckpointRecord, floor: UInt64, requireExisting: Bool) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let previous = try restoreLocked(floor: 0, requireExisting: requireExisting || seenCheckpoint)
        try SpyderCheckpointPolicy.advance(previous: previous, next: next, anchor: anchor, floor: floor, requirePrevious: requireExisting || seenCheckpoint)
        if previous == next { seenCheckpoint = true; return }
        let data = try JSONEncoder().encode(next)
        if previous == nil {
            var q = query()
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            q[kSecValueData as String] = data
            let status = SecItemAdd(q as CFDictionary, nil)
            guard status == errSecSuccess else { throw Failure.keychain(status) }
        } else {
            let status = SecItemUpdate(query() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard status == errSecSuccess else { throw Failure.keychain(status) }
        }
        seenCheckpoint = true
    }
}
#endif
