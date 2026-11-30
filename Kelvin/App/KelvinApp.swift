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
struct RootView: View {
    @StateObject private var state = AppState()
    @State private var provider: Provider = .gemini
    @State private var model = ""
    @State private var key = ""
    @State private var prompt = ""
    @State private var name = ""
    @State private var memory = ""
    @State private var share = false
    @State private var edit: MemoryRecord?
    @State private var doc = ArchiveDocument(data: Data())
    @State private var exporting = false
    @State private var importing = false
    @State private var confirmExport = false
    var body: some View { NavigationStack { List {
        Section { HStack(spacing: 0) {Text("kelvin").font(.largeTitle.bold()); Text(".ac").font(.largeTitle.bold()).foregroundStyle(Color(red:34/255,green:197/255,blue:94/255))}; Text("Personal Intelligence").foregroundStyle(.secondary); Text(state.status).font(.caption) }
        Section("Workspace") { ForEach(state.workspaces) { w in Button {Task {await state.select(w.id)}} label: {HStack {Text(w.name); Spacer(); if state.workspace == w.id {Image(systemName:"checkmark")}}} }; TextField("New workspace", text: $name); Button("Create workspace") {let n = name; name = ""; Task {await state.addWorkspace(n)}} }
        Section("Model connection") {Picker("Provider", selection:$provider) {ForEach(Provider.allCases,id:\.self){Text($0.rawValue).tag($0)}}; TextField("Exact provider model ID",text:$model).autocorrectionDisabled(); SecureField("API key",text:$key); Button("Save key on device") {state.saveKey(key,provider:provider); key = ""}; Button("Remove key",role:.destructive){state.removeKey(provider)}; Text("Messages and explicitly shared relevant memories are sent to the selected provider.").font(.caption) }
        Section("Conversations") {Button("New conversation"){Task {await state.newChat()}}; ForEach(state.conversations){c in Button {state.conversation = c.id} label:{HStack{Text(c.title); Spacer(); if state.conversation == c.id {Image(systemName:"checkmark")}}}}; ForEach(state.conversations.first{$0.id == state.conversation}?.messages ?? []){m in VStack(alignment:.leading){Text(m.role.rawValue).font(.caption); Text(m.text)}}; TextField("Message",text:$prompt,axis:.vertical); Button("Send to provider") {let p = prompt; prompt = ""; state.send(p,config:ModelConfig(provider:provider,model:model))}.disabled(state.busy || state.conversation == nil || model.isEmpty || prompt.isEmpty); if state.busy {Button("Stop",role:.destructive){state.stop()}} }
        Section("Memory") {ForEach(state.memories){r in VStack(alignment:.leading){Text(r.text); Text(r.shareWithModels ? "Provider sharing allowed" : "Local only").font(.caption); HStack{Button("Edit"){edit = r; memory = r.text; share = r.shareWithModels}.buttonStyle(.borderless); Button("Delete",role:.destructive){Task{await state.deleteMemory(r.id)}}.buttonStyle(.borderless)}}}; TextField("Memory",text:$memory,axis:.vertical); Toggle("Allow relevant memory to be sent to models",isOn:$share); Button(edit == nil ? "Save memory" : "Save changes"){let t = memory; let s = share; let r = edit; edit = nil; memory = ""; share = false; Task {if let r {await state.editMemory(r,text:t,share:s)} else {await state.addMemory(t,share:s)}}}; Button("Export memory") {confirmExport = true}; Button("Import memory") {importing = true} }
    }.task {await state.start()}.navigationTitle("Kelvin").confirmationDialog("Export contains unencrypted conversations and memory. Save privately.",isPresented:$confirmExport,titleVisibility:.visible){Button("Export") {Task {if let d = await state.exportMemory(){doc = ArchiveDocument(data:d); exporting = true}}}}.fileExporter(isPresented:$exporting,document:doc,contentType:.json,defaultFilename:"memory.kelvin.json"){result in if case .failure(let e) = result {state.status = e.localizedDescription}}.fileImporter(isPresented:$importing,allowedContentTypes:[.json,.data]){result in do {let url = try result.get(); let access = url.startAccessingSecurityScopedResource(); defer{if access {url.stopAccessingSecurityScopedResource()}}; let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0; guard size <= 50_000_000 else {throw KelvinError.invalidInput}; let d = try Data(contentsOf:url); Task {await state.importMemory(d)}} catch {state.status = error.localizedDescription}} } }
}
