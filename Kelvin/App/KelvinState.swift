import SwiftUI
import UIKit
import Combine
import KelvinPassKit
import OSLog

// Fixed events only: no Error descriptions, identifiers, paths, URLs or user content.
enum KelvinDiagnostics {
    private static let logger = Logger(subsystem: "com.kelvin.ac", category: "reliability")
    static func operationFailed() { logger.error("operation_failed") }
    static func storageOpenFailed() { logger.error("storage_open_failed") }
}

// Bootstrap status is independent of storage handle ownership and network availability.
enum KelvinBootstrapPhase: Equatable {
    case idle, opening, restoring, ready, retryRequired
}

// Observable compatibility facade; feature implementations are in KelvinState*.swift.
@MainActor final class AppState: ObservableObject {
    @Published var workspaces: [Workspace] = []
    @Published var workspace: UUID? { didSet { if oldValue != workspace { invalidateVaultBrowseSnapshot(); operationLedger.resetActivityScope() } } }
    @Published var bootstrapPhase: KelvinBootstrapPhase = .idle
    @Published var conversations: [ConversationSummary] = []
    var passIndex = KelvinTranscriptIndex()
    // Access to already visible history only. This never releases the write lease.
    @Published var replyReadEpoch: UUID?
    var readingDuringReply: Bool {
        replyReadEpoch == vaultAuthorizationEpoch && vaultAuthorized && !retired
            && !sessionExpired && operationLedger.activeKind == .intelligence
    }
    @Published var vaultMessages: [Message] = []
    @Published var passConversations: [PassTopic] = []
    @Published var passTopicJump: UUID?
    @Published var passConversation: UUID?
    @Published var passNavigationRevision = UUID()
    @Published var passHistoryRevision = UUID()
    var passCatalogWorkspace: UUID?
    @Published var current: Conversation?
    @Published var historyRevision = UUID()
    var inheritedSegments: [RelatedContext] = []
    @Published var memories: [MemoryRecord] = []
    @Published var memoryRevision = UUID()
    @Published var conversation: UUID?
    @Published var status = ""
    var store: MemoryStore?
    let session: KelvinSession
    let vault: AppleVault
    @Published var cloudStatus = "Restoring Kelvin Cloud…"
    @Published var sessionExpired = false {
        willSet {
            if newValue && !sessionExpired && !retired {
                KelvinSessionStore.recordExpiry(session)
            }
        }
        didSet { if sessionExpired && !oldValue { lockVaultAccess(); suspendScheduledSync(clearBaseline: true) } }
    }
    @Published var cloudConflict = false
    @Published var vaultCloudEnabled = false
    @Published var vaultCloudStatus = "Vault cloud is not enabled"
    @Published var vaultCloudGeneration = 0 {
        didSet {
            if oldValue != vaultCloudGeneration {
                cancelVaultBrowseFlight()
                vaultSummaryLoad.reset()
            }
        }
    }
    @Published var vaultFaceIDEnabled = false
    @Published var vaultAuthorized = true
    @Published var vaultRevealOwner: UUID?
    @Published var vaultDocumentGeneration = 0 {
        didSet {
            if oldValue != vaultDocumentGeneration {
                cancelVaultBrowseFlight()
                if privateFileSyncEnabled && !privateFileSyncBusy { requestSync(.privateFiles) }
            }
        }
    }
    @Published var vaultRecencyGeneration = 0 { didSet { if oldValue != vaultRecencyGeneration { cancelVaultBrowseFlight() } } }
    // Account-scoped, RAM-only summaries. No secrets, document bytes or persisted cache.
    @Published var vaultBrowseSnapshot: KelvinVaultBrowseSnapshot?
    var vaultBrowseFlight: KelvinVaultBrowseFlight?
    var vaultSummaryLoad = KelvinVaultSummaryLoad()
    @Published var privateFileSyncEnabled = false
    @Published var privateFileSyncStatus = "Not synced"
    @Published var privateFileSyncLast: Date?
    @Published var privateFileSyncCount: Int?
    @Published var privateFileSyncHasKey = false
    var lastPrivateFileAttempt: Date?
    var privateFilePreference: String { "kelvin.icloud.privateFiles." + session.account.id }

    @Published var documentIntelligenceEnabled = false
    var passOfflineMode: Bool { false } // compatibility for sync gates; no offline assistant mode
    let vaultRecent = KelvinVaultRecency()
    @Published var vaultAuthorizationEpoch = UUID() { didSet { operationLedger.resetActivityScope() } }
    var vaultUnlockFlight: Task<Void, Error>?
    var vaultUnlockID: UUID?
    var vaultFaceIDKey: String { "kelvin.vault.faceID." + session.account.id }
    @Published var chatResetGeneration = UUID()
    @Published var secureComposerRequest = UUID()
    var secureComposerRequested = false
    var cloudBaseline: (revision: String, snapshot: KelvinCloudSnapshot)?
    var initialRestoreComplete = false
    var cloudSelectionNeedsReload = false
    var vaultCloudKeyInspected = false
    var markerKey: String { "kelvin.sync." + session.account.id }
    init(session: KelvinSession, dependencies: KelvinStateDependencies = .live) { self.session = session; self.dependencies = dependencies; self.vault = dependencies.makeVault(session.account.id); self.vaultFaceIDEnabled = UserDefaults.standard.bool(forKey: "kelvin.vault.faceID." + session.account.id); self.vaultAuthorized = !self.vaultFaceIDEnabled; self.documentIntelligenceEnabled = UserDefaults.standard.object(forKey: "kelvin.vault.documentAI." + session.account.id) == nil || UserDefaults.standard.bool(forKey: "kelvin.vault.documentAI." + session.account.id); UserDefaults.standard.removeObject(forKey: "kelvin.vault.offline." + session.account.id) }
    var activeCount: Int { operationLedger.activeCount }
    let dependencies: KelvinStateDependencies
    @Published private var operationLedger = KelvinOperationLedger()
    var runningLocalOperations: [KelvinOperationKind] { operationLedger.runningKinds }
    var queuedLocalOperations: [KelvinOperationKind] { operationLedger.pendingKinds }
    var localHistory: [KelvinLocalEvent] { operationLedger.history }
    func clearLocalHistory() {
        guard !operationLedger.history.isEmpty else { return }
        var next = operationLedger
        next.clearHistory()
        operationLedger = next
    }
    var busy: Bool { operationLedger.activeCount != 0 }
    var vaultCloudBusy: Bool { operationLedger.syncKind == .vaultSync || operationLedger.activeKind == .vaultSync || operationLedger.activeKind == .account }
    var memorySyncBusy: Bool { operationLedger.syncKind == .memorySync || operationLedger.activeKind == .memorySync }
    var privateFileSyncBusy: Bool { operationLedger.syncKind == .privateFiles || operationLedger.activeKind == .privateFiles }
    var loading: Bool { operationLedger.activeKind == .startup }
    // Provider consent is scoped to the account, not the selected workspace.
    var canManageProvider: Bool { !retired && !sessionExpired && UIApplication.shared.isProtectedDataAvailable }
    var foregroundBusy: Bool { busy && operationLedger.activeKind != .memorySync && operationLedger.activeKind != .vaultSync && operationLedger.activeKind != .privateFiles }
    private var syncWakeTask: Task<Void, Never>?
    private var syncWakeID: UUID?
    private var syncWakeAt: Date?
    private var syncWorker: Task<Void, Never>?
    private var syncRetry = KelvinSyncRetrySchedule()
    private var syncPausedForExclusiveOperation = false
    private(set) var retired = false

    func beginOperation(_ kind: KelvinOperationKind) -> KelvinOperationLease? {
        guard !retired else { return nil }
        // Publish only actual changes, not rejected acquisitions.
        var next = operationLedger
        guard let lease = next.begin(kind) else { return nil }
        operationLedger = next
        return lease
    }
    func endOperation(_ lease: KelvinOperationLease) {
        var next = operationLedger
        guard next.end(lease) else { return }
        operationLedger = next
        // A cancelled presentation read does not undo a committed local write.
        if lease.kind != .startup { repairCloudSelectionWhenPossible() }
        armSyncWake()
    }
    private func syncEligible(_ kind: KelvinOperationKind) -> Bool {
        guard !retired, !session.isLocal, !sessionExpired else { return false }
        switch kind {
        case .memorySync: return store != nil && !cloudConflict
        case .vaultSync: return true // Also discovers the existing encrypted key after unlock.
        case .privateFiles: return privateFileSyncEnabled && vaultAuthorized && !workspaces.isEmpty
        default: return false
        }
    }
    private var syncNetworkAllowed: Bool {
        !retired && !syncPausedForExclusiveOperation && !sessionExpired && !passOfflineMode &&
        UIApplication.shared.isProtectedDataAvailable && UIApplication.shared.applicationState == .active
    }
    func requestSync(_ kind: KelvinOperationKind) {
        guard !retired, !session.isLocal, !sessionExpired, kind.isSync else { return }
        // Offline mutations are still pending. Availability gates execution, not recording.
        var next = operationLedger
        next.request(kind)
        if next != operationLedger { operationLedger = next }
        armSyncWake()
    }
    func requestAllSync() {
        requestSync(.memorySync)
        if vaultCloudEnabled || !vaultCloudKeyInspected { requestSync(.vaultSync) }
        if privateFileSyncEnabled, lastPrivateFileAttempt.map({ Date().timeIntervalSince($0) >= 300 }) ?? true {
            requestSync(.privateFiles)
        }
    }
    private func cancelSyncWake() {
        syncWakeTask?.cancel(); syncWakeTask = nil; syncWakeID = nil; syncWakeAt = nil
    }
    private func armSyncWake() {
        guard syncNetworkAllowed, !busy, operationLedger.syncKind == nil else { return }
        let now = Date()
        let candidates = operationLedger.pendingKinds.filter { syncEligible($0) }
        guard let earliest = candidates.map({ syncRetry.deadline(for: $0) }).min() else { return }
        let target = max(now.addingTimeInterval(2), earliest)
        if let wake = syncWakeAt, syncWakeTask != nil, wake <= target { return }
        cancelSyncWake()
        let wakeID = UUID()
        syncWakeID = wakeID; syncWakeAt = target
        syncWakeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, target.timeIntervalSinceNow))) } catch { return }
            guard let self, self.syncWakeID == wakeID else { return }
            self.syncWakeTask = nil; self.syncWakeID = nil; self.syncWakeAt = nil
            guard self.syncNetworkAllowed, !self.busy, self.operationLedger.syncKind == nil else { return }
            var next = self.operationLedger
            let now = Date()
            guard let kind = next.takePending(where: { self.syncEligible($0) && self.syncRetry.deadline(for: $0) <= now }) else {
                self.armSyncWake(); return
            }
            self.operationLedger = next
            if kind == .memorySync { await self.syncCloud() }
            else if kind == .vaultSync { await self.syncVaultCloud() }
            else if kind == .privateFiles { await self.syncPrivateFiles() }
            self.armSyncWake()
        }
    }
    func runSync(_ kind: KelvinOperationKind, work: @escaping @MainActor (KelvinOperationLease) async -> KelvinSyncOutcome) async {
        guard syncEligible(kind) else { return }
        guard syncNetworkAllowed, !busy, operationLedger.syncKind == nil else { requestSync(kind); return }
        var next = operationLedger
        guard let flight = next.beginSync(kind) else { requestSync(kind); return }
        operationLedger = next
        cancelSyncWake()
        let worker = Task { @MainActor [weak self] in
            let outcome = await work(flight)
            guard let self else { return }
            self.finishSync(flight, outcome: Task.isCancelled ? .deferred : outcome)
        }
        syncWorker = worker
        await worker.value
    }
    private func finishSync(_ flight: KelvinOperationLease, outcome: KelvinSyncOutcome) {
        var next = operationLedger
        guard next.endSync(flight, outcome: outcome) else { return }
        syncWorker = nil
        if !retired, !sessionExpired {
            syncRetry.finish(flight.kind, outcome: outcome, now: Date())
            if outcome == .retry || outcome == .deferred { next.request(flight.kind) }
            if outcome == .blocked { next.discard(flight.kind) }
        } else { next.clearPending() }
        operationLedger = next; repairCloudSelectionWhenPossible(); armSyncWake()
    }
    func beginSyncCommit(_ flight: KelvinOperationLease) throws -> KelvinOperationLease {
        try requireSyncFlight(flight)
        var next = operationLedger
        guard let lease = next.beginCommit(flight) else { throw KelvinSyncDeferred.foreground }
        operationLedger = next
        return lease
    }
    func requireSyncFlight(_ flight: KelvinOperationLease) throws {
        try requireInteractiveSession()
        guard syncNetworkAllowed, operationLedger.ownsSync(flight) else { throw CancellationError() }
    }
    private func repairCloudSelectionWhenPossible() {
        guard cloudSelectionNeedsReload, !busy, !retired, !sessionExpired,
              UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable else { return }
        Task { @MainActor [weak self] in await self?.repairCloudSelection() }
    }
    func resumeScheduledSync() { repairCloudSelectionWhenPossible(); requestAllSync(); armSyncWake() }
    func suspendScheduledSync(clearBaseline: Bool = false) {
        cancelSyncWake()
        if let kind = operationLedger.syncKind { requestSync(kind) }
        syncWorker?.cancel()
        if clearBaseline { cloudBaseline = nil; vaultCloudKeyInspected = false }
        if operationLedger.syncKind == .memorySync && !session.isLocal { cloudStatus = passOfflineMode ? "Offline · stored on device" : "Not synced" }
        if operationLedger.syncKind == .vaultSync && vaultCloudEnabled { vaultCloudStatus = "Paused" }
        if operationLedger.syncKind == .privateFiles && privateFileSyncEnabled { privateFileSyncStatus = "Paused" }
        cancelSyncWake()
    }
    func pauseSyncForExclusiveOperation() async -> Bool {
        guard !syncPausedForExclusiveOperation, !retired else { return false }
        syncPausedForExclusiveOperation = true
        suspendScheduledSync(clearBaseline: true)
        if let worker = syncWorker { await worker.value }
        return true
    }
    func resumeAfterExclusiveOperation() {
        syncPausedForExclusiveOperation = false
        if !retired { resumeScheduledSync() }
    }
    func reportOperationError(_ error: Error) {
        guard !retired, !Task.isCancelled, !(error is CancellationError) else { return }
        KelvinDiagnostics.operationFailed()
        status = error.localizedDescription
    }
    func cancelScheduledSync() {
        suspendScheduledSync(clearBaseline: true)
        var next = operationLedger; next.clearPending(); if next != operationLedger { operationLedger = next }
    }
    func retireOperations() { guard !retired else { return }; retired = true; lockVaultAccess(); cancelScheduledSync() }
}
