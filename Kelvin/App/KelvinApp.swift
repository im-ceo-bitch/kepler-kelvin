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
    var body: some Scene { WindowGroup { KelvinInterfaceHost().environment(\.locale, Locale(identifier: language == "ru" ? "ru" : "en")) } }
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
    private let vault = AppleVault()
    private var loading = false
    var activeCount: Int { busy ? 1 : 0 }
    var messages: [Message] { conversations.first { $0.id == conversation }?.messages ?? [] }
    var current: Conversation? { conversations.first { $0.id == conversation } }
    func start() async {
        guard store == nil, !loading else { return }; loading = true; defer { loading = false }
        do {
            let vault = self.vault
            let loaded = try await Task.detached(priority: .userInitiated) {
                let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let file = base.appendingPathComponent("Kelvin/memory-v1.enc")
                let cipher = try vault.memoryCipher(existingStore: FileManager.default.fileExists(atPath: file.path))
                return try MemoryStore(file: file, cipher: cipher)
            }.value
            store = loaded; workspaces = await loaded.workspaces()
            if workspaces.isEmpty { _ = try await loaded.createWorkspace("Personal"); workspaces = await loaded.workspaces() }
            if let first = workspaces.first { await select(first.id) }
        } catch { status = KelvinLanguage.text("Unable to open local memory") + ": " + error.localizedDescription }
    }
    func select(_ id: UUID) async {
        guard !busy, let store else { return }
        do { let chats = try await store.conversations(id); let records = try await store.records(id); workspace = id; conversations = chats; memories = records; conversation = chats.last(where: { $0.archived != true })?.id } catch { status = error.localizedDescription }
    }
    private func refresh(_ id: UUID) async throws {
        guard let store else { throw KelvinError.denied }; let chats = try await store.conversations(id); let records = try await store.records(id)
        guard workspace == id else { throw KelvinError.wrongWorkspace }; conversations = chats; memories = records
    }
    func addWorkspace(_ name: String) async {
        guard !busy, let store else { return }
        do { let w = try await store.createWorkspace(name); workspaces = await store.workspaces(); await select(w.id) } catch { status = error.localizedDescription }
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
        let history = useHistory ? messages.filter { PassCloudPrivacy.permits($0.text, secrets: secrets) && VaultIntent.detect($0.text) == nil } : []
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
