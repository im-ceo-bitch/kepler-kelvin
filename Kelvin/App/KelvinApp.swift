import SwiftUI

enum KelvinLanguage {
    static let preferenceKey = "kelvin.ui.language"
    static var defaultCode: String { Locale.preferredLanguages.first?.hasPrefix("ru") == true ? "ru" : "en" }
    static var code: String { UserDefaults.standard.string(forKey: preferenceKey) == "ru" ? "ru" : (UserDefaults.standard.string(forKey: preferenceKey) == "en" ? "en" : defaultCode) }
    static func text(_ key: String, locale: Locale? = nil) -> String {
        let language = locale.map { $0.language.languageCode?.identifier == "ru" ? "ru" : "en" } ?? code
        guard let path = Bundle.main.path(forResource: language, ofType: "lproj"), let bundle = Bundle(path: path) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
}
@main struct KelvinApp: App {
    @AppStorage(KelvinLanguage.preferenceKey) private var language = KelvinLanguage.defaultCode
    var body: some Scene { WindowGroup { KelvinIdentityGate().environment(\.locale, Locale(identifier: language == "ru" ? "ru" : "en")) } }
}
@MainActor final class AppState: ObservableObject {
    @Published private(set) var workspaces: [Workspace] = []
    @Published private(set) var workspace: UUID?
    @Published private(set) var conversations: [Conversation] = []
    @Published private(set) var memories: [MemoryRecord] = []
    @Published var conversation: UUID?
    @Published var status = ""
    @Published private(set) var busy = false
    private var store: MemoryStore?
    let session: KelvinSession
    private let vault: AppleVault
    @Published private(set) var cloudStatus = "Restoring Kelvin Cloud…"
    @Published private(set) var sessionExpired = false
    @Published private(set) var cloudConflict = false
    private var initialRestoreComplete = false
    private var markerKey: String { "kelvin.sync." + session.account.id }
    init(session: KelvinSession) { self.session = session; self.vault = AppleVault(accountScope: session.account.id) }
    private var marker: KelvinSyncMarker? { UserDefaults.standard.data(forKey: markerKey).flatMap { try? JSONDecoder().decode(KelvinSyncMarker.self, from: $0) } }
    private func saveMarker(_ revision: String, digest: String) throws { UserDefaults.standard.set(try kelvinCanonical(KelvinSyncMarker(revision: revision, digest: digest)), forKey: markerKey) }
    private func savePreferences(_ preferences: KelvinPreferences) throws { UserDefaults.standard.set(try kelvinCanonical(preferences), forKey: "kelvin.preferences." + session.account.id) }
    private func currentSnapshot(_ store: MemoryStore) async -> KelvinCloudSnapshot { KelvinCloudSnapshot(state: await store.cloudState(), preferences: KelvinPreferences.read()) }
    private func loadCloud(_ remote: KelvinRemoteSnapshot, store: MemoryStore) async throws {
        guard let snapshot = remote.snapshot else { throw KelvinError.invalidResponse }
        try await store.restoreCloud(snapshot.state); snapshot.preferences.apply(); try savePreferences(snapshot.preferences)
        try saveMarker(remote.revision, digest: kelvinDigest(kelvinCanonical(snapshot)))
        initialRestoreComplete = true; await reloadSelection(store)
    }
    private func reloadSelection(_ store: MemoryStore) async {
        workspaces = await store.workspaces(); let previous = workspace; let selected = workspace.flatMap { id in workspaces.first { $0.id == id }?.id } ?? workspaces.first?.id
        guard let selected else { workspace = nil; conversations = []; memories = []; conversation = nil; return }
        do { let chats = try await store.conversations(selected); let records = try await store.records(selected); workspace = selected; conversations = chats; memories = records; if previous != selected { conversation = chats.last(where: {$0.archived != true})?.id } else if let current = conversation, !chats.contains(where: {$0.id == current}) { conversation = nil } } catch { status = error.localizedDescription }
    }
    func syncCloud() async {
        guard let store, !busy, !sessionExpired, !cloudConflict else { return }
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
        } catch let e as KelvinCloudError where e.status == 401 { sessionExpired = true; cloudStatus = "Session expired" }
        catch let e as KelvinCloudError where e.status == 409 { cloudConflict = true; cloudStatus = "Sync conflict — local data preserved" }
        catch is CancellationError {} catch { cloudStatus = "Not synced: " + error.localizedDescription; if marker != nil { initialRestoreComplete = true; await reloadSelection(store) } }
    }
    // Explicit choice only: automatic sync never overwrites competing edits.
    func resolveCloud(useRemote: Bool) async {
        guard let store, !busy, cloudConflict else { return }; busy = true; defer { busy = false }
        do { let remote: KelvinRemoteSnapshot = try await KelvinCloudAPI.request("snapshot", token: session.token)
            if useRemote { try await loadCloud(remote, store: store) }
            else { let snapshot = await currentSnapshot(store); let result: KelvinRevision = try await KelvinCloudAPI.request("snapshot", method: "PUT", token: session.token, data: kelvinCanonical(KelvinCloudAPI.Upload(revision: remote.revision, snapshot: snapshot))); try saveMarker(result.revision, digest: kelvinDigest(kelvinCanonical(snapshot))) }
            cloudConflict = false; initialRestoreComplete = true; cloudStatus = "Synced with Kelvin Cloud"; await reloadSelection(store)
        } catch { cloudStatus = "Not synced: " + error.localizedDescription }
    }
    func addAttachment(_ url: URL) async {
        guard !busy, let store, let w = workspace, initialRestoreComplete, current?.localOnly != true else { return }
        busy = true; defer { busy = false }
        do { let account = session.account.id; let item = try await Task.detached(priority: .userInitiated) { try KelvinAttachments.importFile(url, account: account) }.value
            let id: UUID; if let conversation { id = conversation } else { let c = try await store.createConversation(workspace: w, title: String(item.name.prefix(80))); id = c.id; conversation = id }
            try await store.appendAttachment(item, conversation: id, workspace: w); try await refresh(w)
        } catch { status = error.localizedDescription }
    }
    private var scheduledSync: Task<Void, Never>?
    func scheduleCloudSync() {
        scheduledSync?.cancel()
        scheduledSync = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2)); guard !Task.isCancelled, let self else { return }; await self.syncCloud()
        }
    }
    private var loading = false
    var activeCount: Int { busy ? 1 : 0 }
    var messages: [Message] { conversations.first { $0.id == conversation }?.messages ?? [] }
    var current: Conversation? { conversations.first { $0.id == conversation } }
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
            await syncCloud()
        } catch { status = KelvinLanguage.text("Unable to open local memory") + ": " + error.localizedDescription }
    }
    func select(_ id: UUID) async {
        guard !busy, let store else { return }
        do { let chats = try await store.conversations(id); let records = try await store.records(id); workspace = id; conversations = chats; memories = records; conversation = chats.last(where: { $0.archived != true })?.id } catch { status = error.localizedDescription }
    }
    private func refresh(_ id: UUID) async throws {
        guard let store else { throw KelvinError.denied }; let chats = try await store.conversations(id); let records = try await store.records(id)
        guard workspace == id else { throw KelvinError.wrongWorkspace }; conversations = chats; memories = records; scheduleCloudSync()
    }
    func addWorkspace(_ name: String) async {
        guard !busy, initialRestoreComplete, let store else { return }
        do { let w = try await store.createWorkspace(name); workspaces = await store.workspaces(); await select(w.id); scheduleCloudSync() } catch { status = error.localizedDescription }
    }
    func newChat() { if !busy { conversation = nil } }
    func deleteChat(_ id: UUID) async {
        guard !busy, let w = workspace, let store else { return }
        do { try await store.deleteConversation(id, workspace: w); if conversation == id { conversation = nil }; try await refresh(w) } catch { status = error.localizedDescription }
    }
    func saveMemory(id: UUID?, text: String, share: Bool) async throws {
        guard !busy, let w = workspace, let store else { throw KelvinError.denied }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try TrustEngine.rejectSecrets([clean], protectedValues: try await vault.protectedValues())
        guard workspace == w, !busy else { throw KelvinError.wrongWorkspace }
        if let id { try await store.edit(id, workspace: w, text: clean, confirmed: true, share: share) }
        else { try await store.add(MemoryRecord(workspaceID: w, category: .preferences, text: clean, shareWithModels: share), workspace: w) }
        try await refresh(w)
    }
    func deleteMemory(_ id: UUID) async {
        guard !busy, let w = workspace, let store else { return }
        do { try await store.delete(id, workspace: w); try await refresh(w) } catch { status = error.localizedDescription }
    }
    func reply(_ text: String, model: String, useMemory: Bool, useHistory: Bool) async throws {
        guard !busy, let w = workspace, let store else { throw KelvinError.busy }
        guard current?.localOnly != true, VaultIntent.detect(text) == nil else { throw KelvinError.denied }
        busy = true; defer { busy = false }
        let secrets = try await vault.protectedValues()
        guard PassCloudPrivacy.permits(text, secrets: secrets) else { throw KelvinError.denied }
        let selected = useMemory ? ContextEngine.select(query: text, workspace: w, records: memories).filter { PassCloudPrivacy.permits($0.text, secrets: secrets) } : []
        let history = useHistory ? messages.filter { !$0.text.isEmpty && PassCloudPrivacy.permits($0.text, secrets: secrets) && VaultIntent.detect($0.text) == nil } : []
        let prompt = try ChatContext.prompt(input: text, history: history, memory: selected, language: KelvinLanguage.code)
        try TrustEngine.validateContext(workspace: w, records: selected, messages: history + [Message(role: .user, text: text)], protectedValues: secrets)
        let answer = try await directReply(prompt, model: model, workspace: w, requestID: UUID())
        try Task.checkCancellation(); guard workspace == w else { throw KelvinError.wrongWorkspace }
        let id: UUID
        if let conversation { id = conversation } else { let c = try await store.createConversation(workspace: w, title: String(text.prefix(80))); id = c.id; conversation = id }
        try await store.appendExchange(user: Message(role: .user, text: text), assistant: Message(role: .assistant, text: answer), conversation: id, workspace: w)
        try await refresh(w)
    }
    func vaultChatReply(_ text: String, model: String, workspace w: UUID, requestID: UUID) async throws -> String {
        guard !busy, workspace == w, VaultIntent.detect(text) == nil else { throw KelvinError.denied }
        busy = true; defer { busy = false }
        guard PassCloudPrivacy.permits(text, secrets: try await vault.protectedValues()) else { throw KelvinError.denied }
        return try await directReply(text, model: model, workspace: w, requestID: requestID)
    }
    private func directReply(_ text: String, model: String, workspace w: UUID, requestID: UUID) async throws -> String {
        guard workspace == w, PassChatGPTStatus.validModel(model), text.utf8.count <= 8192 else { throw KelvinError.denied }
        let account = PassSIWCAccount.shared
        do {
            if account.status().confirmedModel != model { let verified = try await account.verify(preferred: model); guard verified == model else { throw PassChatGPTError(code: "MODEL_UNAVAILABLE") } }
            try Task.checkCancellation(); guard workspace == w else { throw KelvinError.wrongWorkspace }
            let result = try await account.ask(model: model, prompt: text, operation: requestID)
            try Task.checkCancellation(); guard workspace == w, result.operation == requestID.uuidString.lowercased(), result.confirmedModel == model, let reply = result.reply, !reply.isEmpty else { throw KelvinError.invalidResponse }
            try TrustEngine.rejectSecrets([reply], protectedValues: try await vault.protectedValues()); return reply
        } catch let error as PassChatGPTError { throw KelvinDirectSIWCFailure(error: error) }
    }
    func listVaultItems(workspace w:UUID) async throws -> [VaultItemSummary] { guard workspace == w else { throw KelvinError.wrongWorkspace }; return try vault.listItems(workspace:w) }
    func addVaultItem(workspace w:UUID, kind:VaultItem.Kind,title:String,username:String,secret:String) async throws {
        try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; try vault.addItem(VaultItem(workspace:w,kind:kind,title:title,username:username,secret:secret))
    }
    func revealVaultItem(_ id:UUID,workspace w:UUID) async throws -> String {
        try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; return try vault.revealItem(id,workspace:w)
    }
    func removeVaultItem(_ id:UUID,workspace w:UUID) async throws {
        try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; try vault.removeItem(id,workspace:w)
    }
    func listVaultDocuments(workspace w: UUID) throws -> [VaultDocumentSummary] {
        guard workspace == w else { throw KelvinError.wrongWorkspace }; return try vault.listDocuments(workspace: w)
    }
    func addVaultDocument(_ document: VaultDocument) async throws {
        try await AppleVault.authorizeManagement(); guard workspace == document.workspaceID else { throw KelvinError.wrongWorkspace }; try vault.addDocument(document)
    }
    func revealVaultDocument(_ id: UUID, workspace w: UUID) async throws -> VaultDocument {
        try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; return try vault.revealDocument(id, workspace: w)
    }
    func removeVaultDocument(_ id: UUID, workspace w: UUID) async throws {
        try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; try vault.removeDocument(id, workspace: w)
    }
}
