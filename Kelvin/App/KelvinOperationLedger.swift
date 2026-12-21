import Foundation

/// Local mutations have one exclusive owner. A separate sync flight may wait for
/// the network while the user works; it must obtain a commit lease to mutate.
enum KelvinOperationKind: Hashable, Sendable {
    case startup, account, conversation, pass, memory, intelligence, vault, documents, transfer
    case memorySync, vaultSync, privateFiles
    var isSync: Bool { self == .memorySync || self == .vaultSync || self == .privateFiles }
}
struct KelvinOperationLease: Equatable, Sendable {
    fileprivate let id = UUID()
    let kind: KelvinOperationKind
}
enum KelvinSyncDeferred: Error { case foreground }
enum KelvinSyncOutcome: Equatable, Sendable {
    case success, retry, deferred, blocked
}
struct KelvinSyncRetrySchedule {
    private var failures: [KelvinOperationKind: Int] = [:]
    private var deadlines: [KelvinOperationKind: Date] = [:]
    func deadline(for kind: KelvinOperationKind) -> Date { deadlines[kind] ?? .distantPast }
    mutating func finish(_ kind: KelvinOperationKind, outcome: KelvinSyncOutcome, now: Date) {
        switch outcome {
        case .success, .blocked: failures[kind] = nil; deadlines[kind] = nil
        case .deferred: deadlines[kind] = now.addingTimeInterval(2)
        case .retry:
            let failures = min((self.failures[kind] ?? 0) + 1, 6)
            self.failures[kind] = failures
            deadlines[kind] = now.addingTimeInterval(min(120, 5 * Double(1 << (failures - 1))))
        }
    }
}
struct KelvinOperationLedger: Equatable {
    private var active: KelvinOperationLease?
    private var sync: KelvinOperationLease?
    private var pending: [KelvinOperationKind] = []
    var activeKind: KelvinOperationKind? { active?.kind }
    var activeCount: Int { active == nil ? 0 : 1 }
    var syncKind: KelvinOperationKind? { sync?.kind }
    var pendingKinds: [KelvinOperationKind] { pending }
    var hasPending: Bool { !pending.isEmpty }
    mutating func begin(_ kind: KelvinOperationKind) -> KelvinOperationLease? {
        guard active == nil, sync == nil || (!kind.isSync && kind != .account && kind != .transfer) else { return nil }
        // Private files use their own mutation boundary across CloudKit awaits.
        // Chat and credentials can still operate; document writers cannot race it.
        guard sync?.kind != .privateFiles || kind != .documents else { return nil }
        let lease = KelvinOperationLease(kind: kind)
        active = lease
        return lease
    }
    mutating func beginSync(_ kind: KelvinOperationKind) -> KelvinOperationLease? {
        guard kind.isSync, active == nil, sync == nil else { return nil }
        let lease = KelvinOperationLease(kind: kind)
        sync = lease
        pending.removeAll { $0 == kind }
        return lease
    }
    func ownsSync(_ lease: KelvinOperationLease) -> Bool { sync == lease }
    mutating func beginCommit(_ flight: KelvinOperationLease) -> KelvinOperationLease? {
        guard sync == flight, active == nil else { return nil }
        let lease = KelvinOperationLease(kind: flight.kind)
        active = lease
        return lease
    }
    @discardableResult mutating func end(_ lease: KelvinOperationLease) -> Bool {
        guard active == lease else { return false }
        active = nil
        return true
    }
    @discardableResult mutating func endSync(_ lease: KelvinOperationLease) -> Bool {
        guard sync == lease else { return false }
        sync = nil
        return true
    }
    mutating func request(_ kind: KelvinOperationKind) {
        guard kind.isSync, !pending.contains(kind) else { return }
        pending.append(kind)
    }
    mutating func takePending(where ready: (KelvinOperationKind) -> Bool = { _ in true }) -> KelvinOperationKind? {
        guard active == nil, sync == nil, let index = pending.firstIndex(where: ready) else { return nil }
        return pending.remove(at: index)
    }
    mutating func discard(_ kind: KelvinOperationKind) { pending.removeAll { $0 == kind } }
    mutating func clearPending() { pending.removeAll() }
}
