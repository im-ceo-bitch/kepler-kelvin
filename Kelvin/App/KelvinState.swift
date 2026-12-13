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

// Observable compatibility facade; feature implementations are in KelvinState*.swift.
@MainActor final class AppState: ObservableObject {
    @Published var workspaces: [Workspace] = []
    @Published var workspace: UUID?
    @Published var conversations: [ConversationSummary] = []
    @Published var vaultMessages: [Message] = []
    @Published var passConversations: [ConversationSummary] = []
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
    @Published var sessionExpired = false
    @Published var cloudConflict = false
    @Published var vaultCloudEnabled = false
    @Published var vaultCloudStatus = "Vault cloud is not enabled"
    @Published var vaultCloudGeneration = 0
    @Published var vaultFaceIDEnabled = false
    @Published var vaultAuthorized = true
    @Published var vaultRevealOwner: UUID?
    @Published var vaultDocumentGeneration = 0
    @Published var privateFileSyncEnabled = false
    @Published var privateFileSyncStatus = "Not synced"
    @Published var privateFileSyncLast: Date?
    @Published var privateFileSyncCount: Int?
    @Published var privateFileSyncHasKey = false
    var lastPrivateFileAttempt: Date?
    var privateFilePreference: String { "kelvin.icloud.privateFiles." + session.account.id }

    @Published var documentIntelligenceEnabled = false
    @Published var passOfflineMode = false
    var vaultAuthorizationEpoch = UUID()
    var vaultFaceIDKey: String { "kelvin.vault.faceID." + session.account.id }
    @Published var chatResetGeneration = UUID()
    @Published var secureComposerRequest = UUID()
    var secureComposerRequested = false
    var cloudBaseline: (revision: String, snapshot: KelvinCloudSnapshot)?
    var initialRestoreComplete = false
    var markerKey: String { "kelvin.sync." + session.account.id }
    init(session: KelvinSession, dependencies: KelvinStateDependencies = .live) { self.session = session; self.dependencies = dependencies; self.vault = dependencies.makeVault(session.account.id); self.vaultFaceIDEnabled = UserDefaults.standard.bool(forKey: "kelvin.vault.faceID." + session.account.id); self.vaultAuthorized = !self.vaultFaceIDEnabled; self.documentIntelligenceEnabled = UserDefaults.standard.object(forKey: "kelvin.vault.documentAI." + session.account.id) == nil || UserDefaults.standard.bool(forKey: "kelvin.vault.documentAI." + session.account.id); self.passOfflineMode = UserDefaults.standard.bool(forKey: "kelvin.vault.offline." + session.account.id) }
    var activeCount: Int { operationLedger.activeCount }
    let dependencies: KelvinStateDependencies
    @Published private var operationLedger = KelvinOperationLedger()
    var busy: Bool { operationLedger.activeCount != 0 }
    var vaultCloudBusy: Bool { operationLedger.activeKind == .vaultSync || operationLedger.activeKind == .account }
    var privateFileSyncBusy: Bool { operationLedger.activeKind == .privateFiles }
    var loading: Bool { operationLedger.activeKind == .startup }
    private var syncWakeTask: Task<Void, Never>?
    private var syncWakeID: UUID?
    private var retired = false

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
        armSyncWake()
    }
    func requestSync(_ kind: KelvinOperationKind) {
        guard !retired, !session.isLocal, !passOfflineMode, !sessionExpired else { return }
        var next = operationLedger
        next.request(kind)
        operationLedger = next
        armSyncWake()
    }
    private func armSyncWake() {
        guard !retired, !busy, !passOfflineMode, !sessionExpired, operationLedger.hasPending, syncWakeTask == nil,
              UIApplication.shared.applicationState == .active else { return }
        let wakeID = UUID()
        syncWakeID = wakeID
        syncWakeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, self.syncWakeID == wakeID else { return }
            self.syncWakeTask = nil; self.syncWakeID = nil
            guard !self.busy, !self.retired else { return }
            // Keep pending work when the app moves to background or offline.
            guard !self.passOfflineMode, !self.sessionExpired, UIApplication.shared.applicationState == .active else { return }
            var next = self.operationLedger
            guard let kind = next.takePending() else { return }
            self.operationLedger = next
            // Clear the timer before starting I/O: scheduling cannot cancel an in-flight upload.
            if kind == .memorySync { await self.syncCloud() }
            else if kind == .vaultSync { await self.syncVaultCloud() }
            self.armSyncWake()
        }
    }
    func resumeScheduledSync() { armSyncWake() }
    func reportOperationError(_ error: Error) {
        guard !retired, !Task.isCancelled, !(error is CancellationError) else { return }
        KelvinDiagnostics.operationFailed()
        status = error.localizedDescription
    }
    func cancelScheduledSync() {
        syncWakeTask?.cancel(); syncWakeTask = nil; syncWakeID = nil
        var next = operationLedger; next.clearPending(); operationLedger = next
    }
    func retireOperations() { retired = true; cloudBaseline = nil; cancelScheduledSync() }
}
