import Foundation

/// UI lifecycle only; not a substitute for cryptographic or host authorization.
/// Use a monotonic clock, never wall-clock time. An expired attempt cannot be revived.
public struct KelvinDocumentSession: Sendable {
    public enum Status: Equatable, Sendable { case locked, unlocking, unlocked }
    public private(set) var status: Status = .locked
    public private(set) var generation = UUID()
    private var deadline: TimeInterval?
    public static let maximumDuration: TimeInterval = 300
    public init() {}
    public mutating func begin() -> UUID? {
        guard status == .locked else { return nil }
        generation = UUID(); status = .unlocking; deadline = nil
        return generation
    }
    @discardableResult public mutating func complete(_ attempt: UUID, now: TimeInterval) -> Bool {
        guard status == .unlocking, generation == attempt, now.isFinite, now >= 0 else { return false }
        let expiry = now + Self.maximumDuration
        guard expiry.isFinite, expiry > now else { return false }
        deadline = expiry; status = .unlocked; return true
    }
    public func permits(_ attempt: UUID, now: TimeInterval) -> Bool {
        guard status == .unlocked, generation == attempt, let deadline, now.isFinite, now >= deadline - Self.maximumDuration else { return false }
        return now < deadline
    }
    public mutating func lock() { generation = UUID(); status = .locked; deadline = nil }
}

/// A review contains only IDs in the authenticated presentation, in document order.
public struct KelvinDocumentSelection: Sendable {
    private let order: [UUID]
    private let allowed: Set<UUID>
    public private(set) var ids: Set<UUID> = []
    public init(recordOrder: [UUID]) {
        var seen = Set<UUID>()
        order = recordOrder.filter { seen.insert($0).inserted }
        allowed = seen
    }
    public mutating func toggle(_ id: UUID) {
        guard allowed.contains(id) else { return }
        if !ids.insert(id).inserted { ids.remove(id) }
    }
    public mutating func selectAll() { ids = allowed }
    public mutating func clear() { ids = [] }
    public var orderedIDs: [UUID] { order.filter { ids.contains($0) } }
}
