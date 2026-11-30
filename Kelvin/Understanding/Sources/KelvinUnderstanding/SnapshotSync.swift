import Foundation

/// The transport must implement compare-and-swap, authenticated account binding and encryption.
/// This layer never silently merges divergent personal memories.
public struct RemoteMemorySnapshot: Sendable {
    public let bytes: Data
    public let version: String
    public init(bytes: Data, version: String) { self.bytes=bytes; self.version=version }
}
public protocol MemorySnapshotTransport: Sendable {
    func read(scope: MemoryScope) async throws -> RemoteMemorySnapshot?
    func write(scope: MemoryScope, bytes: Data, expectedVersion: String?) async throws -> String
}
public enum SnapshotSyncError: Error, Equatable { case disabled, changed, missing, conflict }
public struct SnapshotReview: Sendable {
    public let remote: RemoteMemorySnapshot
    public let localBefore: Data
    public let scope: MemoryScope
}
public actor SnapshotSync {
    private let transport: any MemorySnapshotTransport
    private let engine: MemoryEngine
    public init(engine: MemoryEngine, transport: any MemorySnapshotTransport) { self.engine=engine; self.transport=transport }
    public func inspect(enabled: Bool) async throws -> SnapshotReview? {
        guard enabled else { throw SnapshotSyncError.disabled }
        let local = try await engine.exportLocal()
        guard let remote = try await transport.read(scope:engine.scope) else { return nil }
        try await engine.validateBackup(remote.bytes)
        return SnapshotReview(remote:remote,localBefore:local,scope:engine.scope)
    }
    public func upload(enabled: Bool, approved: Bool, expectedVersion: String?) async throws -> String {
        guard enabled, approved else {throw SnapshotSyncError.disabled}
        // Export strips queue, event IDs and sharing grants; never publish proposals.
        let bytes = try await engine.exportForSync()
        return try await transport.write(scope:engine.scope,bytes:bytes,expectedVersion:expectedVersion)
    }
    public func restore(_ review: SnapshotReview, enabled: Bool, approved: Bool) async throws {
        guard enabled, approved else {throw SnapshotSyncError.disabled}
        guard review.scope == engine.scope else {throw MemoryError.scope}
        guard let current = try await transport.read(scope:engine.scope), current.version == review.remote.version, current.bytes == review.remote.bytes else {throw SnapshotSyncError.changed}
        try await engine.restoreIfUnchanged(current.bytes,expectedLocal:review.localBefore)
    }
}
