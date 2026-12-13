import SwiftUI
import UIKit
import Combine
import KelvinPassKit

@main struct KelvinApp: App {
    @AppStorage private var language: String
    @State private var preferredLanguages = Locale.preferredLanguages
    @State private var deviceLocale = Locale.current
    init() {
        KelvinLanguage.prepare()
        _language = AppStorage(wrappedValue: KelvinLanguage.selection(), KelvinLanguage.preferenceKey)
    }
    var body: some Scene {
        WindowGroup {
            let code = KelvinLanguage.resolved(language, preferred: preferredLanguages)
            KelvinIdentityGate()
                .environment(\.locale, Locale(identifier: code))
                .environment(\.kelvinRegionalLocale, KelvinLanguage.regionalLocale(code, device: deviceLocale))
                .environment(\.layoutDirection, KelvinLanguage.descriptor(code).isRightToLeft ? .rightToLeft : .leftToRight)
                .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in preferredLanguages = Locale.preferredLanguages; deviceLocale = Locale.current }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in preferredLanguages = Locale.preferredLanguages; deviceLocale = Locale.current }
        }
    }
}
@MainActor final class AppState: ObservableObject {
    @Published private(set) var workspaces: [Workspace] = []
    @Published private(set) var workspace: UUID?
    @Published private(set) var conversations: [ConversationSummary] = []
    @Published private(set) var vaultMessages: [Message] = []
    @Published private(set) var passConversations: [ConversationSummary] = []
    @Published private(set) var passConversation: UUID?
    @Published private(set) var passNavigationRevision = UUID()
    @Published private(set) var passHistoryRevision = UUID()
    private var passCatalogWorkspace: UUID?
    var passChatAtLimit: Bool { !ConversationPolicy.permits(vaultMessages.count) }
    var passChatTitle: String? { passConversations.first { $0.id == passConversation }?.title }
    private func refreshPassHistory(_ store: MemoryStore, workspace w: UUID) async throws {
        let catalog = try await store.passCatalog(w)
        let changedWorkspace = passCatalogWorkspace != w
        let selected = changedWorkspace ? catalog.filter { !$0.archived && $0.title != "Vault" }.max(by: { $0.lastActivity < $1.lastActivity })?.id : passConversation
        let valid = selected.flatMap { id in catalog.contains(where: { $0.id == id && !$0.archived }) ? id : nil }
        let messages: [Message]
        if let valid { messages = try await store.passTranscript(valid, workspace: w).messages } else { messages = [] }
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        passCatalogWorkspace = w; passConversations = catalog; passConversation = valid; vaultMessages = messages; passHistoryRevision = UUID()
    }
    func findPassChats(_ query: String) async -> [ConversationSummary] {
        guard vaultAuthorized, !sessionExpired, UIApplication.shared.isProtectedDataAvailable, let store, let w = workspace else { return [] }
        let result = (try? await store.passCatalog(w, query: query)) ?? []
        return vaultAuthorized && !sessionExpired && UIApplication.shared.isProtectedDataAvailable && workspace == w ? result : []
    }
    func openPassChat(_ id: UUID) async -> Bool {
        guard !busy, let store, let w = workspace else { return false }
        busy = true; defer { busy = false }
        do {
            try await authorizeVaultAccess(); try requireVaultSession()
            let thread = try await store.passTranscript(id, workspace: w)
            if thread.archived == true { try await store.updatePassConversation(id, workspace: w, archived: false) }
            guard workspace == w, vaultAuthorized, !sessionExpired else { throw KelvinError.denied }
            passConversation = id; try await refreshPassHistory(store, workspace: w); passNavigationRevision = UUID()
            return passConversation == id
        } catch { status = error.localizedDescription; return false }
    }
    func newPassChat() {
        guard !busy else { return }
        passConversation = nil; vaultMessages = []; passNavigationRevision = UUID()
    }
    func editPassChat(_ id: UUID, title: String? = nil, pinned: Bool? = nil, archived: Bool? = nil) async {
        guard !busy, let store, let w = workspace else { return }
        busy = true; defer { busy = false }
        do {
            try await authorizeVaultAccess(); try requireVaultSession()
            if let title { try TrustEngine.rejectSecrets([title], protectedValues: try await vault.protectedValues()) }
            guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
            try await store.updatePassConversation(id, workspace: w, title: title, pinned: pinned, archived: archived)
            if archived == true, passConversation == id { passConversation = nil; vaultMessages = []; passNavigationRevision = UUID() }
            try await refreshPassHistory(store, workspace: w)
        } catch { status = error.localizedDescription }
    }
    func deletePassChat(_ id: UUID) async {
        guard !busy, let store, let w = workspace else { return }
        busy = true; defer { busy = false }
        do {
            try await authorizeVaultAccess(); try requireVaultSession()
            guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
            try await store.deletePassConversation(id, workspace: w)
            if passConversation == id { passConversation = nil; vaultMessages = []; passNavigationRevision = UUID() }
            KelvinMarkdownCache.shared.clear(); try await refreshPassHistory(store, workspace: w)
        } catch { status = error.localizedDescription }
    }
    func findPassCards(_ query: String) async -> [VaultItemSummary] {
        guard vaultAuthorized, !sessionExpired, let w = workspace, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        do { try requireVaultSession(); return LocalVaultSearch.cards(try vault.listItems(workspace: w), query: query) } catch { return [] }
    }
    @Published private(set) var current: Conversation?
    @Published private(set) var historyRevision = UUID()
    private var inheritedSegments: [RelatedContext] = []
    private var inheritedHistory: [Message] { inheritedSegments.flatMap(\.messages) }
    private func setChats(_ store: MemoryStore, workspace w: UUID, preferred: UUID?) async throws {
        let catalog = try await store.catalog(w)
        let selected = preferred.flatMap { id in catalog.contains(where: { $0.id == id }) ? id : nil }
        let transcript: Conversation?
        let inherited: [RelatedContext]
        if let selected { transcript = try await store.transcript(selected, workspace: w); inherited = try await store.continuationSegments(selected, workspace: w, limit: ConversationPolicy.limit) }
        else { transcript = nil; inherited = [] }
        workspace = w; conversations = catalog; current = transcript; inheritedSegments = inherited; conversation = selected; historyRevision = UUID()
        try await refreshPassHistory(store, workspace: w)
    }
    func findChats(_ query: String) async -> [ConversationSummary] {
        guard let store, let w = workspace else { return [] }
        return (try? await store.catalog(w, query: query)) ?? []
    }
    func openChat(_ id: UUID) async {
        guard !busy, let w = workspace, let store else { return }
        busy = true; defer { busy = false }
        do {
            if let legacy = conversations.first(where: { $0.id == id }), legacy.archived && !legacy.localOnly && !cloudConflict && !sessionExpired {
                try await store.updateConversation(id, workspace: w, archived: false)
                scheduleCloudSync()
            }
            try await setChats(store, workspace: w, preferred: id)
        } catch { status = error.localizedDescription }
    }
    var reachedChatLimit: Bool { !ConversationPolicy.permits(messages.count) }
    var chatReadOnly: Bool { current?.localOnly == true || current?.archived == true }
    func continueChat(through: UUID? = nil) async {
        guard !busy, !sessionExpired, !cloudConflict, let w = workspace, let store, let id = conversation else { return }
        busy = true; defer { busy = false }
        do { let new = try await store.continueConversation(id, workspace: w, through: through); conversation = new.id; try await refresh(w) } catch { status = error.localizedDescription }
    }
    func editChat(_ id: UUID, title: String? = nil, pinned: Bool? = nil) async {
        guard !busy, !sessionExpired, !cloudConflict, let w = workspace, let store else { return }
        busy = true; defer { busy = false }
        do {
            if let title { try TrustEngine.rejectSecrets([title], protectedValues: try await vault.protectedValues()) }
            try await store.updateConversation(id, workspace: w, title: title, pinned: pinned)
            try await refresh(w)
        } catch { status = error.localizedDescription }
    }
    func shareChat(_ id: UUID) async throws -> String {
        guard !busy, let w = workspace, let store else { throw KelvinError.denied }
        busy = true; defer { busy = false }
        let c = try await store.transcript(id, workspace: w)
        guard c.localOnly != true else { throw KelvinError.denied }
        let secrets = try await vault.protectedValues()
        // Export text only. Do not export protected turns, attachment metadata or card references.
        let safe = GlobalContextSelection.safeHistory(c.messages).filter { PassCloudPrivacy.permits($0.text, secrets: secrets) }
        return safe.map { ($0.role == .user ? "User: " : "Kelvin: ") + $0.text }.joined(separator: "\n\n")
    }
    @Published private(set) var memories: [MemoryRecord] = []
    @Published private(set) var memoryRevision = UUID()
    @Published private(set) var conversation: UUID?
    @Published var status = ""
    @Published private(set) var busy = false
    private var store: MemoryStore?
    let session: KelvinSession
    private let vault: AppleVault
    @Published private(set) var cloudStatus = "Restoring Kelvin Cloud…"
    @Published private(set) var sessionExpired = false
    @Published private(set) var cloudConflict = false
    @Published private(set) var vaultCloudBusy = false
    @Published private(set) var vaultCloudEnabled = false
    @Published private(set) var vaultCloudStatus = "Vault cloud is not enabled"
    @Published private(set) var vaultCloudGeneration = 0
    @Published private(set) var vaultFaceIDEnabled = false
    @Published private(set) var vaultAuthorized = true
    @Published private(set) var vaultRevealOwner: UUID?
    func claimVaultReveal(_ owner: UUID) { vaultRevealOwner = owner }
    @Published private(set) var vaultDocumentGeneration = 0
    @Published private(set) var privateFileSyncEnabled = false
    @Published private(set) var privateFileSyncBusy = false
    @Published private(set) var privateFileSyncStatus = "Not synced"
    @Published private(set) var privateFileSyncLast: Date?
    @Published private(set) var privateFileSyncCount: Int?
    @Published private(set) var privateFileSyncHasKey = false
    private var lastPrivateFileAttempt: Date?
    private var privateFilePreference: String { "kelvin.icloud.privateFiles." + session.account.id }

    @Published private(set) var documentIntelligenceEnabled = false
    @Published private(set) var passOfflineMode = false
    func setPassOfflineMode(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "kelvin.vault.offline." + session.account.id)
        passOfflineMode = enabled
    }
    func setDocumentIntelligence(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "kelvin.vault.documentAI." + session.account.id)
        documentIntelligenceEnabled = enabled
    }
    private var vaultAuthorizationEpoch = UUID()
    private var vaultFaceIDKey: String { "kelvin.vault.faceID." + session.account.id }
    func lockVaultAccess() { vaultAuthorizationEpoch = UUID(); vaultRevealOwner = nil; vaultAuthorized = !vaultFaceIDEnabled }
    func authorizeVaultAccess() async throws {
        try requireVaultSession()
        guard vaultFaceIDEnabled, !vaultAuthorized else { return }
        let epoch = vaultAuthorizationEpoch
        try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
        try requireVaultSession()
        guard epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        vaultAuthorized = true
    }
    func setVaultFaceID(_ enabled: Bool) async throws {
        guard enabled != vaultFaceIDEnabled else { return }
        let epoch = vaultAuthorizationEpoch
        try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel")); try requireVaultSession()
        guard epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        UserDefaults.standard.set(enabled, forKey: vaultFaceIDKey)
        vaultFaceIDEnabled = enabled; vaultAuthorizationEpoch = UUID(); vaultRevealOwner = nil; vaultAuthorized = true
    }
    @Published private(set) var chatResetGeneration = UUID()
    @Published private(set) var secureComposerRequest = UUID()
    private var secureComposerRequested = false
    func requestSecureComposer() { secureComposerRequested = true; secureComposerRequest = UUID() }
    func consumeSecureComposerRequest() -> Bool { let requested = secureComposerRequested; secureComposerRequested = false; return requested }
    private var vaultSyncTask: Task<Void, Never>?
    private var initialRestoreComplete = false
    private var markerKey: String { "kelvin.sync." + session.account.id }
    init(session: KelvinSession) { self.session = session; self.vault = AppleVault(accountScope: session.account.id); self.vaultFaceIDEnabled = UserDefaults.standard.bool(forKey: "kelvin.vault.faceID." + session.account.id); self.vaultAuthorized = !self.vaultFaceIDEnabled; self.documentIntelligenceEnabled = UserDefaults.standard.object(forKey: "kelvin.vault.documentAI." + session.account.id) == nil || UserDefaults.standard.bool(forKey: "kelvin.vault.documentAI." + session.account.id); self.passOfflineMode = UserDefaults.standard.bool(forKey: "kelvin.vault.offline." + session.account.id) }
    private var marker: KelvinSyncMarker? { UserDefaults.standard.data(forKey: markerKey).flatMap { try? JSONDecoder().decode(KelvinSyncMarker.self, from: $0) } }
    private func saveMarker(_ revision: String, digest: String) throws { UserDefaults.standard.set(try kelvinCanonical(KelvinSyncMarker(revision: revision, digest: digest)), forKey: markerKey) }
    private func savePreferences(_ preferences: KelvinPreferences) throws { UserDefaults.standard.set(try kelvinCanonical(preferences), forKey: "kelvin.preferences." + session.account.id) }
    private func currentSnapshot(_ store: MemoryStore) async -> KelvinCloudSnapshot { KelvinCloudSnapshot(state: await store.cloudState(), preferences: KelvinPreferences.read()) }
    private func loadCloud(_ remote: KelvinRemoteSnapshot, store: MemoryStore) async throws {
        guard let snapshot = remote.snapshot else { throw KelvinError.invalidResponse }
        try await store.restoreCloud(snapshot.state); KelvinMarkdownCache.shared.clear(); snapshot.preferences.apply(); try savePreferences(snapshot.preferences)
        try saveMarker(remote.revision, digest: kelvinDigest(kelvinCanonical(snapshot)))
        initialRestoreComplete = true; await reloadSelection(store)
    }
    private func reloadSelection(_ store: MemoryStore) async {
        workspaces = await store.workspaces(); memoryRevision = UUID(); let previous = workspace; let selected = workspace.flatMap { id in workspaces.first { $0.id == id }?.id } ?? workspaces.first?.id
        guard let selected else { workspace = nil; conversations = []; current = nil; inheritedSegments = []; vaultMessages = []; passConversations = []; passConversation = nil; passCatalogWorkspace = nil; passHistoryRevision = UUID(); memories = []; conversation = nil; historyRevision = UUID(); return }
        do { let records = try await store.records(selected); let preferred: UUID?; if previous != selected { preferred = try await store.catalog(selected).first(where: { !$0.archived })?.id } else { preferred = conversation }; try await setChats(store, workspace: selected, preferred: preferred); memories = records } catch { status = error.localizedDescription }
    }
    func syncCloud() async {
        guard !session.isLocal, !passOfflineMode, let store, !busy, !sessionExpired, !cloudConflict else { return }
        busy = true; defer { busy = false }
        do {
            let local = await currentSnapshot(store); try savePreferences(local.preferences)
            let digest = try kelvinDigest(kelvinCanonical(local)); let baseline = marker
            let remote: KelvinRemoteSnapshot = try await KelvinCloudAPI.request("snapshot", token: session.token, revision: baseline?.revision)
            try Task.checkCancellation()
            if remote.unchanged == true {
                if baseline?.digest != digest {
                    let result: KelvinRevision = try await KelvinCloudAPI.request("snapshot", method: "PUT", token: session.token, data: kelvinCanonical(KelvinCloudAPI.Upload(revision: remote.revision, snapshot: local)))
                    try saveMarker(result.revision, digest: digest)
                }
                initialRestoreComplete = true; cloudStatus = "Synced with Kelvin Cloud"; if workspace == nil { await reloadSelection(store) }; return
            }
            // A failed first import is retried; it never creates an empty remote account silently.
            let importKey = "kelvin.import." + session.account.id
            if UserDefaults.standard.bool(forKey: importKey), baseline == nil {
                if remote.snapshot == nil, local.workspaces.isEmpty, FileManager.default.fileExists(atPath: KelvinAttachments.legacyMemory.path), UserDefaults.standard.string(forKey: "kelvin.legacy.importedBy") == nil {
                    let legacy = try MemoryStore(file: KelvinAttachments.legacyMemory, cipher: AppleVault().memoryCipher(existingStore: true))
                    try await store.restoreCloud(legacy.cloudState()); UserDefaults.standard.set(session.account.id, forKey: "kelvin.legacy.importedBy")
                }
                UserDefaults.standard.removeObject(forKey: importKey)
            }
            if let baseline, remote.revision != baseline.revision, digest != baseline.digest {
                // A lost HTTP response can leave the same snapshot on the server. Acknowledge it without overwriting.
                if let snapshot = remote.snapshot, try kelvinDigest(kelvinCanonical(snapshot)) == digest { try saveMarker(remote.revision, digest: digest) }
                else { cloudConflict = true; cloudStatus = "Sync conflict — local data preserved"; return }
            } else if remote.snapshot != nil && (baseline == nil || remote.revision != baseline?.revision) {
                if baseline == nil && (!local.workspaces.isEmpty || !local.conversations.isEmpty || !local.records.isEmpty) { cloudConflict = true; cloudStatus = "Sync conflict — local data preserved"; return }
                try await loadCloud(remote, store: store)
            } else if remote.snapshot == nil || baseline?.digest != digest {
                if remote.snapshot == nil && baseline != nil && baseline?.revision != "0" { cloudConflict = true; cloudStatus = "Cloud snapshot missing — local data preserved"; return }
                if await store.workspaces().isEmpty { _ = try await store.createWorkspace("Personal") }
                let outgoing = await currentSnapshot(store); let outgoingDigest = try kelvinDigest(kelvinCanonical(outgoing))
                let result: KelvinRevision = try await KelvinCloudAPI.request("snapshot", method: "PUT", token: session.token, data: kelvinCanonical(KelvinCloudAPI.Upload(revision: remote.revision, snapshot: outgoing)))
                try saveMarker(result.revision, digest: outgoingDigest); try savePreferences(outgoing.preferences)
            }
            initialRestoreComplete = true; cloudStatus = "Synced with Kelvin Cloud"; if workspace == nil { await reloadSelection(store) }
        } catch let e as KelvinCloudError where e.status == 401 { sessionExpired = true; cloudStatus = "Session revoked" }
        catch let e as KelvinCloudError where e.status == 409 { cloudConflict = true; cloudStatus = "Sync conflict — local data preserved" }
        catch is CancellationError {} catch { cloudStatus = "Not synced: " + error.localizedDescription; if marker != nil { initialRestoreComplete = true; await reloadSelection(store) } }
    }
    // Explicit choice only: automatic sync never overwrites competing edits.
    func resolveCloud(useRemote: Bool) async {
        guard let store, !busy, cloudConflict else { return }; busy = true; defer { busy = false }
        do { let remote: KelvinRemoteSnapshot = try await KelvinCloudAPI.request("snapshot", token: session.token)
            if useRemote { try await loadCloud(remote, store: store) }
            else { if let remoteState = remote.snapshot?.state { try await store.mergeRemoteDeletions(remoteState); KelvinMarkdownCache.shared.clear() }; let snapshot = await currentSnapshot(store); let result: KelvinRevision = try await KelvinCloudAPI.request("snapshot", method: "PUT", token: session.token, data: kelvinCanonical(KelvinCloudAPI.Upload(revision: remote.revision, snapshot: snapshot))); try saveMarker(result.revision, digest: kelvinDigest(kelvinCanonical(snapshot))) }
            cloudConflict = false; initialRestoreComplete = true; cloudStatus = "Synced with Kelvin Cloud"; await reloadSelection(store)
        } catch { cloudStatus = "Not synced: " + error.localizedDescription }
    }
    // File selection and review are local. Only explicitly approved text is committed and synced.
    func previewChatGPTExport(_ url: URL, in context: UUID) async throws -> ChatGPTImportPlan {
        guard !busy, initialRestoreComplete, !sessionExpired, !cloudConflict, workspaces.contains(where: { $0.id == context }) else { throw KelvinError.denied }
        busy = true; defer { busy = false }
        let secrets = try await vault.protectedValues()
        return try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size <= ChatGPTExportImport.maximumBytes else { throw KelvinError.budgetExceeded }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count == size else { throw KelvinError.invalidInput }
            return try ChatGPTExportImport.parse(data, workspace: context, protectedValues: secrets)
        }.value
    }
    func commitChatGPTImport(_ chats: [Conversation], in context: UUID) async throws -> Int {
        guard !busy, initialRestoreComplete, !sessionExpired, !cloudConflict, let store, workspaces.contains(where: { $0.id == context }) else { throw KelvinError.denied }
        busy = true; defer { busy = false }
        let secrets = try await vault.protectedValues()
        let count = try await store.importChatGPT(chats, workspace: context, protectedValues: secrets)
        if workspace == context { try await refresh(context) }
        else { memoryRevision = UUID(); scheduleCloudSync() }
        return count
    }
    // Explicit, bounded model pass over imported text. No implicit full-account upload.
    func analyzeImportedChats(_ ids: [UUID], in context: UUID) async throws -> Int {
        guard !busy, initialRestoreComplete, !sessionExpired, !cloudConflict, workspace == context, let store,
              KelvinPreferences.read().useMemory, let model = PassSIWCAccount.shared.status().confirmedModel else { throw KelvinError.denied }
        busy = true; defer { busy = false; scheduleCloudSync() }
        let secrets = try await vault.protectedValues()
        let permits: @Sendable (String) -> Bool = { value in
            PassCloudPrivacy.permits(value, secrets: secrets, maxBytes: InfiniteContextBudget.defaultBytes) && ChatGPTExportImport.permits(value, protectedValues: secrets)
        }
        var candidates: [(UUID, Message)] = []
        for id in ids {
            try Task.checkCancellation()
            guard let chat = try? await store.transcript(id, workspace: context), chat.localOnly != true else { continue }
            for message in GlobalContextSelection.safeHistory(chat.messages) where message.role == .user && message.text.utf8.count <= 2500 && permits(message.text) {
                candidates.append((id, message))
            }
        }
        candidates.sort { $0.1.date > $1.1.date }
        var completed = 0
        for (id, user) in candidates.prefix(6) {
            try Task.checkCancellation()
            let existing = try await store.records(context)
            if existing.contains(where: { $0.sourceMessageID == user.id }) { continue }
            let facts = GlobalContextSelection.memory(query: user.text, records: existing, workspace: context, permits: permits)
            let plan = ContextPlan(prompt: "", memory: facts, history: [], related: [])
            guard let request = try MemoryIntelligence.extractionRequest(user: user, plan: plan), permits(request.prompt) else { continue }
            let answer = try await directReply(request.prompt, model: model, workspace: context, requestID: UUID())
            let suggestions = try MemoryIntelligence.proposals(answer, request: request, user: user, conversation: id, workspace: context, permits: permits)
            try Task.checkCancellation(); guard workspace == context, !sessionExpired else { throw KelvinError.denied }
            try await store.addMemorySuggestions(suggestions, workspace: context)
            completed += 1
            memoryRevision = UUID()
        }
        return completed
    }
    func addAttachment(_ url: URL) async {
        guard !busy, let store, let w = workspace, initialRestoreComplete, !chatReadOnly, !reachedChatLimit else { return }
        busy = true; defer { busy = false }
        do { let account = session.account.id; let item = try await Task.detached(priority: .userInitiated) { try KelvinAttachments.importFile(url, account: account) }.value
            let id: UUID; if let conversation { id = conversation } else { let c = try await store.createConversation(workspace: w, title: String(item.name.prefix(80))); id = c.id; conversation = id }
            try await store.appendAttachment(item, conversation: id, workspace: w); try await refresh(w)
        } catch { status = error.localizedDescription }
    }
    private var scheduledSync: Task<Void, Never>?
    // Block background sync and mutations for the duration of account management.
    // Keep unsynced encrypted data on ordinary logout; never silently discard it.
    func manageAccount(identity: KelvinIdentity, delete: Bool) async {
        guard !busy, !vaultCloudBusy, !loading, !identity.working else { return }
        busy = true; vaultCloudBusy = true
        scheduledSync?.cancel(); vaultSyncTask?.cancel()
        scheduledSync = nil; vaultSyncTask = nil
        defer { busy = false; vaultCloudBusy = false }
        let completed: Bool
        if delete { completed = await identity.deleteCloudAccount() }
        else { completed = await identity.logout() }
        if completed {
            if delete { UserDefaults.standard.removeObject(forKey: transferHistoryKey) }
            vaultAuthorizationEpoch = UUID(); vaultRevealOwner = nil; vaultAuthorized = false
            store = nil; initialRestoreComplete = false
            KelvinMarkdownCache.shared.clear()
        }
    }
    func scheduleCloudSync() {
        guard !session.isLocal else { return }
        scheduledSync?.cancel()
        scheduledSync = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2)); guard !Task.isCancelled, let self else { return }; await self.syncCloud()
        }
    }
    private var loading = false
    var activeCount: Int { busy ? 1 : 0 }
    var messages: [Message] { current?.messages ?? [] }
    func start() async {
        guard store == nil, !loading else { return }; loading = true; defer { loading = false }
        do {
            let vault = self.vault; let account = session.account.id
            let loaded = try await Task.detached(priority: .userInitiated) {
                let file = KelvinAttachments.accountFolder(account).appendingPathComponent("memory-v1.enc")
                let cipher = try vault.memoryCipher(existingStore: FileManager.default.fileExists(atPath: file.path))
                return try MemoryStore(file: file, cipher: cipher)
            }.value
            store = loaded
            privateFileSyncHasKey = (try? vault.privateFileSyncKey()) != nil
            privateFileSyncEnabled = UserDefaults.standard.bool(forKey: privateFilePreference) && privateFileSyncHasKey
            if privateFileSyncEnabled { privateFileSyncStatus = "Ready to sync" }
            privateFileSyncLast = UserDefaults.standard.object(forKey: "kelvin.icloud.privateFiles.last." + session.account.id) as? Date

            if session.isLocal {
                if await loaded.workspaces().isEmpty { _ = try await loaded.createWorkspace("Personal") }
                initialRestoreComplete = true; cloudStatus = "Stored on this device"
                await reloadSelection(loaded)
            } else {
                await reloadSelection(loaded)
                if workspace == nil { await syncCloud(); await refreshVaultCloud() }
                else { initialRestoreComplete = marker != nil; Task { @MainActor [weak self] in await self?.syncCloud(); await self?.refreshVaultCloud() } }
            }
        } catch { status = KelvinLanguage.text("Unable to open local memory") + ": " + error.localizedDescription }
    }
    func select(_ id: UUID) async {
        guard !busy, !sessionExpired, let store else { return }
        busy = true; defer { busy = false }
        do { let records = try await store.records(id); let preferred = try await store.catalog(id).first(where: { !$0.archived })?.id; try await setChats(store, workspace: id, preferred: preferred); memories = records } catch { status = error.localizedDescription }
    }
    private func refresh(_ id: UUID) async throws {
        guard let store else { throw KelvinError.denied }; let records = try await store.records(id)
        guard workspace == id else { throw KelvinError.wrongWorkspace }; try await setChats(store, workspace: id, preferred: conversation); memories = records; memoryRevision = UUID(); scheduleCloudSync()
    }
    func addWorkspace(_ name: String) async {
        guard !busy, initialRestoreComplete, !cloudConflict, !sessionExpired, let store else { return }
        busy = true; defer { busy = false }
        do { _ = try await store.createWorkspace(name); workspaces = await store.workspaces(); memoryRevision = UUID(); scheduleCloudSync() } catch { status = error.localizedDescription }
    }
    func newChat() { if !busy { conversation = nil; current = nil; inheritedSegments = []; chatResetGeneration = UUID() } }
    func deleteChat(_ id: UUID, forgetContext: Bool = false) async {
        guard !busy, !sessionExpired, !cloudConflict, let w = workspace, let store else { return }
        busy = true; defer { busy = false }
        do { try await store.deleteConversation(id, workspace: w, forgetContext: forgetContext); KelvinMarkdownCache.shared.clear(); if conversation == id { conversation = nil }; try await refresh(w) } catch { status = error.localizedDescription }
    }
    // Settings can read a context without selecting it or changing the current chat.
    func memoryRecords(in context: UUID) async throws -> [MemoryRecord] {
        guard initialRestoreComplete, !sessionExpired, let store, workspaces.contains(where: { $0.id == context }) else { throw KelvinError.denied }
        return try await store.records(context)
    }
    func memoryEvidence(_ record: MemoryRecord, in context: UUID) async -> String? {
        guard initialRestoreComplete, !sessionExpired, record.workspaceID == context, let store,
              let source = record.sourceConversationIDs?.first, let message = record.sourceMessageID,
              let chat = try? await store.transcript(source, workspace: context),
              let turn = chat.messages.first(where: { $0.id == message && $0.role == .user && GlobalContextSelection.safeTurn($0) }) else { return nil }
        return turn.text
    }
    func saveMemory(in context: UUID, original: MemoryRecord?, category: MemoryCategory, text: String, share: Bool) async throws {
        guard !busy, initialRestoreComplete, !sessionExpired, !cloudConflict, let store, workspaces.contains(where: { $0.id == context }) else { throw KelvinError.denied }
        busy = true; defer { busy = false }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try TrustEngine.rejectSecrets([clean], protectedValues: try await vault.protectedValues())
        guard !sessionExpired, initialRestoreComplete else { throw KelvinError.denied }
        if let original {
            guard original.workspaceID == context, try await store.records(context).first(where: { $0.id == original.id }) == original else { throw KelvinError.invalidInput }
            if original.source == "model-suggestion" && !original.confirmed {
                try await store.approveMemorySuggestion(original, workspace: context, text: clean, share: share)
            } else {
                try await store.edit(original.id, workspace: context, text: clean, confirmed: true, share: share)
            }
        } else {
            try await store.add(MemoryRecord(workspaceID: context, category: category, text: clean, shareWithModels: share), workspace: context)
        }
        if workspace == context { try await refresh(context) }
        else { memoryRevision = UUID(); scheduleCloudSync() }
    }
    func deleteMemory(_ original: MemoryRecord, in context: UUID) async throws {
        guard !busy, initialRestoreComplete, !sessionExpired, !cloudConflict, let store, original.workspaceID == context else { throw KelvinError.denied }
        busy = true; defer { busy = false }
        guard try await store.records(context).first(where: { $0.id == original.id }) == original else { throw KelvinError.invalidInput }
        try await store.delete(original.id, workspace: context)
        if workspace == context { try await refresh(context) }
        else { memoryRevision = UUID(); scheduleCloudSync() }
    }
    func reply(_ text: String, model: String, useMemory: Bool, useRelatedHistory: Bool = false, retryOf: UUID? = nil, webSearch: Bool = false, onEvent: (@Sendable (PassResponseEvent) -> Void)? = nil, onContext: (@MainActor () -> Void)? = nil, onSaved: (@MainActor () -> Void)? = nil) async throws {
        guard !busy, let w = workspace, let store else { throw KelvinError.busy }
        guard !chatReadOnly else { throw KelvinError.denied }; guard ConversationPolicy.permits(messages.count, adding: retryOf == nil ? 2 : 1) else { throw KelvinError.conversationLimit }
        busy = true; defer { busy = false; scheduleCloudSync() }
        let secrets = try await vault.protectedValues()
        guard PassCloudPrivacy.permits(text, secrets: secrets) else { throw KelvinError.denied }
        let originalUser: Message?
        var originalHistory = messages
        if let retryOf {
            guard let index = messages.firstIndex(where: { $0.id == retryOf && $0.role == .assistant }), (messages[index].vaultCardIDs ?? []).isEmpty else { throw KelvinError.denied }
            let target = messages[index]
            let userIndex = target.replyToID.flatMap { id in messages.firstIndex(where: { $0.id == id && $0.role == .user }) } ?? messages[..<index].lastIndex(where: { $0.role == .user })
            guard let userIndex, GlobalContextSelection.safeHistory(messages).contains(messages[userIndex]), GlobalContextSelection.safeHistory(messages).contains(target), messages[userIndex].text == text, (messages[userIndex].protectedAttachmentCount ?? 0) == 0, (messages[userIndex].attachments ?? []).isEmpty else { throw KelvinError.denied }
            originalUser = messages[userIndex]; originalHistory = Array(messages[..<userIndex])
        } else { originalUser = nil }
        // Working dialogue is part of every normal chat request, including web retries.
        // Optional account-wide memory remains excluded from explicit web requests.
        let history = projectedVaultDialogue(inheritedHistory, secrets: secrets, workspace: w) + projectedVaultDialogue(originalHistory, secrets: secrets, workspace: w)
        if !history.isEmpty || (!webSearch && (useMemory || useRelatedHistory)) { onContext?() }
        let contextBytes = InfiniteContextBudget.bytes(verifiedContextTokens: PassSIWCAccount.shared.contextTokens(for: model))
        let permits: @Sendable (String) -> Bool = { value in
            PassCloudPrivacy.permits(value, secrets: secrets, maxBytes: contextBytes) && (try? TrustEngine.rejectSecrets([value], protectedValues: secrets)) != nil
        }
        var plan = try await store.globalContext(workspace: w, current: conversation, query: text, history: history, useMemory: useMemory && !webSearch, useRelated: useRelatedHistory && !webSearch, before: originalUser?.date, language: KelvinLanguage.code, byteBudget: contextBytes, permits: permits)
        // Only the model may decide whether account-wide candidates are useful. If it fails,
        // keep working dialogue, not the lexical shortlist as a fallback answer context.
        if !webSearch, !plan.memory.isEmpty || !plan.related.isEmpty {
            var selectedFacts: [MemoryRecord] = []; var selectedExchanges: [RelatedContext] = []
            let originalSafeIDs = Set(GlobalContextSelection.safeHistory(inheritedHistory + originalHistory).map(\.id))
            let rankingPlan = ContextPlan(prompt: "", memory: plan.memory, history: plan.history.filter { originalSafeIDs.contains($0.id) }, related: plan.related)
            if let ranking = try? MemoryIntelligence.rankRequest(query: text, plan: rankingPlan, byteBudget: min(24_576, contextBytes)), permits(ranking.prompt) {
                do {
                    let answer = try await directReply(ranking.prompt, model: model, workspace: w, requestID: UUID())
                    (selectedFacts, selectedExchanges) = try MemoryIntelligence.ranked(answer, request: ranking)
                } catch { try Task.checkCancellation() }
            }
            plan = try InfiniteContext.plan(input: text, history: history, memory: selectedFacts, related: selectedExchanges, language: KelvinLanguage.code, byteBudget: contextBytes, permits: permits)
        }
        let selected = plan.memory
        let included = plan.history
        let prompt = plan.prompt
        try TrustEngine.rejectSecrets([prompt], protectedValues: secrets)
        try Task.checkCancellation()
        let capture = PassResponseCapture()
        onEvent?(.thinking)
        let answer = try await directReply(prompt, model: model, workspace: w, requestID: UUID(), webSearch: webSearch, onEvent: { event in
            capture.receive(event)
            if case .text(let partial) = event, (try? TrustEngine.rejectSecrets([partial], protectedValues: secrets)) == nil { return }
            onEvent?(event)
        })
        let info = capture.snapshot()
        if webSearch && !info.searched && info.citations.isEmpty { throw KelvinError.invalidResponse }
        var result = Message(role: .assistant, text: answer)
        if let actual = info.model, actual.range(of: "^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$", options: .regularExpression) != nil, (try? TrustEngine.rejectSecrets([actual], protectedValues: secrets)) != nil { result.responseModel = actual }
        var sources = info.citations.compactMap { citation -> AnswerSource? in
            guard citation.title.utf8.count <= 1000, (try? TrustEngine.rejectSecrets([citation.title, citation.url], protectedValues: secrets)) != nil else { return nil }
            return AnswerSource(kind: "web", title: citation.title, url: citation.url)
        }
        // Context supplied to the model, not a claim that it cited every record.
        sources += selected.prefix(20).map { AnswerSource(kind: "memory", title: $0.category.rawValue, recordID: $0.id) }
        let includedIDs = Set(included.map(\.id))
        if let parent = conversation, originalHistory.contains(where: { includedIDs.contains($0.id) }) { sources.append(AnswerSource(kind: "chat", title: "Conversation context", recordID: parent)) }
        for segment in inheritedSegments where segment.messages.contains(where: { includedIDs.contains($0.id) }) { sources.append(AnswerSource(kind: "chat", title: "Conversation context", recordID: segment.conversationID)) }
        var relatedIDs = Set<UUID>()
        sources += plan.related.compactMap { group in relatedIDs.insert(group.conversationID).inserted ? AnswerSource(kind: "chat", title: "Conversation context", recordID: group.conversationID) : nil }
        result.answerSources = sources.isEmpty ? nil : Array(sources.prefix(64))
        try Task.checkCancellation(); guard workspace == w else { throw KelvinError.wrongWorkspace }
        if let originalUser {
            guard let id = conversation else { throw KelvinError.missingRecord }
            result.replyToID = originalUser.id; result.alternativeOfID = retryOf
            try await store.appendAlternative(result, conversation: id, workspace: w)
            do { try await refresh(w) } catch {
                status = "Conversation saved; refresh unavailable"
                scheduleCloudSync()
            }
        } else {
            let user = Message(role: .user, text: text); result.replyToID = user.id
            try await persistVaultExchange(user, result, workspace: w, privateChat: false)
            onSaved?()
            // A saved answer remains valid even if optional extraction fails. Never learn from assistant output.
            if !webSearch, useMemory, KelvinPreferences.read().suggestMemory == true, let chat = self.conversation {
                do {
                    try Task.checkCancellation()
                    let safeIDs = Set(GlobalContextSelection.safeHistory(inheritedHistory + originalHistory).map(\.id))
                    let extractionPlan = ContextPlan(prompt: "", memory: plan.memory, history: plan.history.filter { safeIDs.contains($0.id) }, related: plan.related)
                    if let extraction = try MemoryIntelligence.extractionRequest(user: user, plan: extractionPlan), permits(extraction.prompt) {
                        let reply = try await directReply(extraction.prompt, model: model, workspace: w, requestID: UUID())
                        let proposals = try MemoryIntelligence.proposals(reply, request: extraction, user: user, conversation: chat, workspace: w, permits: permits)
                        try Task.checkCancellation()
                        guard workspace == w, !sessionExpired else { return }
                        try await store.addMemorySuggestions(proposals, workspace: w)
                        if !proposals.isEmpty { try await refresh(w) }
                    }
                } catch { /* An optional memory operation must not invalidate a committed answer. */ }
            }
        }
    }
    func vaultChatReply(_ text: String, model: String, workspace w: UUID, requestID: UUID, onEvent: (@Sendable (PassResponseEvent) -> Void)? = nil) async throws -> String {
        guard KelvinPrivateDocumentIntent.route(text) == nil, !busy, workspace == w else { throw KelvinError.denied }
        busy = true; defer { busy = false }
        guard PassCloudPrivacy.permits(text, secrets: try await vault.protectedValues()) else { throw KelvinError.denied }
        let secrets = try await vault.protectedValues()
        return try await directReply(text, model: model, workspace: w, requestID: requestID, onEvent: { event in
            if case .text(let partial) = event, (try? TrustEngine.rejectSecrets([partial], protectedValues: secrets)) == nil { return }
            onEvent?(event)
        })
    }
    private func directReply(_ text: String, model: String, workspace w: UUID, requestID: UUID, webSearch: Bool = false, onEvent: (@Sendable (PassResponseEvent) -> Void)? = nil) async throws -> String {
        guard workspace == w, PassChatGPTStatus.validModel(model), text.utf8.count <= InfiniteContextBudget.transportBytes else { throw KelvinError.denied }
        try TrustEngine.rejectSecrets([text], protectedValues: try await vault.protectedValues())
        try requireVaultSession(); guard workspace == w, !sessionExpired else { throw KelvinError.denied }
        let account = PassSIWCAccount.shared
        do {
            if account.status().confirmedModel != model { let verified = try await account.verify(preferred: model); guard verified == model else { throw PassChatGPTError(code: "MODEL_UNAVAILABLE") } }
            try requireVaultSession(); guard workspace == w, !sessionExpired else { throw KelvinError.denied }
            let result = try await account.ask(model: model, prompt: text, operation: requestID, webSearch: webSearch, onEvent: onEvent)
            try Task.checkCancellation(); guard workspace == w, result.operation == requestID.uuidString.lowercased(), result.confirmedModel == model, let reply = result.reply, !reply.isEmpty else { throw KelvinError.invalidResponse }
            try TrustEngine.rejectSecrets([reply], protectedValues: try await vault.protectedValues()); return reply
        } catch let error as PassChatGPTError { throw KelvinDirectSIWCFailure(error: error) }
    }
    // Legacy ordinary-chat history is filtered without ever resolving Vault records.
    private func projectedVaultDialogue(_ history: [Message], secrets: [String], workspace w: UUID) -> [Message] {
        guard workspace == w else { return [] }
        return VaultDialogueContext.project(history, receipt: { _ in nil }, permits: { PassCloudPrivacy.permits($0, secrets: secrets, maxBytes: InfiniteContextBudget.defaultBytes) })
    }
    func vaultRoute(_ query: String, model: String, privateChat: Bool = false) async throws -> VaultChatRoute {
        guard !busy, workspace != nil else { throw KelvinError.busy }
        return VaultChatRoute(action: LocalVaultIntelligence.route(query))
    }

    private func persistVaultExchange(_ user: Message, _ assistant: Message, workspace w: UUID, privateChat: Bool, preferredTitle: String? = nil) async throws {
        guard workspace == w, let store else { throw KelvinError.wrongWorkspace }
        var linked = assistant; linked.replyToID = user.id
        let id = try await store.appendVaultExchange(user: user, assistant: linked, conversation: privateChat ? passConversation : conversation, workspace: w, privateChat: privateChat, separatePrivateThread: privateChat, preferredTitle: preferredTitle)
        if privateChat, workspace == w { passConversation = id }
        // A committed exchange must never be retried just because a view refresh fails.
        if !privateChat, workspace == w { conversation = id }
        do {
            if privateChat { try await refreshPassHistory(store, workspace: w) } else { try await refresh(w) }
        } catch {
            if privateChat, workspace == w { vaultMessages = (try? await store.passTranscript(id, workspace: w).messages) ?? (vaultMessages + [user, linked]) }
            status = "Conversation saved; refresh unavailable"; if !privateChat { scheduleCloudSync() }
        }
    }
    func saveVaultCard(workspace w: UUID, metadata: VaultCardMetadata, fields: [VaultSecretField], description: String, privateChat: Bool = false) async throws -> VaultItemSummary {
        guard privateChat || (!chatReadOnly && !reachedChatLimit) else { throw KelvinError.conversationLimit }
        guard !busy, workspace == w else { throw KelvinError.busy }
        busy = true; defer { busy = false }
        guard let kind = metadata.kind.flatMap(VaultItem.Kind.init(rawValue:)) else { throw KelvinError.invalidResponse }
        var item = try VaultItem(workspace: w, title: metadata.title, service: metadata.service, project: metadata.project, fields: fields, classifiedKind: kind)
        item.purpose = metadata.purpose
        let known = try await vault.protectedValues() + item.protectedValues
        let message = description.isEmpty ? KelvinLanguage.text("Protected attachment") : description
        let category = KelvinLanguage.text(kind == .password ? "Passwords" : kind == .apiKey ? "Access keys" : "Secure notes")
        let reply = privateChat ? KelvinLanguage.format("Saved on this device in %@.", category) : KelvinLanguage.format("Saved in Vault: %@.", metadata.title)
        try TrustEngine.rejectSecrets([metadata.title, metadata.service, metadata.project, metadata.purpose ?? "", message, reply] + fields.map(\.label), protectedValues: known)
        _ = try VaultCloudSnapshot(items: [item], deleted: []).validated()
        try await authorizeVaultAccess(); try Task.checkCancellation()
        guard workspace == w, !vaultCloudBusy else { throw KelvinError.denied }
        try vault.addItem(item)
        var receipt = Message(role: .assistant, text: reply, vaultCardIDs: [item.id])
        receipt.passOperation = .savedCard
        do { try await persistVaultExchange(Message(role: .user, text: message, protectedAttachmentCount: fields.count), receipt, workspace: w, privateChat: true, preferredTitle: metadata.title) }
        catch { try? vault.discardUncommittedItem(item.id, workspace: w); throw error }
        scheduleVaultSync(); return item.summary
    }
    func vaultCardSummary(_ id: UUID, workspace w: UUID) -> VaultItemSummary? {
        guard workspace == w, vaultAuthorized, UIApplication.shared.isProtectedDataAvailable, KelvinSessionStore.read() == session else { return nil }
        return try? vault.summary(id, workspace: w)
    }
    func revealVaultField(_ item: UUID, field: UUID, workspace w: UUID) async throws -> String {
        // The app entry gate authenticates the active session; no repeat prompt for a card.
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        guard workspace == w, vaultAuthorized, UIApplication.shared.applicationState == .active else { throw KelvinError.denied }
        return try vault.revealField(item, field: field, workspace: w)
    }
    func searchVaultCards(_ query: String, workspace w: UUID, model: String?, privateChat: Bool = false, persist: Bool = true) async throws -> [VaultItemSummary] {
        guard !busy, workspace == w else { throw KelvinError.denied }
        busy = true; defer { busy = false }
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        let items = try vault.listItems(workspace: w)
        let result: [VaultItemSummary] = LocalVaultSearch.cards(items, query: query)
        if persist {
            let reply = result.isEmpty ? KelvinLanguage.text("No matching records.") : KelvinLanguage.format("Matching records: %lld. Choose the relevant card.", Int64(result.count))
            let cardIDs: [UUID]? = result.isEmpty ? nil : result.map { $0.id }
            let user = Message(role: .user, text: query)
            let assistant = Message(role: .assistant, text: reply, vaultCardIDs: cardIDs)
            try await persistVaultExchange(user, assistant, workspace: w, privateChat: true)
        }
        return result
    }
    func correctVaultCard(_ query: String, model: String, privateChat: Bool = false) async throws {
        guard !busy, let w = workspace else { throw KelvinError.busy }
        // Do not infer a destructive metadata edit from ambiguous language. The explicit
        // Vault editor presents the actual record and requires a Save action.
        try await authorizeVaultAccess()
        try await persistVaultExchange(Message(role: .user, text: query), Message(role: .assistant, text: KelvinLanguage.text("Open the relevant Vault card and choose Edit.")), workspace: w, privateChat: true)
    }
    func editVaultMetadata(_ item: UUID, workspace w: UUID, title: String, service: String, project: String, purpose: String) async throws {
        guard !busy, !vaultCloudBusy, workspace == w else { throw KelvinError.denied }
        busy = true; defer { busy = false }
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        try TrustEngine.rejectSecrets([title, service, project, purpose], protectedValues: try await vault.protectedValues())
        _ = try vault.updateMetadata(item, workspace: w, title: title, service: service, project: project, purpose: purpose)
        scheduleVaultSync()
    }
    func classifyVaultCard(description: String, hint: String, labels: [String], stagedValues: [String], workspace w: UUID, model: String?, privateChat: Bool = false) async throws -> VaultCardMetadata {
        guard !busy, workspace == w, !labels.isEmpty else { throw KelvinError.denied }
        let secrets = try await vault.protectedValues() + stagedValues
        let name = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let service = KelvinDiscussionTitle.service(name) ?? KelvinDiscussionTitle.service(hint)
        var result = VaultCardMetadata()
        result.kind = labels.allSatisfy { $0 == "Password" } ? VaultItem.Kind.password.rawValue : VaultItem.Kind.apiKey.rawValue
        result.fieldLabels = labels
        result.purpose = KelvinLanguage.text("Private entry")
        result.service = service ?? ""
        result.title = (!name.isEmpty && name.utf8.count <= 160 && (try? TrustEngine.rejectSecrets([name], protectedValues: secrets)) != nil) ? name : KelvinLanguage.text("Protected entry")
        if let service {
            let descriptor = KelvinDiscussionTitle.accountDescriptor(name, service: service)
            let label = descriptor.isEmpty ? KelvinLanguage.text(result.kind == VaultItem.Kind.password.rawValue ? "Password" : "Access keys") : descriptor
            let candidate = service + " — " + label
            if (try? TrustEngine.rejectSecrets([candidate], protectedValues: secrets)) != nil { result.title = candidate }
        }
        try VaultAIContract.validate(result, slotCount: labels.count)
        return result
    }

    func appendVaultClarification(_ description: String, question: String, count: Int, stagedValues: [String], workspace w: UUID, privateChat: Bool = false) async throws {
        guard privateChat || (!chatReadOnly && !reachedChatLimit) else { throw KelvinError.conversationLimit }
        guard !busy, workspace == w else { throw KelvinError.busy }; busy = true; defer { busy = false }
        let secrets = try await vault.protectedValues() + stagedValues
        let text = description.isEmpty ? KelvinLanguage.text("Protected attachment") : description
        try TrustEngine.rejectSecrets([text, question], protectedValues: secrets)
        try await persistVaultExchange(Message(role: .user, text: text, protectedAttachmentCount: count), Message(role: .assistant, text: question), workspace: w, privateChat: true)
    }
    func appendPrivateChat(_ text: String, answer: String, workspace w: UUID, info: PassResponseInfo? = nil) async throws {
        guard !busy, workspace == w else { throw KelvinError.busy }; busy = true; defer { busy = false }
        let user = Message(role: .user, text: text); var assistant = Message(role: .assistant, text: answer)
        assistant.replyToID = user.id
        let secrets = try await vault.protectedValues()
        if let model = info?.model, model.range(of: "^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$", options: .regularExpression) != nil, (try? TrustEngine.rejectSecrets([model], protectedValues: secrets)) != nil { assistant.responseModel = model }
        let sources = (info?.citations ?? []).compactMap { source -> AnswerSource? in
            guard source.title.utf8.count <= 1000, (try? TrustEngine.rejectSecrets([source.title, source.url], protectedValues: secrets)) != nil else { return nil }
            return AnswerSource(kind: "web", title: source.title, url: source.url)
        }
        assistant.answerSources = sources.isEmpty ? nil : sources
        try await persistVaultExchange(user, assistant, workspace: w, privateChat: true)
    }
    func answerTextForExport(_ message: Message, plainText: String) async throws -> String {
        guard message.role == .assistant, !plainText.isEmpty else { throw KelvinError.denied }
        try TrustEngine.rejectSecrets([plainText], protectedValues: try await vault.protectedValues())
        return plainText
    }
    func setAnswerState(_ id: UUID, feedback: Int? = nil, checklistKey: String? = nil, checked: Bool = false) async {
        guard !busy, !sessionExpired, !cloudConflict, let w = workspace, let store else { return }
        busy = true; defer { busy = false }
        do { try await store.updateAnswer(id, workspace: w, feedback: feedback, checklistKey: checklistKey, checked: checked); try await refresh(w) }
        catch { status = error.localizedDescription }
    }
    func retryInput(for answer: Message) -> String? {
        guard !chatReadOnly, answer.role == .assistant, GlobalContextSelection.safeHistory(messages).contains(answer), let index = messages.firstIndex(where: { $0.id == answer.id }) else { return nil }
        let user = answer.replyToID.flatMap { id in messages.first(where: { $0.id == id && $0.role == .user }) } ?? messages[..<index].last(where: { $0.role == .user })
        guard let user, !user.text.isEmpty, (user.protectedAttachmentCount ?? 0) == 0, (user.attachments ?? []).isEmpty else { return nil }
        return user.text
    }
    func listVaultItems(workspace w:UUID) async throws -> [VaultItemSummary] { try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; return try vault.listItems(workspace:w) }
    func addVaultItem(workspace w:UUID, kind:VaultItem.Kind,title:String,username:String,secret:String) async throws {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; guard !vaultCloudBusy else { throw KelvinError.denied }; try vault.addItem(VaultItem(workspace:w,kind:kind,title:title,username:username,secret:secret)); scheduleVaultSync()
    }
    func revealVaultItem(_ id:UUID,workspace w:UUID) async throws -> String {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; return try vault.revealItem(id,workspace:w)
    }
    func removeVaultItem(_ id:UUID,workspace w:UUID) async throws {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; guard !vaultCloudBusy else { throw KelvinError.denied }; try vault.removeItem(id,workspace:w); scheduleVaultSync()
    }
    private func requireVaultSession() throws {
        try Task.checkCancellation()
        guard UIApplication.shared.isProtectedDataAvailable,
              KelvinSessionStore.read() == session else { throw KelvinError.denied }
    }
    private func vaultDeviceKey() throws -> KelvinVaultDeviceKey? {
        guard let data = try vault.cloudKeyData() else { return nil }
        return try JSONDecoder().decode(KelvinVaultDeviceKey.self, from: data)
    }
    private func saveVaultDeviceKey(_ record: KelvinVaultDeviceKey) throws { try vault.saveCloudKeyData(kelvinCanonical(record)) }
    func refreshVaultCloud() async {
        guard !session.isLocal, !passOfflineMode, !vaultCloudBusy, !sessionExpired else { return }
        do {
            vaultCloudEnabled = try vaultDeviceKey() != nil
            if vaultCloudEnabled { await syncVaultCloud() }
            else { vaultCloudStatus = "Vault cloud is not enabled" }
        } catch { vaultCloudStatus = "Vault cloud unavailable — local data preserved" }
    }
    private func scheduleVaultSync() {
        vaultCloudGeneration += 1
        guard vaultCloudEnabled else { return }
        vaultSyncTask?.cancel()
        vaultSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }; await self.syncVaultCloud()
        }
    }
    // Setup requires a locally generated, confirmed recovery code. Recovery validates the existing
    // ciphertext before installing a new hardware-bound key; an incorrect code cannot overwrite cloud data.
    func configureVaultCloud(code: String, restoring: Bool) async throws {
        guard !session.isLocal, !vaultCloudBusy, !busy, !sessionExpired else { throw KelvinError.denied }
        vaultCloudBusy = true; defer { vaultCloudBusy = false }
        let root = try KelvinVaultCrypto.root(code)
        try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel")); try requireVaultSession()
        let account = session.account.id
        let remote: KelvinVaultRemote = try await KelvinCloudAPI.request("vault", token: session.token)
        try requireVaultSession()
        guard restoring ? remote.revision > 0 : remote.revision == 0 else { throw KelvinError.denied }
        let decoded = try KelvinVaultCrypto.open(remote, root: root, account: account)
        let digest = remote.ciphertext.map { kelvinDigest(Data($0.utf8)) }
        if let old = try vaultDeviceKey() { guard restoring, remote.revision >= old.revision, remote.revision != old.revision || digest == old.digest else { throw KelvinError.denied } }
        _ = try vault.cloudSnapshot().merged(with: decoded)
        let record = try KelvinVaultCrypto.protect(root, account: account, revision: remote.revision, digest: digest)
        try saveVaultDeviceKey(record)
        vaultCloudEnabled = true
        do { try await performVaultSync(record: record, root: root, remote: remote) }
        catch { vaultCloudStatus = "Vault cloud unavailable — local data preserved"; throw error }
    }
    func syncVaultCloud() async {
        guard !passOfflineMode, vaultCloudEnabled, !vaultCloudBusy, !busy, !sessionExpired, UIApplication.shared.applicationState == .active else { return }
        vaultCloudBusy = true; defer { vaultCloudBusy = false }
        vaultCloudStatus = "Syncing encrypted Vault…"
        do {
            try requireVaultSession()
            guard let record = try vaultDeviceKey() else { throw KelvinError.denied }
            let root = try KelvinVaultCrypto.unprotect(record, account: session.account.id)
            let remote: KelvinVaultRemote = try await KelvinCloudAPI.request("vault", token: session.token)
            try await performVaultSync(record: record, root: root, remote: remote)
        } catch let error as KelvinCloudError where error.status == 409 { vaultCloudStatus = "Vault changed on another device — retry sync" }
        catch is CancellationError { vaultCloudStatus = "Vault sync interrupted — retry sync" }
        catch { vaultCloudStatus = "Vault cloud unavailable — local data preserved" }
    }
    private func performVaultSync(record: KelvinVaultDeviceKey, root: Data, remote: KelvinVaultRemote) async throws {
        try requireVaultSession()
        let account = session.account.id
        let digest = remote.ciphertext.map { kelvinDigest(Data($0.utf8)) }
        guard remote.revision >= record.revision, remote.revision != record.revision || digest == record.digest else { throw KelvinError.denied }
        let cloud = try KelvinVaultCrypto.open(remote, root: root, account: account)
        let local = try vault.cloudSnapshot()
        let merged = try local.merged(with: cloud)
        var marker = record
        if remote.revision == 0 || merged != cloud {
            let encrypted = try KelvinVaultCrypto.seal(merged, root: root, account: account, revision: remote.revision + 1)
            let result: KelvinVaultRevision = try await KelvinCloudAPI.request("vault", method: "PUT", token: session.token, data: kelvinCanonical(KelvinVaultUpload(revision: remote.revision, ciphertext: encrypted)))
            try requireVaultSession()
            guard result.revision == remote.revision + 1 else { throw KelvinError.invalidResponse }
            marker.revision = result.revision; marker.digest = kelvinDigest(Data(encrypted.utf8))
        } else { marker.revision = remote.revision; marker.digest = digest }
        // No destructive local replacement; an interrupted write is replayable with the same tombstones.
        if merged != local { try vault.applyCloudSnapshot(merged); vaultCloudGeneration += 1 }
        try saveVaultDeviceKey(marker)
        vaultCloudStatus = "Encrypted Vault synced"
    }
    func organizePassDocuments(_ ids: Set<UUID>? = nil, workspace w: UUID, model: String? = nil) async throws {
        guard !busy, workspace == w else { throw KelvinError.denied }
        try await authorizeVaultAccess(); busy = true; defer { busy = false; vaultDocumentGeneration += 1 }
        let epoch = vaultAuthorizationEpoch
        let documents = try await loadPassDocuments(workspace: w)
        for doc in documents where doc.category == nil && (ids?.contains(doc.id) ?? true) {
            try Task.checkCancellation(); try requireVaultSession()
            guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
            let fields = [doc.title, doc.cardTitle ?? "", doc.caption ?? ""]
            let options: [(String, VaultDocumentCategory)] = [("passport", .identity), ("recovery", .recovery), ("ticket", .travel), ("invoice", .finance), ("finance", .finance), ("work", .work), ("personal", .personal)]
            let matches = Set(options.filter { LocalVaultIntelligence.score($0.0, fields) > 0 }.map { $0.1 })
            try vault.categorizeDocument(doc.id, workspace: w, category: matches.count == 1 ? (matches.first ?? doc.resolvedCategory) : doc.resolvedCategory)
        }
    }
    func setPassDocumentCategory(_ id: UUID, workspace w: UUID, category: VaultDocumentCategory) async throws {
        try await authorizeVaultAccess(); guard workspace == w, !busy else { throw KelvinError.denied }
        try vault.categorizeDocument(id, workspace: w, category: category); vaultDocumentGeneration += 1
    }
    func searchPassDocuments(_ query: String, workspace w: UUID, model: String?) async throws -> [VaultDocumentSummary] {
        let documents = try await loadPassDocuments(workspace: w)
        return LocalVaultSearch.documents(documents, query: query)
    }
    func searchPassVault(_ query: String, workspace w: UUID, model: String?) async throws {
        try await authorizeVaultAccess()
        let epoch = vaultAuthorizationEpoch
        let words = Set(LocalVaultIntelligence.words(query))
        let credentialOnly = !words.isDisjoint(with: ["password", "key"]) && words.isDisjoint(with: ["document", "photo", "archive"])
        let documents = credentialOnly ? [] : try await searchPassDocuments(query, workspace: w, model: nil)
        let credentials = try await searchVaultCards(query, workspace: w, model: nil, privateChat: true, persist: false)
        try requireVaultSession(); guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        let count = documents.count + credentials.count
        let reply = count == 0 ? KelvinLanguage.text("No matching records.") : KelvinLanguage.format("Matching records: %lld.", Int64(count))
        var assistant = Message(role: .assistant, text: reply, vaultCardIDs: credentials.isEmpty ? nil : credentials.map(\.id))
        assistant.vaultDocumentIDs = documents.isEmpty ? nil : documents.map(\.id)
        assistant.passOperation = .search
        try await persistVaultExchange(Message(role: .user, text: query), assistant, workspace: w, privateChat: true)
    }

    // Pass commands stay on device even when a provider is connected.
    func appendPassLocalReply(_ text: String, reply: String, workspace w: UUID) async throws {
        guard !busy, workspace == w else { throw KelvinError.denied }
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        var assistant = Message(role: .assistant, text: reply); assistant.passOperation = .localReply
        try await persistVaultExchange(Message(role: .user, text: text), assistant, workspace: w, privateChat: true)
    }
    func followUpPass(_ text: String, followUp: PassLocalDialogue.FollowUp, workspace w: UUID) async throws {
        guard !busy, workspace == w else { throw KelvinError.denied }
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        let epoch = vaultAuthorizationEpoch
        let history = vaultMessages
        let source = PassLocalDialogue.reference(in: history, for: followUp)
        let documents = try await loadPassDocuments(workspace: w)
        try Task.checkCancellation(); try requireVaultSession()
        guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        let cards = try vault.listItems(workspace: w)
        let docIDs = (source?.vaultDocumentIDs ?? []).filter { id in documents.contains { $0.id == id } }
        let cardIDs = (source?.vaultCardIDs ?? []).filter { id in cards.contains { $0.id == id } }
        let expected = (source?.vaultDocumentIDs?.count ?? 0) + (source?.vaultCardIDs?.count ?? 0)
        let actual = docIDs.count + cardIDs.count
        let reply: String
        if expected == 0 { reply = KelvinLanguage.text("No recent record could be verified. Tell me which item you mean.") }
        else if actual != expected { reply = KelvinLanguage.format("Verified on this device: %lld of %lld records. Other records are unavailable.", Int64(actual), Int64(expected)) }
        else if followUp == .verifySave {
            var categories = Set(documents.filter { docIDs.contains($0.id) }.map { KelvinLanguage.text($0.resolvedCategory.rawValue.capitalized) })
            for card in cards where cardIDs.contains(card.id) { categories.insert(KelvinLanguage.text(card.kind == .password ? "Passwords" : card.kind == .apiKey ? "Access keys" : "Secure notes")) }
            reply = KelvinLanguage.format("Yes. Saved on this device in %@.", categories.sorted().joined(separator: ", "))
        } else { reply = KelvinLanguage.format("Matching records: %lld.", Int64(actual)) }
        var assistant = Message(role: .assistant, text: reply)
        // Confirmation remains a transparent local receipt; show the cards only on request.
        assistant.passOperation = actual > 0 ? .followUp : .localReply
        if followUp == .latestRecord { assistant.vaultCardIDs = cardIDs.isEmpty ? nil : cardIDs; assistant.vaultDocumentIDs = docIDs.isEmpty ? nil : docIDs }
        try await persistVaultExchange(Message(role: .user, text: text), assistant, workspace: w, privateChat: true)
    }
    func savePassDocumentExchange(_ values: [VaultDocument], description: String, workspace w: UUID) async throws {
        guard !busy, workspace == w, let store, !values.isEmpty, values.allSatisfy({ $0.workspaceID == w }) else { throw KelvinError.denied }
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        let epoch = vaultAuthorizationEpoch
        busy = true; defer { busy = false; vaultDocumentGeneration += 1 }
        let localVault = vault
        try await Task.detached(priority: .userInitiated) { try localVault.addDocuments(values) }.value
        do {
            try Task.checkCancellation(); try requireVaultSession()
            guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
            let categories = Set(values.map { KelvinLanguage.text($0.summary.resolvedCategory.rawValue.capitalized) }).sorted().joined(separator: ", ")
            let user = Message(role: .user, text: description.isEmpty ? KelvinLanguage.text("Attachments") : description)
            var assistant = Message(role: .assistant, text: KelvinLanguage.format("Saved on this device in %@.", categories))
            assistant.passOperation = .savedDocuments; assistant.vaultDocumentIDs = values.map(\.id); assistant.replyToID = user.id
            // Commit before publishing success. Refresh failure must never cause a duplicate retry.
            let id = try await store.appendVaultExchange(user: user, assistant: assistant, conversation: passConversation, workspace: w, privateChat: true, separatePrivateThread: true, preferredTitle: values.count == 1 ? values.first?.summary.title : nil)
            passConversation = id
        } catch {
            // Separate encrypted file and transcript stores cannot share a single transaction.
            // Compensate on a known failure; a process crash can still leave a recoverable orphan.
            let ids = values.map(\.id)
            await Task.detached(priority: .utility) { for id in ids { try? localVault.removeDocument(id, workspace: w, markForSync: false) } }.value
            throw error
        }
        do { try await refreshPassHistory(store, workspace: w) } catch {
            if workspace == w, let id = passConversation, let local = try? await store.passTranscript(id, workspace: w) { vaultMessages = local.messages }
            status = "Conversation saved; refresh unavailable"
        }
    }

    func loadPassDocuments(workspace w: UUID) async throws -> [VaultDocumentSummary] {
        try requireVaultSession(); guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
        let localVault = vault; let epoch = vaultAuthorizationEpoch
        let result = try await Task.detached(priority: .userInitiated) { try localVault.listDocuments(workspace: w) }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        guard workspace == w else { throw KelvinError.denied }; return result
    }
    func savePassDocuments(_ documents: [VaultDocument], workspace w: UUID) async throws {
        try requireVaultSession(); guard !privateFileSyncBusy, workspace == w, vaultAuthorized, documents.allSatisfy({ $0.workspaceID == w }) else { throw KelvinError.denied }
        let localVault = vault
        try await Task.detached(priority: .userInitiated) { try localVault.addDocuments(documents) }.value
        vaultDocumentGeneration += 1
    }
    func loadPassDocument(_ id: UUID, workspace w: UUID) async throws -> VaultDocument {
        try requireVaultSession(); guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
        let localVault = vault; let epoch = vaultAuthorizationEpoch
        let document = try await Task.detached(priority: .userInitiated) { try localVault.revealDocument(id, workspace: w) }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        guard workspace == w else { throw KelvinError.denied }; return document
    }
    func listVaultDocuments(workspace w: UUID) throws -> [VaultDocumentSummary] {
        try requireVaultSession(); guard workspace == w, !vaultFaceIDEnabled || vaultAuthorized else { throw KelvinError.denied }; return try vault.listDocuments(workspace: w)
    }
    func addVaultDocument(_ document: VaultDocument) async throws {
        try await authorizeVaultAccess(); guard !busy, !privateFileSyncBusy, workspace == document.workspaceID else { throw KelvinError.wrongWorkspace }; try vault.addDocument(document); vaultDocumentGeneration += 1
    }
    func revealVaultDocument(_ id: UUID, workspace w: UUID) async throws -> VaultDocument {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; return try vault.revealDocument(id, workspace: w)
    }
    func removeVaultDocument(_ id: UUID, workspace w: UUID) async throws {
        try await authorizeVaultAccess(); guard !busy, !privateFileSyncBusy, workspace == w else { throw KelvinError.wrongWorkspace }; try vault.removeDocument(id, workspace: w); vaultDocumentGeneration += 1
    }
}

// These operations deliberately use only the local Vault and private CloudKit assets.
// No provider context, API token, or document contents are included in a .pass export.
extension AppState {
    private func checkTransfer(_ epoch: UUID) throws {
        try requireVaultSession()
        guard vaultAuthorized, epoch == vaultAuthorizationEpoch,
              UIApplication.shared.applicationState == .active, !sessionExpired else { throw KelvinError.denied }
    }
    private func authorizeTransfer() async throws -> UUID {
        try requireVaultSession()
        let epoch = vaultAuthorizationEpoch
        try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
        try requireVaultSession()
        guard epoch == vaultAuthorizationEpoch, UIApplication.shared.applicationState == .active, !sessionExpired else { throw KelvinError.denied }
        vaultAuthorized = true
        return epoch
    }
    // Account-scoped local operation history. Never contains filenames, passwords, keys or record titles.
    struct KelvinTransferEvent: Codable, Identifiable {
        enum Kind: String, Codable {
            case export, imported, created
            var title: String {
                switch self { case .export: return "Encrypted export"; case .imported: return "Record import"; case .created: return "Document created" }
            }
            var symbol: String {
                switch self { case .export: return "arrow.up.doc"; case .imported: return "arrow.down.doc"; case .created: return "doc.badge.plus" }
            }
        }
        let id: UUID
        let date: Date
        let kind: Kind
    }
    private var transferHistoryKey: String { "kelvin.transfer.history.v1." + session.account.id }
    var kelvinTransferHistory: [KelvinTransferEvent] {
        guard let bytes = UserDefaults.standard.data(forKey: transferHistoryKey), bytes.count <= 64 * 1024,
              let entries = try? JSONDecoder().decode([KelvinTransferEvent].self, from: bytes) else { return [] }
        return Array(entries.prefix(50))
    }
    func recordKelvinTransfer(_ kind: KelvinTransferEvent.Kind) {
        guard !sessionExpired, KelvinSessionStore.read() == session else { return }
        let entries = Array(([KelvinTransferEvent(id: UUID(), date: Date(), kind: kind)] + kelvinTransferHistory).prefix(50))
        if let bytes = try? JSONEncoder().encode(entries) { objectWillChange.send(); UserDefaults.standard.set(bytes, forKey: transferHistoryKey) }
    }
    // Export exactly the selected credential cards in the active workspace.
    func createVaultKelvinPass(ids: Set<UUID>, workspace w: UUID, title: String, filename: String, password: String, recoveryKey: String? = nil) async throws {
        guard workspace == w, !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        let name = try KelvinVaultProjection.filename(filename)
        let epoch = try await authorizeTransfer()
        guard workspace == w, !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        try checkTransfer(epoch)
        busy = true; defer { busy = false }
        let localVault = vault
        let encrypted = try await Task.detached(priority: .userInitiated) {
            let items = try localVault.selectedItems(ids, workspace: w)
            let document = try KelvinNativeTransfer.document(title: title, items: items)
            return try KelvinPassSecurityEngine.seal(document, password: password, recoveryKey: recoveryKey, kdf: .pbkdf2SHA256)
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        guard workspace == w, !privateFileSyncBusy else { throw KelvinError.denied }
        let document = try VaultDocument(workspace: w, title: name, mediaType: KelvinVaultProjection.mimeType, bytes: encrypted)
        try vault.addDocument(document); vaultDocumentGeneration += 1; recordKelvinTransfer(.created)
    }
    func renameVaultKelvinPass(_ id: UUID, workspace w: UUID, filename: String) async throws {
        guard workspace == w, !busy, !privateFileSyncBusy else { throw KelvinError.busy }
        let name = try KelvinVaultProjection.filename(filename)
        let epoch = try await authorizeTransfer()
        try checkTransfer(epoch)
        guard workspace == w, !busy, !privateFileSyncBusy else { throw KelvinError.busy }
        let document = try vault.revealDocument(id, workspace: w)
        guard KelvinVaultProjection.claims(document.bytes) else { throw KelvinError.invalidInput }
        _ = try KelvinPassEnvelope.decode(document.bytes)
        // Only the external filename changes. The encrypted payload and manifest remain byte-identical.
        try vault.renameDocument(id, workspace: w, title: name); vaultDocumentGeneration += 1
    }
    // Block 02: shared engine entry points for the future Document Viewer / Transfer UI.
    // No document is stored in chat state. Callers must discard unlocked documents on lock/background.
    func sealKelvinPassDocument(_ document: KelvinPassKit.KelvinDocument, password: String, recoveryKey: String? = nil) async throws -> Data {
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        let epoch = try await authorizeTransfer()
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        try checkTransfer(epoch)
        busy = true; defer { busy = false }
        let bytes = try await Task.detached(priority: .userInitiated) {
            try KelvinPassSecurityEngine.seal(document, password: password, recoveryKey: recoveryKey, kdf: .pbkdf2SHA256)
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        return bytes
    }
    func openKelvinPassDocument(_ bytes: Data, password: String? = nil, recoveryKey: String? = nil) async throws -> KelvinPassKit.KelvinDocument {
        guard (password == nil) != (recoveryKey == nil) else { throw KelvinError.invalidInput }
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        let epoch = try await authorizeTransfer()
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        try checkTransfer(epoch)
        busy = true; defer { busy = false }
        let document = try await Task.detached(priority: .userInitiated) {
            if let password { return try KelvinPassSecurityEngine.open(bytes, password: password) }
            guard let recoveryKey else { throw KelvinError.invalidInput }
            return try KelvinPassSecurityEngine.recover(bytes, recoveryKey: recoveryKey)
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        return document
    }
    // Block 03: authenticated presentation for the native renderer. Viewer (Block 05)
    // must drop the presentation on vault/session lock and honor renderer onLock.
    // Block 05: revalidate the host authorization independently of the document password.
    func kelvinDocumentAuthorizationToken(workspace w: UUID) -> UUID? {
        guard workspace == w, (try? checkTransfer(vaultAuthorizationEpoch)) != nil else { return nil }
        return vaultAuthorizationEpoch
    }
    func openKelvinPassPresentation(_ bytes: Data, password: String? = nil, recoveryKey: String? = nil) async throws -> KelvinDocumentPresentation {
        guard (password == nil) != (recoveryKey == nil) else { throw KelvinError.invalidInput }
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        let epoch = try await authorizeTransfer()
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        try checkTransfer(epoch)
        busy = true; defer { busy = false }
        let presentation = try await Task.detached(priority: .userInitiated) {
            let authenticated: KelvinAuthenticatedDocument
            if let password { authenticated = try KelvinPassSecurityEngine.openForRendering(bytes, password: password) }
            else if let recoveryKey { authenticated = try KelvinPassSecurityEngine.recoverForRendering(bytes, recoveryKey: recoveryKey) }
            else { throw KelvinError.invalidInput }
            return try KelvinDocumentPresentation(authenticated)
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        return presentation
    }
    func exportWallet(password: String, recoveryKey: String? = nil) async throws -> Data {
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        let epoch = try await authorizeTransfer()
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        try checkTransfer(epoch)
        busy = true; defer { busy = false }
        let localVault = vault
        let data = try await Task.detached(priority: .userInitiated) {
            let snapshot = try localVault.cloudSnapshot()
            let document = try KelvinNativeTransfer.document(title: "Kelvin Wallet", items: snapshot.items)
            let sealed = try KelvinPassSecurityEngine.seal(document, password: password, recoveryKey: recoveryKey, kdf: .pbkdf2SHA256)
            guard sealed.count <= VaultDocument.maximumBytes else { throw KelvinError.budgetExceeded }
            return sealed
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        return data
    }
    // Preview and commit use the authorization epoch of an already authenticated document.
    // No second biometric prompt while the decrypted renderer is visible.
    func previewKelvinImport(_ presentation: KelvinDocumentPresentation, ids: Set<UUID>, target: UUID, token: UUID) throws -> KelvinNativeTransfer.Plan {
        try checkTransfer(token)
        guard workspace == target, !busy, !vaultCloudBusy, !privateFileSyncBusy, !ids.isEmpty else { throw KelvinError.busy }
        let records = presentation.recordOrder.filter { ids.contains($0) }.compactMap { presentation.record($0) }
        guard records.count == ids.count else { throw KelvinError.invalidInput }
        return try KelvinNativeTransfer.plan(records: records, local: vault.cloudSnapshot(), workspaces: Set(workspaces.map(\.id)), fallback: target)
    }
    func commitKelvinImport(_ plan: KelvinNativeTransfer.Plan, target: UUID, token: UUID) throws -> Int {
        try checkTransfer(token)
        guard workspace == target, !busy, !vaultCloudBusy, !privateFileSyncBusy else { throw KelvinError.busy }
        busy = true; defer { busy = false }
        do { try vault.applyPortableImport(plan) }
        catch { vaultCloudGeneration += 1; throw error }
        scheduleVaultSync()
        if plan.report.added > 0 { recordKelvinTransfer(.imported) }
        return plan.report.added
    }
    // Legacy .pass import remains supported and additive; conflicts reject the legacy operation.
    func importWallet(data: Data, password: String) async throws -> Int {
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy, let target = workspace else { throw KelvinError.busy }
        let epoch = try await authorizeTransfer()
        guard !busy, !vaultCloudBusy, !privateFileSyncBusy, target == workspace else { throw KelvinError.busy }
        try checkTransfer(epoch)
        busy = true; defer { busy = false }
        let payload = try await Task.detached(priority: .userInitiated) {
            let decoded = try KelvinLegacyArchive.decode(KelvinWalletPayload.self, from: data, password: password)
            _ = try decoded.checked(); return decoded
        }.value
        try Task.checkCancellation(); try checkTransfer(epoch)
        let local = try vault.cloudSnapshot()
        let merged = try payload.merging(into: local, workspaces: Set(workspaces.map(\.id)), fallback: target)
        let plan = KelvinNativeTransfer.Plan(baseline: local, result: merged, report: .init(added: merged.items.count - local.items.count))
        do { try vault.applyPortableImport(plan) }
        catch { vaultCloudGeneration += 1; throw error }
        scheduleVaultSync(); if plan.report.added > 0 { recordKelvinTransfer(.imported) }; return plan.report.added
    }
    func disablePrivateFileSync() {
        guard !privateFileSyncBusy else { return }
        privateFileSyncEnabled = false
        UserDefaults.standard.set(false, forKey: privateFilePreference)
        privateFileSyncStatus = "Paused"
    }
    func resumePrivateFileSync() async throws {
        guard let root = try vault.privateFileSyncKey() else { throw KelvinError.noCredential }
        try await configurePrivateFileSync(code: "KVC1-" + kelvinBase64(root), create: false)
    }
    func configurePrivateFileSync(code: String, create: Bool) async throws {
        guard !session.isLocal, !passOfflineMode, !busy, !privateFileSyncBusy else { throw KelvinError.denied }
        let epoch = try await authorizeTransfer()
        guard !busy, !privateFileSyncBusy, !passOfflineMode else { throw KelvinError.busy }
        try checkTransfer(epoch)
        privateFileSyncBusy = true; busy = true
        defer { privateFileSyncBusy = false; busy = false }
        let root = try KelvinVaultCrypto.root(code)
        if let old = try vault.privateFileSyncKey(), old != root { throw KelvinError.denied }
        let remoteAccount: KelvinAccount = try await KelvinCloudAPI.request("me", token: session.token)
        guard remoteAccount.id == session.account.id else { throw KelvinError.denied }
        try checkTransfer(epoch)
        let engine = KelvinPrivateFileSync(root: root, account: session.account.id, vault: vault)
        try await engine.verifyRoot(create: create)
        try checkTransfer(epoch)
        guard !passOfflineMode else { throw KelvinError.denied }
        try vault.savePrivateFileSyncKey(root)
        privateFileSyncHasKey = true
        UserDefaults.standard.set(true, forKey: privateFilePreference)
        privateFileSyncEnabled = true
        privateFileSyncStatus = "Ready to sync"
    }
    private func checkFileSync(_ epoch: UUID) throws {
        try checkTransfer(epoch)
        guard privateFileSyncEnabled, !passOfflineMode else { throw KelvinError.denied }
    }
    func syncPrivateFiles(interactive: Bool = false) async {
        guard privateFileSyncEnabled, !session.isLocal, !passOfflineMode, !sessionExpired,
              !busy, !privateFileSyncBusy, !workspaces.isEmpty, UIApplication.shared.applicationState == .active else { return }
        if !interactive, let lastPrivateFileAttempt, Date().timeIntervalSince(lastPrivateFileAttempt) < 300 { return }
        do {
            if interactive { try await authorizeVaultAccess() }
            guard !busy, !privateFileSyncBusy, vaultAuthorized else { return }
            let epoch = vaultAuthorizationEpoch
            try checkTransfer(epoch)
            privateFileSyncBusy = true; busy = true; lastPrivateFileAttempt = Date()
            privateFileSyncStatus = "Syncing encrypted files…"
            defer { privateFileSyncBusy = false; busy = false; vaultDocumentGeneration += 1 }
            guard let root = try vault.privateFileSyncKey() else { throw KelvinError.noCredential }
            let remoteAccount: KelvinAccount = try await KelvinCloudAPI.request("me", token: session.token)
            guard remoteAccount.id == session.account.id else { throw KelvinError.denied }
            let engine = KelvinPrivateFileSync(root: root, account: session.account.id, vault: vault)
            try await engine.verifyRoot(create: false)
            try checkFileSync(epoch)
            let ids = workspaces.map(\.id)
            let count = try await engine.run(workspaces: ids) { [weak self] in
                guard let self else { throw KelvinError.denied }
                try await self.checkFileSync(epoch)
            }
            try checkFileSync(epoch)
            let date = Date()
            privateFileSyncCount = count; privateFileSyncLast = date
            UserDefaults.standard.set(date, forKey: "kelvin.icloud.privateFiles.last." + session.account.id)
            privateFileSyncStatus = "Encrypted files synced"
        } catch let failure as KelvinCloudError where failure.status == 401 {
            sessionExpired = true; privateFileSyncStatus = "Session revoked"
        } catch {
            privateFileSyncStatus = "iCloud sync failed — local data preserved"
        }
    }
}
