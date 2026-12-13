import Foundation

/// Mutations share a storage/selection boundary until incremental sync is implemented.
/// All ownership is confined to the AppState main actor; no lock is held across await.
enum KelvinOperationKind: Hashable {
    case startup, account, conversation, pass, memory, intelligence, vault, documents, transfer
    case memorySync, vaultSync, privateFiles
}
struct KelvinOperationLease: Equatable {
    fileprivate let id = UUID()
    let kind: KelvinOperationKind
}
struct KelvinOperationLedger {
    private var active: KelvinOperationLease?
    private var pending: [KelvinOperationKind] = []
    var activeKind: KelvinOperationKind? { active?.kind }
    var activeCount: Int { active == nil ? 0 : 1 }
    var hasPending: Bool { !pending.isEmpty }
    mutating func begin(_ kind: KelvinOperationKind) -> KelvinOperationLease? {
        guard active == nil else { return nil }
        let lease = KelvinOperationLease(kind: kind)
        active = lease
        return lease
    }
    @discardableResult mutating func end(_ lease: KelvinOperationLease) -> Bool {
        guard active == lease else { return false }
        active = nil
        return true
    }
    mutating func request(_ kind: KelvinOperationKind) {
        guard kind == .memorySync || kind == .vaultSync, !pending.contains(kind) else { return }
        pending.append(kind)
    }
    mutating func takePending() -> KelvinOperationKind? {
        guard active == nil, !pending.isEmpty else { return nil }
        return pending.removeFirst()
    }
    mutating func clearPending() { pending.removeAll() }
}
