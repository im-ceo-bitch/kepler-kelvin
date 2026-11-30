import SwiftUI
import UniformTypeIdentifiers

@main struct KelvinApp: App {
    var body: some Scene { WindowGroup { RootView() } }
}
struct ArchiveDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .data] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { guard let d = configuration.file.regularFileContents else { throw KelvinError.invalidInput }; data = d }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
@MainActor final class AppState: ObservableObject {
    @Published var workspaces: [Workspace] = []
    @Published var conversations: [Conversation] = []
    @Published var memories: [MemoryRecord] = []
    @Published var workspace: UUID?
    @Published var conversation: UUID?
    @Published var status = ""
    @Published var busy = false
    private var store: MemoryStore?
    private let vault = AppleVault()
    private lazy var router = ModelRouter(client: ModelClient(broker: vault))
    private var run: Task<Void, Never>?
    func start() async { guard store == nil else { return }; do { let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true); let file = base.appendingPathComponent("Kelvin/memory-v1.enc"); store = try MemoryStore(file: file, cipher: vault.memoryCipher(existingStore: FileManager.default.fileExists(atPath: file.path))); guard let store else {return}; workspaces = await store.workspaces(); if workspaces.isEmpty { _ = try await store.createWorkspace("Personal"); workspaces = await store.workspaces() }; await select(workspaces.first!.id) } catch { status = error.localizedDescription } }
    func select(_ id: UUID) async { guard let store else {return}; workspace = id; conversation = nil; conversations = []; memories = []; do { let cs = try await store.conversations(id); let ms = try await store.records(id); guard workspace == id else {return}; conversations = cs; memories = ms; conversation = cs.first?.id } catch {status = error.localizedDescription} }
    func addWorkspace(_ name: String) async { guard let store else {return}; do {let w = try await store.createWorkspace(name); workspaces = await store.workspaces(); await select(w.id)} catch {status = error.localizedDescription} }
    func newChat() async { guard let store, let w = workspace else {return}; do {let c = try await store.createConversation(workspace: w, title: "Conversation"); let cs = try await store.conversations(w); if workspace == w {conversations = cs; conversation = c.id}} catch {status = error.localizedDescription} }
    func addMemory(_ text: String, share: Bool) async { guard let store, let w = workspace else {return}; do {try await store.add(MemoryRecord(workspaceID: w, category: .preferences, text: text, shareWithModels: share), workspace: w); await refresh(w)} catch {status = error.localizedDescription} }
    func editMemory(_ record: MemoryRecord, text: String, share: Bool) async {guard let store, let w = workspace else {return}; do {try await store.edit(record.id, workspace: w, text: text, confirmed: true, share: share); await refresh(w)} catch {status = error.localizedDescription}}
    func deleteMemory(_ id: UUID) async {guard let store, let w = workspace else {return}; do {try await store.delete(id, workspace: w); await refresh(w)} catch {status = error.localizedDescription}}
    private func refresh(_ w: UUID) async {guard let store else {return}; do {let cs = try await store.conversations(w); let ms = try await store.records(w); if workspace == w {conversations = cs; memories = ms}} catch {status = error.localizedDescription}}
    func saveKey(_ key: String, provider: Provider) {guard let w = workspace else {return}; do {try vault.set(key, ref: CredentialRef(workspace: w, provider: provider)); status = "Credential saved locally"} catch {status = error.localizedDescription}}
    func removeKey(_ provider: Provider) {guard let w = workspace else {return}; do {try vault.remove(CredentialRef(workspace: w, provider: provider)); status = "Credential removed"} catch {status = error.localizedDescription}}
    func send(_ text: String, config: ModelConfig) {guard let store, let w = workspace, let c = conversation, !busy, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {return}; busy = true; status = "Thinking"; run = Task { defer {busy = false; run = nil}; do {try await store.append(Message(role: .user, text: text), conversation: c, workspace: w); await refresh(w); let history = try await store.conversations(w).first{$0.id == c}?.messages ?? []; let context = try await store.records(w); let response = try await router.respond(conversation: c, workspace: w, models: [config], messages: Array(history.suffix(12)), context: context); try Task.checkCancellation(); try await store.append(Message(role: .assistant, text: response), conversation: c, workspace: w); status = "Completed"; await refresh(w)} catch is CancellationError { status = "Local request cancelled; provider execution not confirmed" } catch {status = Task.isCancelled ? "Local request cancelled; provider execution not confirmed" : error.localizedDescription} } }
    func stop() {guard busy else {return}; status = "Cancellation requested"; run?.cancel()}
    func exportMemory() async -> Data? {guard let store, let w = workspace else {return nil}; do {return try await store.export(workspace: w)} catch {status = error.localizedDescription; return nil}}
    func importMemory(_ data: Data) async {guard let store else {return}; do {let w = try await store.importArchive(data); workspaces = await store.workspaces(); await select(w.id)} catch {status = error.localizedDescription}}
}
