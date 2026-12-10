import Foundation

/// The pinned anchor is supplied by the trusted host, never an RPC response.
public struct SpyderCheckpointAnchor: Codable, Equatable, Sendable {
    public let chain_id: String
    public let genesis_hash: String
    public let validator_set_hash: String
    fileprivate var valid: Bool {
        !chain_id.isEmpty && chain_id.utf8.count <= 128 && chain_id.utf8.allSatisfy { $0 < 128 }
        && SpyderCheckpointPolicy.isHash(genesis_hash) && SpyderCheckpointPolicy.isHash(validator_set_hash)
    }
}
public struct SpyderCheckpointRecord: Codable, Equatable, Sendable {
    public let anchor: SpyderCheckpointAnchor
    public let height: UInt64
    public let block_hash: String
    public let timestamp_ms: UInt64
    public let balance_root: String
    public let identity_root: String?
}
public enum SpyderCheckpointPolicy {
    public enum Failure: Error { case invalid, wrongAnchor, rollback, conflict, missing }
    static func isHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    public static func validate(_ record: SpyderCheckpointRecord, anchor: SpyderCheckpointAnchor, floor: UInt64) throws {
        guard anchor.valid, record.anchor.valid, record.height > 0, isHash(record.block_hash),
              isHash(record.balance_root), record.identity_root.map(isHash) ?? true else { throw Failure.invalid }
        guard record.anchor == anchor else { throw Failure.wrongAnchor }
        guard record.height >= floor else { throw Failure.rollback }
    }
    /// `next` MUST be the checkpoint from a successful local Rust verification.
    /// Monotonic storage policy, not a cryptographic proof verifier.
    public static func advance(previous: SpyderCheckpointRecord?, next: SpyderCheckpointRecord,
                               anchor: SpyderCheckpointAnchor, floor: UInt64, requirePrevious: Bool) throws {
        try validate(next, anchor: anchor, floor: floor)
        guard let previous else {
            if requirePrevious { throw Failure.missing }; return
        }
        try validate(previous, anchor: anchor, floor: 0)
        guard next.height >= previous.height, next.timestamp_ms >= previous.timestamp_ms else { throw Failure.rollback }
        if next.height == previous.height && next != previous { throw Failure.conflict }
    }
}
