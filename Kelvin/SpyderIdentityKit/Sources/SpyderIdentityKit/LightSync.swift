import Foundation

/// Progress reports only locally verified checkpoints. An advertised target is not a proof.
public struct IdentitySyncProgress: Equatable, Sendable {
    public let verifiedHeight: UInt64
    public let advertisedHeight: UInt64
    public let evidenceRequests: Int
    public var reachedAdvertisedHeight: Bool { verifiedHeight == advertisedHeight }
}

public enum IdentitySyncFailure: Error, Equatable, Sendable {
    case busy, noUsableSource, needsSynchronization(IdentitySyncProgress), invalidCheckpoint
}

/// Internal orchestration: production callers supply the native verifier and protected store.
/// No public injection path can mint VerifiedDeviceState or alter trusted checkpoints.
struct IdentitySyncEngine {
    struct Limits {
        let requests: Int
        let bytes: Int
        let batchCount: Int
        let batchBytes: Int
        static let standard = Self(requests: 64, bytes: 32 * 1024 * 1024, batchCount: 16, batchBytes: 8 * 1024 * 1024)
    }
    struct Outcome {
        let checkpoint: SpyderCheckpointRecord?
        let progress: IdentitySyncProgress
    }
    let limits: Limits
    var requests = 0
    var bytes = 0
    /// `verify` must not persist. Only exact, monotonic, locally verified results are committed.
    mutating func advance(from initial: SpyderCheckpointRecord?, to target: UInt64,
                          anchor: SpyderCheckpointAnchor,
                          fetch: (UInt64) async throws -> String,
                          verify: (SpyderCheckpointRecord?, [String]) async throws -> SpyderCheckpointRecord,
                          commit: (SpyderCheckpointRecord?, SpyderCheckpointRecord) throws -> Void,
                          report: (IdentitySyncProgress) -> Void) async throws -> Outcome {
        var cp = initial
        var height = cp?.height ?? 0
        guard target > 0, target >= height else { throw IdentitySyncFailure.invalidCheckpoint }
        if let cp { try SpyderCheckpointPolicy.validate(cp, anchor: anchor, floor: 0) }
        func progress() -> IdentitySyncProgress { .init(verifiedHeight: height, advertisedHeight: target, evidenceRequests: requests) }
        while height < target && requests < limits.requests && bytes < limits.bytes {
            try Task.checkCancellation()
            var batch: [String] = []; var batchBytes = 0; var expected = height
            while expected < target && requests < limits.requests && bytes < limits.bytes && batch.count < limits.batchCount {
                try Task.checkCancellation()
                requests += 1 // Charge failed fetches, too.
                let item = try await fetch(expected + 1)
                try Task.checkCancellation()
                let size = item.utf8.count
                guard size > 0, size <= limits.batchBytes else { throw IdentitySyncFailure.invalidCheckpoint }
                // Charge discarded data, never exceed the per-call budget by more than one bounded fetch.
                let fits = size <= limits.bytes - bytes
                bytes += size
                if !fits || size > limits.batchBytes - batchBytes { break }
                batch.append(item); batchBytes += size; expected += 1
            }
            if batch.isEmpty { break }
            let next = try await verify(cp, batch)
            try Task.checkCancellation()
            guard next.height == expected else { throw IdentitySyncFailure.invalidCheckpoint }
            try SpyderCheckpointPolicy.advance(previous: cp, next: next, anchor: anchor, floor: expected, requirePrevious: cp != nil)
            try commit(cp, next)
            cp = next; height = expected; report(progress())
        }
        return Outcome(checkpoint: cp, progress: progress())
    }
}
