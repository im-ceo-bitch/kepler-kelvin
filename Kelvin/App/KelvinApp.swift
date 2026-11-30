import SwiftUI
import UniformTypeIdentifiers

@main struct KelvinApp: App {
    var body: some Scene { WindowGroup { RootView() } }
}
extension UTType { static let kelvinMemory = UTType(exportedAs: "com.kelvin.ac.memory", conformingTo: .json) }
struct ArchiveDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.kelvinMemory, .json, .data] }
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
    @Published var conversation: UUID? { didSet { if oldValue != conversation { status = conversation.flatMap { requestStatus[$0] } ?? "" } } }
    @Published var status = ""
    @Published private(set) var requestStatus: [UUID: String] = [:]
    @Published private(set) var streamingText: [UUID: String] = [:]
    @Published private(set) var runningIDs: Set<UUID> = []
    @Published private(set) var links: [MemoryLink] = []
    @Published private(set) var checkpoints: [ConversationRequest] = []
    @Published private(set) var discoveryQuestion: DiscoveryQuestion?
    var busy: Bool { conversation.map { runningIDs.contains($0) } ?? false }
    var activeCount: Int { runningIDs.count }
    var canRetry: Bool { !busy && checkpoints.contains { $0.conversationID == conversation && [.interrupted,.failed,.cancelled].contains($0.phase) } }
    var currentStream: String { conversation.flatMap { streamingText[$0] } ?? "" }
    private var store: MemoryStore?
    private let vault = AppleVault()
    private let native = NativeInference()
    private lazy var router = ModelRouter(client: ModelClient(broker: vault, native:native))
    @Published private(set) var localModelInstalled = false
    private var runs: [UUID: Task<Void, Never>] = [:]
    func start() async { guard store == nil else { return }; localModelInstalled = await native.installed(); do { let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true); let file = base.appendingPathComponent("Kelvin/memory-v1.enc"); store = try MemoryStore(file: file, cipher: vault.memoryCipher(existingStore: FileManager.default.fileExists(atPath: file.path))); guard let store else {return}; try await store.recoverInterruptedRequests(); workspaces = await store.workspaces(); if workspaces.isEmpty { _ = try await store.createWorkspace("Personal"); workspaces = await store.workspaces() }; await select(workspaces.first!.id) } catch { status = error.localizedDescription } }
    func select(_ id: UUID) async { guard let store else {return}; workspace = id; conversation = nil; conversations = []; memories = []; links = []; checkpoints = []; discoveryQuestion = nil; do { let snapshot = try await store.snapshot(id); guard workspace == id else {return}; apply(snapshot); conversation = snapshot.conversations.first?.id } catch {status = error.localizedDescription} }
    func addWorkspace(_ name: String) async { guard let store else {return}; do {let w = try await store.createWorkspace(name); workspaces = await store.workspaces(); await select(w.id)} catch {status = error.localizedDescription} }
    func newChat() async { guard let store, let w = workspace else {return}; do {let c = try await store.createConversation(workspace: w, title: "Conversation"); let cs = try await store.conversations(w); if workspace == w {conversations = cs; conversation = c.id}} catch {status = error.localizedDescription} }
    func addMemory(_ text: String, category: MemoryCategory = .preferences, share: Bool) async { guard let store, let w = workspace else {return}; do {try TrustEngine.rejectSecrets([text], protectedValues:try await vault.protectedValues()); try await store.add(MemoryRecord(workspaceID: w, category: category, text: text, shareWithModels: share), workspace: w); await refresh(w)} catch {status = error.localizedDescription} }
    func editMemory(_ record: MemoryRecord, text: String, share: Bool) async {guard let store, let w = workspace else {return}; do {try TrustEngine.rejectSecrets([text], protectedValues:try await vault.protectedValues()); try await store.edit(record.id, workspace: w, text: text, confirmed: true, share: share); await refresh(w)} catch {status = error.localizedDescription}}
    func deleteMemory(_ id: UUID) async {guard let store, let w = workspace else {return}; do {try await store.delete(id, workspace: w); await refresh(w)} catch {status = error.localizedDescription}}
    private func refresh(_ w: UUID) async {guard let store else {return}; do {let snapshot = try await store.snapshot(w); if workspace == w { apply(snapshot) }} catch {status = error.localizedDescription}}
    private func apply(_ snapshot:WorkspaceSnapshot) {
        conversations = snapshot.conversations; memories = snapshot.records; links = snapshot.links; checkpoints = snapshot.requests
        for request in snapshot.requests where request.phase == .interrupted && requestStatus[request.conversationID] == nil { requestStatus[request.conversationID] = "Interrupted request saved. Retry when ready." }
        updateDiscovery()
    }
    private func updateDiscovery() {
        guard let w = workspace else { discoveryQuestion = nil; return }
        let skipped = Set((UserDefaults.standard.stringArray(forKey: "kelvin.discovery.\(w)") ?? []).compactMap(MemoryCategory.init(rawValue:)))
        discoveryQuestion = DiscoveryEngine.next(workspace: w, records: memories, skipped: skipped)
    }
    func skipDiscovery() { guard let w = workspace, let q = discoveryQuestion else { return }; let key = "kelvin.discovery.\(w)"; UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: key) ?? []) + [q.category.rawValue], forKey: key); updateDiscovery() }
    func answerDiscovery(_ text: String) async { guard let store, let w = workspace, let q = discoveryQuestion else { return }; do { try TrustEngine.rejectSecrets([text], protectedValues:try await vault.protectedValues()); try await store.add(DiscoveryEngine.answer(q, text: text, workspace: w), workspace: w); await refresh(w) } catch { status = error.localizedDescription } }
    func addLink(from: UUID, to: UUID, relation: String) async { guard let store, let w = workspace else { return }; do { try TrustEngine.rejectSecrets([relation], protectedValues:try await vault.protectedValues()); try await store.link(.init(workspaceID:w,from:from,to:to,relation:relation),workspace:w); await refresh(w) } catch { status = error.localizedDescription } }
    func removeLink(_ id: UUID) async { guard let store, let w = workspace else { return }; do { try await store.unlink(id, workspace:w); await refresh(w) } catch { status = error.localizedDescription } }
    func saveKey(_ key: String, provider: Provider, endpoint: String? = nil) async { guard let w = workspace else {return}; do { try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; try vault.set(key, ref: CredentialRef(workspace: w, provider: provider, endpoint: endpoint)); status = "Credential saved locally" } catch {status = error.localizedDescription} }
    func removeKey(_ provider: Provider, endpoint: String? = nil) async { guard let w = workspace else {return}; do { try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; try vault.remove(CredentialRef(workspace: w, provider: provider, endpoint: endpoint)); status = "Credential removed" } catch {status = error.localizedDescription} }
    private func report(_ text: String, chat: UUID) { requestStatus[chat] = text; if conversation == chat { status = text } }
    @discardableResult func send(_ text: String, config: ModelConfig, policy: RoutingPolicy = RoutingPolicy()) -> Bool { launch(text: text, config:config,policy:policy,retry:false) }
    func retry(config:ModelConfig, policy:RoutingPolicy) { guard canRetry, let c = conversation, let text = conversations.first(where:{$0.id == c})?.messages.last?.text else { return }; _ = launch(text:text,config:config,policy:policy,retry:true) }
    private func launch(text:String, config:ModelConfig, policy:RoutingPolicy, retry:Bool) -> Bool {
        guard let store, let w = workspace, let c = conversation, !runningIDs.contains(c), runningIDs.count < 3, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let offline = LocalIntelligence.isLocalCommand(text); let candidates = (try? policy.candidates(primary: config)) ?? []; guard offline || !candidates.isEmpty else { status = "No authorized model"; return false }
        runningIDs.insert(c); report("Thinking", chat:c); streamingText[c] = ""
        runs[c] = Task { [weak self] in
            guard let self else { return }
            defer { runningIDs.remove(c); runs[c] = nil; streamingText[c] = nil }
            var request: ConversationRequest?
            do {
                try TrustEngine.rejectSecrets([text], protectedValues: try await vault.protectedValues())
                try Task.checkCancellation()
                if retry { request = try await store.resumeRequest(conversation:c,workspace:w) }
                else { request = try await store.beginRequest(Message(role:.user,text:text),conversation:c,workspace:w) }
                await refresh(w)
                let snapshot = try await store.snapshot(w)
                let history = snapshot.conversations.first{$0.id == c}?.messages ?? []
                let response: String
                if offline { response = try LocalIntelligence.execute(text, workspace:w, records:snapshot.records) }
                else { response = try await router.respond(conversation:c,workspace:w,models:candidates,messages:try ContextEngine.history(history),context:snapshot.records,onDelta:{ [weak self] delta in await self?.acceptDelta(delta,chat:c) }) }
                try Task.checkCancellation(); guard let request else { throw KelvinError.invalidInput }; try await store.finishRequest(request,response:.init(role:.assistant,text:response)); report("Completed",chat:c); await refresh(w)
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                if let request { do { try await store.failRequest(request,cancelled:cancelled) } catch { report("Could not persist request outcome; reopen Kelvin to recover.",chat:c); return } }
                report(cancelled ? "Local request cancelled; provider execution not confirmed" : "Request saved for retry: \(error.localizedDescription)",chat:c); await refresh(w)
            }
        }
        return true
    }
    private func acceptDelta(_ delta: String, chat: UUID) { guard runningIDs.contains(chat), requestStatus[chat] != "Cancellation requested" else { return }; streamingText[chat,default:""] += delta; report("Responding",chat:chat) }
    func stop() { guard let c = conversation, runningIDs.contains(c) else { return }; report("Cancellation requested",chat:c); runs[c]?.cancel() }
    func installLocalModel(_ file:URL, sha256:String) async { do { try await native.install(file:file,expectedSHA256:sha256); localModelInstalled = await native.installed(); status = "Verified local model imported" } catch { status = error.localizedDescription } }
    func removeLocalModel() async { do { try await native.remove(); localModelInstalled = false; status = "Local model removed" } catch { status = error.localizedDescription } }
    func connectCloud(origin:String,token:String) async {
        guard let w = workspace else { return }; do { try await AppleVault.authorizeManagement(); let account = try await AccountClient().account(origin:origin,token:token); try vault.setCloudSession(token,workspace:w,origin:origin); status = "Connected Cloudflare account: \(account.accountId)" } catch { status = error.localizedDescription }
    }
    func checkCloud(origin:String) async { guard let w = workspace else { return }; do { let account = try await AccountClient().account(origin:origin,token:vault.cloudSession(workspace:w,origin:origin)); status = "Verified account: \(account.accountId)" } catch { status = error.localizedDescription } }
    func disconnectCloud(origin:String,delete:Bool) async { guard let w = workspace else { return }; do { try await AppleVault.authorizeManagement(); let token = try vault.cloudSession(workspace:w,origin:origin); if delete { try await AccountClient().delete(origin:origin,token:token) } else { try await AccountClient().revoke(origin:origin,token:token) }; try vault.removeCloudSession(workspace:w,origin:origin); status = delete ? "Cloud account deleted" : "Cloud session revoked" } catch { status = error.localizedDescription } }
    func probeGateway(origin: String, token: String) async {
        guard let w = workspace else { return }; do { try await AppleVault.authorizeManagement(); let identity = try vault.gatewayIdentity(workspace:w,origin:origin); let version = try await GatewayProbe().check(origin:origin,bootstrapToken:token,identity:identity); status = "OpenClaw \(version) · authenticated read-only handshake" } catch { status = "Gateway connection not verified: \(error.localizedDescription)" }
    }
    func backupMemory() async { guard let data = await exportMemory() else { return }; do { let id = try await CloudMemoryBackup().upload(data); status = "iCloud backup ID: \(id.uuidString)" } catch { status = error.localizedDescription } }
    func restoreBackup(_ code:String) async { guard let id = UUID(uuidString:code) else { status = "Invalid backup ID"; return }; do { let data = try await CloudMemoryBackup().download(id); await importMemory(data) } catch { status = error.localizedDescription } }
    func deleteBackup(_ code:String) async { guard let id = UUID(uuidString:code) else { status = "Invalid backup ID"; return }; do { try await CloudMemoryBackup().delete(id); status = "iCloud backup deleted" } catch { status = error.localizedDescription } }
    func exportMemory() async -> Data? {guard let store, let w = workspace else {return nil}; do {let data = try await store.export(workspace:w); try TrustEngine.rejectSecrets(PortableMemory.texts(try PortableMemory.decode(data)), protectedValues:try await vault.protectedValues()); return data} catch {status = error.localizedDescription; return nil}}
    func importMemory(_ data: Data) async {guard let store else {return}; do {try TrustEngine.rejectSecrets(PortableMemory.texts(try PortableMemory.decode(data)),protectedValues:try await vault.protectedValues()); let w = try await store.importArchive(data); workspaces = await store.workspaces(); await select(w.id)} catch {status = error.localizedDescription}}
}
