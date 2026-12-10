import SpyderCore
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import Contacts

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
    @Published private(set) var remoteRuns: [RemoteRun] = []
    @Published private(set) var remotePreviews: [UUID: String] = [:]
    var remoteActiveCount: Int { remoteRuns.filter { [.prepared,.submitting,.running,.stopping].contains($0.phase) }.count }
    @Published private(set) var localTasks: [LocalTask] = []
    @Published private(set) var skillLedger: LearningLedger?
    @Published private(set) var evolutionReport: EvolutionReport?
    private var evolutionRefreshID = UUID()
    private var semanticJob: Task<Void,Never>?
    private var semanticGeneration = UUID()
    private var localJobs: [UUID:Task<Void,Never>] = [:]
    private var localQueue: [LocalTask] = []
    private var remoteJobs: [UUID:Task<Void,Never>] = [:]
    @Published private(set) var telegramPairURL: URL?
    @Published private(set) var telegramRunning = false
    @Published private(set) var telegramStatus = ""
    private var telegramGeneration = UUID()
    private var telegramJob: Task<Void,Never>?
    private var telegramChallenge: String?
    private var telegramDeadline: Date?
    private func telegramOwnerKey(_ w: UUID) -> String { "kelvin.telegram.owner." + w.uuidString }
    private func telegramOffsetKey(_ w: UUID) -> String { "kelvin.telegram.offset." + w.uuidString }
    var telegramPaired: Bool { guard let w = workspace, (try? vault.telegramToken(workspace:w)) != nil else { return false }; return UserDefaults.standard.string(forKey:telegramOwnerKey(w)).flatMap(Int64.init) != nil }
    @Published private(set) var officialTelegramURL: URL?
    @Published private(set) var officialTelegramStatus = ""
    func officialTelegram(_ operation: String) async {
        guard let w = workspace else { return }
        let origin = "https://api.kelvin.ac"
        do {
            try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }
            let token = try vault.cloudSession(workspace:w,origin:origin); let client = AccountClient()
            if operation == "pair" { let link = try await client.pairTelegram(origin:origin,token:token); guard workspace == w else { return }; officialTelegramURL = link.url; officialTelegramStatus = "Open the link and tap Start within five minutes. Then check the connection." }
            else { let linked = try await client.telegramLinked(origin:origin,token:token,unlink:operation == "unlink"); guard workspace == w else { return }; if linked || operation == "unlink" { officialTelegramURL = nil }; officialTelegramStatus = linked ? "Account linked. Message execution needs the official runtime." : "Not linked." }
        } catch { if workspace == w { officialTelegramStatus = "Official connection unavailable. A provisioned Kelvin account and deployed bot are required." } }
    }
    func connectPersonalTelegram(_ token: String) async {
        guard let w = workspace, TelegramBotClient.validToken(token), !telegramRunning else { return }
        do {
            try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }
            let bot = try await TelegramBotClient().verify(token:token); guard workspace == w else { throw KelvinError.wrongWorkspace }
            // A random, expiring owner challenge; previously queued messages cannot predict it.
            let challenge = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased() + UUID().uuidString.replacingOccurrences(of:"-",with:"").prefix(16).lowercased()
            try vault.setTelegramToken(token,workspace:w); UserDefaults.standard.removeObject(forKey:telegramOwnerKey(w)); UserDefaults.standard.removeObject(forKey:telegramOffsetKey(w))
            telegramChallenge = challenge; telegramDeadline = Date().addingTimeInterval(300); telegramPairURL = URL(string:"https://t.me/\(bot.username)?start=\(challenge)")
            telegramStatus = "Open your bot, tap Start, then return here and confirm pairing. The link expires in five minutes."
        } catch { telegramStatus = "Could not connect this bot. Check its access, and use a bot without a webhook." }
    }
    func pauseTelegram() { telegramGeneration = UUID(); telegramJob?.cancel(); telegramJob = nil; telegramRunning = false }
    func disconnectPersonalTelegram() async {
        guard let w = workspace else { return }; pauseTelegram()
        do { try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; try vault.removeTelegramToken(workspace:w); UserDefaults.standard.removeObject(forKey:telegramOwnerKey(w)); UserDefaults.standard.removeObject(forKey:telegramOffsetKey(w)); telegramPairURL = nil; telegramChallenge = nil; telegramDeadline = nil; telegramStatus = "Disconnected on this device. Revoke the bot token in BotFather if necessary." } catch { telegramStatus = "Disconnect not authorized." }
    }
    func startTelegram() {
        guard let w = workspace, telegramJob == nil, let token = try? vault.telegramToken(workspace:w), telegramPaired || (telegramDeadline.map{$0 > Date()} == true && telegramChallenge != nil) else { telegramStatus = "Pair a bot first."; return }
        let generation = UUID(); telegramGeneration = generation; telegramRunning = true; telegramStatus = "Listening while Kelvin is open."
        telegramJob = Task { [weak self] in
            guard let self else { return }
            defer { if telegramGeneration == generation { telegramRunning = false; telegramJob = nil } }
            let client = TelegramBotClient(); var offset = UserDefaults.standard.string(forKey:telegramOffsetKey(w)).flatMap(Int64.init)
            do {
                _ = try await client.verify(token:token)
                while !Task.isCancelled, telegramGeneration == generation, workspace == w {
                    if !telegramPaired && telegramDeadline.map({$0 > Date()}) != true { telegramStatus = "Pairing expired. Connect again."; return }
                    let updates = try await client.updates(token:token,offset:offset)
                    for update in updates {
                        try Task.checkCancellation(); guard telegramGeneration == generation, workspace == w else { return }
                        offset = update.id + 1; UserDefaults.standard.set(String(update.id + 1),forKey:telegramOffsetKey(w))
                        guard let owner = update.owner, let text = update.text else { continue }
                        if !telegramPaired, let challenge = telegramChallenge, telegramDeadline.map({$0 > Date()}) == true, TelegramBotClient.pairedOwner(update,challenge:challenge) == owner {
                            UserDefaults.standard.set(String(owner),forKey:telegramOwnerKey(w)); telegramChallenge = nil; telegramDeadline = nil; telegramPairURL = nil; telegramStatus = "Paired. Private messages are answered while Kelvin is open."; try await client.send(token:token,owner:owner,text:"Kelvin is connected. I can reply while the app is open. Do not send passwords or private documents here."); continue
                        }
                        guard telegramPaired, UserDefaults.standard.string(forKey:telegramOwnerKey(w)) == String(owner), !text.hasPrefix("/"), !text.isEmpty else { continue }
                        let secrets = try await vault.protectedValues()
                        if VaultIntent.detect(text) != nil || (try? TrustEngine.rejectSecrets([text],protectedValues:secrets)) == nil { try await client.send(token:token,owner:owner,text:"Open Kelvin on your device for protected operations."); continue }
                        let messages = [Message(role:.user,text:String(text.prefix(2000)))]; var response: String?
                        if KelvinBasicModel.appleAvailable { response = try? await KelvinBasicModel.appleReply(messages:messages,memory:[]) }
                        if response == nil, localModelInstalled, activeCount == 0 { response = try? await native.generate(messages:messages,memory:[],voice:false,onDelta:nil) }
                        try Task.checkCancellation(); guard telegramGeneration == generation, workspace == w else { return }
                        let answer = String((response ?? "Open Kelvin to continue this conversation. Private conversational intelligence is not currently available.").prefix(2000))
                        try TrustEngine.rejectSecrets([answer],protectedValues:try await vault.protectedValues()); try await client.send(token:token,owner:owner,text:answer)
                    }
                    try await Task.sleep(for:.milliseconds(300))
                }
            } catch { if telegramGeneration == generation && !Task.isCancelled { telegramStatus = "Bot connection interrupted. Resume explicitly. No message was automatically resent." } }
        }
    }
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
    @Published private(set) var basicDownloadProgress: Double? = nil
    @Published private(set) var basicDownloadStatus = ""
    private var basicDownload: Task<Void, Never>?
    var hasConversationalBasic: Bool { localModelInstalled || KelvinBasicModel.appleAvailable }
    func cancelBasicDownload() { basicDownload?.cancel() }
    func downloadBasic() {
        guard basicDownload == nil, !localModelInstalled, activeCount == 0 else { return }
        guard LocalModelLimits.maximumBytes(physicalMemory: ProcessInfo.processInfo.physicalMemory) >= UInt64(KelvinBasicModel.maximumDownloadBytes) else { basicDownloadStatus = "This device does not have enough memory for the downloadable model."; return }
        basicDownloadProgress = 0; basicDownloadStatus = "Downloading private intelligence…"
        basicDownload = Task { [weak self] in
            guard let self else { return }
            defer { basicDownload = nil; basicDownloadProgress = nil }
            do {
                let delegate = BasicDownloadDelegate { [weak self] value in Task { @MainActor in if self?.basicDownload != nil { self?.basicDownloadProgress = value } } }
                let configuration = URLSessionConfiguration.ephemeral; configuration.httpShouldSetCookies = false; configuration.urlCache = nil; configuration.timeoutIntervalForResource = 3600
                let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil); defer { session.invalidateAndCancel() }
                let (file, response) = try await session.download(from: KelvinBasicModel.url)
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation(); guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw KelvinError.invalidResponse }
                basicDownloadStatus = "Verifying downloaded model…"
                try await native.install(file: file, expectedSHA256: KelvinBasicModel.sha256)
                localModelInstalled = await native.installed(); basicDownloadStatus = "Private conversational intelligence ready."
            } catch { basicDownloadStatus = Task.isCancelled ? "Download cancelled." : "Download or verification failed. Try again on Wi-Fi." }
        }
    }
    private var runs: [UUID: Task<Void, Never>] = [:]
    func start() async {
        guard store == nil else { return }
        localModelInstalled = await native.installed()
        do {
            let vault = self.vault
            let loaded = try await Task.detached(priority: .userInitiated) {
                let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let file = base.appendingPathComponent("Kelvin/memory-v1.enc")
                let cipher = try vault.memoryCipher(existingStore: FileManager.default.fileExists(atPath: file.path))
                return try MemoryStore(file: file, cipher: cipher)
            }.value
            store = loaded
            try await loaded.recoverInterruptedRequests()
            try await loaded.recoverRemoteRuns()
            try await loaded.recoverLocalTasks()
            workspaces = await loaded.workspaces()
            if workspaces.isEmpty { _ = try await loaded.createWorkspace("Personal"); workspaces = await loaded.workspaces() }
            if let first = workspaces.first { await select(first.id) }
        } catch { status = "Unable to open local memory: \(error.localizedDescription)" }
    }
    func select(_ id: UUID) async { guard let store else {return}; cancelSemanticLearning(); pauseTelegram(); telegramPairURL = nil; telegramChallenge = nil; telegramDeadline = nil; telegramStatus = ""; officialTelegramURL = nil; officialTelegramStatus = ""; workspace = id; conversation = nil; conversations = []; memories = []; links = []; checkpoints = []; remoteRuns = []; remotePreviews = [:]; localTasks = []; skillLedger = nil; evolutionReport = nil; evolutionRefreshID = UUID(); discoveryQuestion = nil; do { let snapshot = try await store.snapshot(id); guard workspace == id else {return}; apply(snapshot); conversation = snapshot.conversations.first?.id; await refreshRemote(id); await refreshLocal(id) } catch {status = error.localizedDescription} }
    func addWorkspace(_ name: String) async { guard let store else {return}; do {let w = try await store.createWorkspace(name); workspaces = await store.workspaces(); await select(w.id)} catch {status = error.localizedDescription} }
    func newChat() async { guard let store, let w = workspace else {return}; do {let c = try await store.createConversation(workspace: w, title: "Conversation"); let cs = try await store.conversations(w); if workspace == w {conversations = cs; conversation = c.id}} catch {status = error.localizedDescription} }
    func updateChat(_ c: Conversation, title: String? = nil, pinned: Bool? = nil, archived: Bool? = nil) async {
        guard let store, let w = workspace, c.workspaceID == w else { return }
        do { if let title { try TrustEngine.rejectSecrets([title], protectedValues: try await vault.protectedValues()) }; try await store.updateConversation(c.id, workspace: w, title: title, pinned: pinned, archived: archived); await refresh(w) } catch { status = error.localizedDescription }
    }
    func deleteChat(_ c: Conversation) async {
        guard let store, let w = workspace, c.workspaceID == w, !runningIDs.contains(c.id) else { return }
        do { try await store.deleteConversation(c.id, workspace: w); requestStatus[c.id] = nil; if conversation == c.id { conversation = nil }; await refresh(w) } catch { status = error.localizedDescription }
    }
    func branchChat(_ c: Conversation, through message: Message) async {
        guard let store, let w = workspace, c.workspaceID == w else { return }
        do { let branch = try await store.branchConversation(c.id, through: message.id, workspace: w); await refresh(w); if workspace == w { conversation = branch.id } } catch { status = error.localizedDescription }
    }
    // Live engineering surface: only one reviewed record, never Vault contents.
    func liveMemoryChoices(_ w: UUID?) -> [String] {
        guard let w, workspace == w else { return [] }
        return Array(Set(memories.filter { $0.workspaceID == w && $0.confirmed && $0.shareWithModels && $0.text.utf8.count <= 2000 }.map(\.text))).sorted().prefix(30).map { $0 }
    }
    func authorizeLiveMemory(_ text: String, workspace w: UUID?) async -> Bool {
        guard let w, workspace == w, let store else { return false }
        do {
            let records=try await store.snapshot(w).records
            guard let record=records.first(where: { $0.text == text && $0.workspaceID == w && $0.confirmed && $0.shareWithModels }), text.utf8.count <= 2000,
                  !records.contains(where: { !$0.confirmed && $0.learningBaseID == record.id && $0.learningBaseUpdatedAt == record.updatedAt }) else { return false }
            try TrustEngine.validateContext(workspace:w,records:[record],messages:[],protectedValues:try await vault.protectedValues())
            return workspace == w && memories.contains(where: { $0.id == record.id && $0.text == text && $0.confirmed && $0.shareWithModels })
        } catch { return false }
    }
    func saveLiveMemory(_ text: String, workspace w: UUID?) async -> Bool {
        guard let w, workspace == w, let store, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, text.utf8.count <= 4000, VaultIntent.detect(text) == nil else { return false }
        do {
            try TrustEngine.rejectSecrets([text],protectedValues:try await vault.protectedValues())
            guard workspace == w else { return false }
            try await store.add(MemoryRecord(workspaceID:w,category:.episodic,text:text,source:"live/user-reviewed",shareWithModels:false),workspace:w)
            await refresh(w);return true
        } catch { return false }
    }
    func addMemory(_ text: String, category: MemoryCategory = .preferences, share: Bool) async { guard let store, let w = workspace else {return}; do {try TrustEngine.rejectSecrets([text], protectedValues:try await vault.protectedValues()); try await store.add(MemoryRecord(workspaceID: w, category: category, text: text, shareWithModels: share), workspace: w); await refresh(w)} catch {status = error.localizedDescription} }
    func editMemory(_ record: MemoryRecord, text: String, share: Bool) async {guard let store, let w = workspace else {return}; do {try TrustEngine.rejectSecrets([text], protectedValues:try await vault.protectedValues()); try await store.edit(record.id, workspace: w, text: text, confirmed: true, share: share, expectedUpdatedAt: record.updatedAt); await refresh(w)} catch {status = error.localizedDescription}}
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
    @discardableResult func saveKey(_ key: String, provider: Provider, endpoint: String? = nil) async -> Bool { guard let w = workspace else {return false}; do { try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; try vault.set(key, ref: CredentialRef(workspace: w, provider: provider, endpoint: endpoint)); status = "Credential saved locally"; return true } catch {status = error.localizedDescription; return false} }
    func removeKey(_ provider: Provider, endpoint: String? = nil) async { guard let w = workspace else {return}; do { try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; try vault.remove(CredentialRef(workspace: w, provider: provider, endpoint: endpoint)); status = "Credential removed" } catch {status = error.localizedDescription} }
    func availableModels(_ provider: Provider, enteredKey: String) async throws -> [String] {
        guard let w = workspace else { throw KelvinError.wrongWorkspace }
        let secret: String
        if enteredKey.isEmpty { secret = try await vault.credential(CredentialRef(workspace:w,provider:provider)) } else { secret = enteredKey }
        let result = try await ProviderCatalog().models(provider:provider,key:secret); guard workspace == w else { throw KelvinError.wrongWorkspace }; return result
    }
    private func report(_ text: String, chat: UUID) { requestStatus[chat] = text; if conversation == chat { status = text } }
    @discardableResult func send(_ text: String, config: ModelConfig, policy: RoutingPolicy = RoutingPolicy(), basic: Bool = false, voice: Bool = false, subscriptionModel: String? = nil) -> Bool { launch(text: text, config:config,policy:policy,retry:false,basic:basic,voice:voice,subscriptionModel:subscriptionModel) }
    func retry(config:ModelConfig, policy:RoutingPolicy, basic:Bool = false) { guard canRetry, let c = conversation, let text = conversations.first(where:{$0.id == c})?.messages.last?.text else { return }; _ = launch(text:text,config:config,policy:policy,retry:true,basic:basic) }
    static func isMacCommand(_ text:String) -> Bool { text.trimmingCharacters(in:.whitespacesAndNewlines).lowercased().hasPrefix("/mac ") }
    private static func macURL(_ raw:String) throws -> URL {
        guard var c=URLComponents(string:raw),c.scheme=="https",let host=c.host,host.hasSuffix(".ts.net"),c.user==nil,c.password==nil,c.query==nil,c.fragment==nil,c.path.isEmpty || c.path=="/",c.port==nil || c.port==443 else { throw KelvinError.invalidInput }
        c.path="/v1/kelvin/command"; guard let url=c.url else { throw KelvinError.invalidInput };return url
    }
    /// Native specialist requests are explicit owner actions, subject to the same secret boundary as the main chat.
    func validateAgentOutbound(_ texts: [String], workspace expected: UUID, pairing: String) async throws {
        guard workspace == expected else { throw KelvinError.wrongWorkspace }
        guard !texts.isEmpty else { return }
        let protected = try await vault.protectedValues()
        guard workspace == expected else { throw KelvinError.wrongWorkspace }
        try TrustEngine.rejectSecrets(texts, protectedValues: protected + [pairing])
        guard !texts.contains(where: { VaultIntent.detect($0) != nil }) else { throw KelvinError.denied }
    }
    func pairMac(origin:String,token:String) async {
        guard let w=workspace else{return};do { _=try Self.macURL(origin);try await AppleVault.authorizeManagement();guard workspace==w else{throw KelvinError.wrongWorkspace};try vault.setMacPair(token,workspace:w);UserDefaults.standard.set(origin,forKey:"kelvin.mac.origin.\(w.uuidString)");status="Mac pairing saved; send /mac /runtime to verify connection." } catch {status=error.localizedDescription}
    }
    func unpairMac() async { guard let w=workspace else{return};do{try await AppleVault.authorizeManagement();guard workspace==w else{throw KelvinError.wrongWorkspace};try vault.removeMacPair(workspace:w);UserDefaults.standard.removeObject(forKey:"kelvin.mac.origin.\(w.uuidString)");status="Mac pairing removed locally; revoke it on the Mac too."}catch{status=error.localizedDescription} }
    private func macCommand(_ text:String,workspace w:UUID,requestID:UUID) async throws -> String {
        guard let origin=UserDefaults.standard.string(forKey:"kelvin.mac.origin.\(w.uuidString)") else {throw KelvinError.noCredential}
        let url=try Self.macURL(origin), token=try vault.macPair(workspace:w)
        let command=String(text.trimmingCharacters(in:.whitespacesAndNewlines).dropFirst(5));guard !command.isEmpty,command.utf8.count<=4000 else{throw KelvinError.invalidInput}
        var req=URLRequest(url:url);req.httpMethod="POST";req.setValue("application/json",forHTTPHeaderField:"Content-Type");req.setValue("Bearer "+token,forHTTPHeaderField:"Authorization");req.httpBody=try JSONSerialization.data(withJSONObject:["workspace":w.uuidString.lowercased(),"id":requestID.uuidString.lowercased(),"text":command])
        let (data,code)=try await URLTransport().send(req);guard code==200 else{throw KelvinError.http(code)}
        guard data.count<=100_000,let obj=try JSONSerialization.jsonObject(with:data) as? [String:Any],obj["route"] as? String=="local" else{throw KelvinError.invalidResponse}
        if let id=obj["job_id"] as? Int {return "Mac Runtime accepted job \(id). Check /mac /job \(id) for verified completion."}
        let out=try JSONSerialization.data(withJSONObject:obj,options:[.prettyPrinted,.sortedKeys]);return String(decoding:out,as:UTF8.self)
    }
    private func launch(text:String, config:ModelConfig, policy:RoutingPolicy, retry:Bool, basic:Bool, voice:Bool = false, subscriptionModel:String? = nil) -> Bool {
        guard let store, let w = workspace, let c = conversation, !runningIDs.contains(c), runningIDs.count < 3, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard VaultIntent.detect(text) == nil else { status = "Use the protected Vault for this request."; return false }
        let mac = Self.isMacCommand(text); let offline = mac || basic || conversations.first(where: { $0.id == c })?.localOnly == true || LocalIntelligence.isLocalCommand(text); let candidates = (try? policy.candidates(primary: config)) ?? []; guard offline || subscriptionModel != nil || !candidates.isEmpty else { status = "No authorized model"; return false }
        cancelSemanticLearning()
        let learningEnabled = UserDefaults.standard.bool(forKey: "kelvin.understanding.learningEnabled")
        runningIDs.insert(c); report("Thinking", chat:c); streamingText[c] = ""
        runs[c] = Task { [weak self] in
            guard let self else { return }
            defer { runningIDs.remove(c); runs[c] = nil; streamingText[c] = nil }
            var request: ConversationRequest?
            do {
                let protectedValues = try await vault.protectedValues()
                try TrustEngine.rejectSecrets([text], protectedValues: protectedValues)
                try Task.checkCancellation()
                var taughtRequest: (phrase:String,input:String)?
                if offline {
                    try await store.markConversationLocal(c, workspace:w)
                    if !mac && !LocalIntelligence.isLocalCommand(text) {
                        taughtRequest = try await store.learningLedger(workspace:w).matchTaughtRequest(text)
                    }
                }
                if retry { request = try await store.resumeRequest(conversation:c,workspace:w) }
                else { request = try await store.beginRequest(Message(role:.user,text:text),conversation:c,workspace:w,learningEnabled:learningEnabled && !mac && !LocalIntelligence.isLocalCommand(text) && taughtRequest == nil,protectedValues:protectedValues) }
                await refresh(w)
                let snapshot = try await store.snapshot(w)
                let history = snapshot.conversations.first{$0.id == c}?.messages ?? []
                let response: String
                var proposedTask: LocalTask?
                var intentEdit = false
                if mac { guard let request else {throw KelvinError.invalidInput}; response = try await macCommand(text,workspace:w,requestID:request.id) }
                else if LearningCommand.recognizes(text) {
                    guard let request else { throw KelvinError.invalidInput }
                    switch try LearningCommand.parse(text) {
                    case .catalog: response = "Local operation catalog:\n" + LearningOperation.allCases.map(\.rawValue).joined(separator:", ") + "\nUse Activity to compose and learn a workflow."
                    case .list:
                        let ledger = try await store.learningLedger(workspace:w)
                        let items = ledger.revisions.filter{$0.status == .active}
                        let active = items.isEmpty ? "No activated skills in this workspace. Open Activity to learn one." : items.map{"\($0.plan.name) v\($0.version) · \($0.plan.description)"}.joined(separator:"\n")
                        let drafts = ledger.recoveryDrafts.map { "/learn \($0.name) \($0.description)" }.joined(separator: "\n")
                        response = drafts.isEmpty ? active : active + "\n\nRecovered skill drafts (inactive; fresh training and approval required):\n" + drafts + "\nUse one command followed by a new sample on a separate line."
                    case .evolution:
                        response = try await store.evolutionReport(workspace:w).summary
                    case .intents:
                        let ledger = try await store.learningLedger(workspace:w)
                        response = ledger.learnedIntents.isEmpty ? "No taught intents. Use /bind skill-name followed by a newline and the intent phrase." : ledger.learnedIntents.map { item in
                            let revision = ledger.revisions.first{$0.id == item.revisionID}
                            return "\(item.phrase) → \(revision?.plan.name ?? "unavailable") · \(revision?.status.rawValue ?? "unavailable")"
                        }.joined(separator:"\n")
                    case .bind:
                        intentEdit = true; response = "Intent saved locally for this exact active skill revision. Use /route, the phrase and input on separate lines. Each execution still requires approval."
                    case .unbind:
                        intentEdit = true; response = "Intent removed from local routing."
                    case .route(let phrase,let input):
                        proposedTask = try await store.routedTask(phrase:phrase,input:input,workspace:w,id:request.id)
                        response = "Prepared the exact taught intent's active skill. Review and approve in Activity. No model or network call was made."
                    case .teach(let plan,let input):
                        proposedTask = try LocalTask(workspace:w,skill:.learning(plan:plan,input:input,revision:nil),id:request.id)
                        response = "Prepared local training run for \(plan.name). Review and approve in Activity. No model or network call was made."
                    case .reuse(let name,let input):
                        proposedTask = try await store.learnedTask(name:name,input:input,workspace:w,id:request.id)
                        response = "Prepared learned skill \(name). Review and approve in Activity. No model or network call was made."
                    }
                }
                else if text.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("/github") {
                    guard let request else { throw KelvinError.invalidInput }
                    let skill = try LocalSkill.command(text); proposedTask = try LocalTask(workspace:w,skill:skill,id:request.id)
                    response = "Prepared a read-only GitHub workflow check for \(skill.title). Open Activity to approve execution. No network request has been sent."
                }
                else if let taughtRequest {
                    guard let request else { throw KelvinError.invalidInput }
                    proposedTask = try await store.routedTask(phrase:taughtRequest.phrase,input:taughtRequest.input,workspace:w,id:request.id)
                    response = "Recognized your taught intent locally. Review and approve the selected skill in Activity."
                }
                else if offline {
                    if LocalIntelligence.isLocalCommand(text) { response = try LocalIntelligence.execute(text, workspace:w, records:snapshot.records) }
                    else {
                        let fallback = LocalIntelligence.basicReply(text, workspace:w, records:snapshot.records, history:history, language:UserDefaults.standard.string(forKey:"kelvin.voice.language"), humor:UserDefaults.standard.object(forKey:"kelvin.voice.humor") as? Double ?? 0.55)
                        let turns = (try? ContextEngine.history(history, byteBudget: 3500)) ?? [Message(role:.user,text:String(text.prefix(1000)))]
                        let localMemory = Array(snapshot.records.filter { $0.confirmed && $0.workspaceID == w && $0.text.utf8.count <= 500 }.sorted { $0.updatedAt > $1.updatedAt }.prefix(8))
                        try TrustEngine.rejectSecrets(turns.map(\.text) + localMemory.map(\.text), protectedValues: protectedValues)
                        var answer: String?
                        if KelvinBasicModel.appleAvailable { answer = try? await KelvinBasicModel.appleReply(messages: turns, memory: localMemory, voice: voice) }
                        try Task.checkCancellation()
                        if answer == nil && localModelInstalled { answer = try? await native.generate(messages: turns, memory: localMemory, voice: voice, onDelta: nil) }
                        try Task.checkCancellation()
                        let candidate = answer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if candidate.isEmpty { response = fallback }
                        else { try TrustEngine.rejectSecrets([candidate], protectedValues: try await vault.protectedValues()); response = candidate }
                    }
                }
                else if let subscriptionModel { guard let request else { throw KelvinError.invalidInput }; response = try await chatGPTReply(text,model:subscriptionModel,workspace:w,requestID:request.id) }
                else if voice { response = try await router.respond(conversation:c,workspace:w,models:candidates,messages:try ContextEngine.history(history),context:snapshot.records,voice:true) }
                else { response = try await router.respond(conversation:c,workspace:w,models:candidates,messages:try ContextEngine.history(history),context:snapshot.records,onDelta:{ [weak self] delta in await self?.acceptDelta(delta,chat:c) }) }
                try Task.checkCancellation(); guard let request else { throw KelvinError.invalidInput }; let parsed = voice && !mac ? KelvinTone.extract(response) : (text: response, tone: nil as KelvinTone?); guard !parsed.text.isEmpty else { throw KelvinError.invalidResponse }; try await store.finishRequest(request,response:.init(role:.assistant,text:parsed.text,voiceTone:parsed.tone),proposedTask:proposedTask,applyIntentEdit:intentEdit,protectedValues:protectedValues); if proposedTask != nil || intentEdit { await refreshLocal(w) }; report("Completed",chat:c); await refresh(w)
                if learningEnabled, !mac, proposedTask == nil, !intentEdit, taughtRequest == nil, !LocalIntelligence.isLocalCommand(text) { scheduleSemanticLearning(request) }
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                if let request { do { try await store.failRequest(request,cancelled:cancelled) } catch { report("Could not persist request outcome; reopen Kelvin to recover.",chat:c); return } }
                report(cancelled ? "Local request cancelled; provider execution not confirmed" : "Request saved for retry: \(error.localizedDescription)",chat:c); await refresh(w)
            }
        }
        return true
    }
    func cancelSemanticLearning() {
        semanticGeneration = UUID(); semanticJob?.cancel(); semanticJob = nil
    }
    private func scheduleSemanticLearning(_ request:ConversationRequest) {
        guard let store, workspace == request.workspaceID, localModelInstalled, semanticJob == nil, runningIDs.count <= 1,
              UserDefaults.standard.bool(forKey:"kelvin.understanding.learningEnabled"),
              UserDefaults.standard.bool(forKey:"kelvin.understanding.semanticEnabled") else { return }
        let generation = UUID(); semanticGeneration = generation
        semanticJob = Task(priority:.utility) { [weak self] in
            guard let self else { return }
            defer { if semanticGeneration == generation { semanticJob = nil } }
            do {
                let message = try await store.completedSemanticSource(request)
                let protected = try await vault.protectedValues()
                guard let output = try await SemanticLearning.classify(message,native:native,protectedValues:protected) else { return }
                try Task.checkCancellation()
                let currentProtected = try await vault.protectedValues()
                guard workspace == request.workspaceID, semanticGeneration == generation,
                      UserDefaults.standard.bool(forKey:"kelvin.understanding.learningEnabled"),
                      UserDefaults.standard.bool(forKey:"kelvin.understanding.semanticEnabled") else { return }
                if try await store.applySemanticLearning(output,request:request,protectedValues:protected + currentProtected) { await refresh(request.workspaceID) }
            } catch { /* Optional enrichment: no retry, no cloud fallback, no fabricated memory. */ }
        }
    }
    private func acceptDelta(_ delta: String, chat: UUID) { guard runningIDs.contains(chat), requestStatus[chat] != "Cancellation requested" else { return }; streamingText[chat,default:""] += delta; report("Responding",chat:chat) }
    func stop() { if let c = conversation { stop(c) } }
    func stop(_ c: UUID) { guard runningIDs.contains(c) else { return }; report("Cancellation requested",chat:c); runs[c]?.cancel() }
    func installLocalModel(_ file:URL, sha256:String) async { cancelSemanticLearning(); do { try await native.install(file:file,expectedSHA256:sha256); localModelInstalled = await native.installed(); status = "Verified local model imported" } catch { status = error.localizedDescription } }
    func removeLocalModel() async { cancelSemanticLearning(); do { try await native.remove(); localModelInstalled = false; status = "Local model removed" } catch { status = error.localizedDescription } }
    func connectCloud(origin:String,token:String) async {
        guard let w = workspace else { return }; do { try await AppleVault.authorizeManagement(); let account = try await AccountClient().account(origin:origin,token:token); try vault.setCloudSession(token,workspace:w,origin:origin); status = "Connected Cloudflare account: \(account.accountId)" } catch { status = error.localizedDescription }
    }
    func businessPairCode() async throws -> BusinessPairCode {
        guard let w = workspace else { throw KelvinError.wrongWorkspace }
        try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }
        let origin = "https://api.kelvin.ac"
        let value = try await AccountClient().businessPair(origin:origin,token:vault.cloudSession(workspace:w,origin:origin))
        guard workspace == w else { throw KelvinError.wrongWorkspace }; return value
    }
    func revokeBusinessClients() async throws {
        guard let w = workspace else { throw KelvinError.wrongWorkspace }
        try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }
        let origin = "https://api.kelvin.ac"
        try await AccountClient().revokeBusiness(origin:origin,token:vault.cloudSession(workspace:w,origin:origin))
    }
    func checkCloud(origin:String) async { guard let w = workspace else { return }; do { let account = try await AccountClient().account(origin:origin,token:vault.cloudSession(workspace:w,origin:origin)); status = "Verified account: \(account.accountId)" } catch { status = error.localizedDescription } }
    func disconnectCloud(origin:String,delete:Bool) async { guard let w = workspace else { return }; do { try await AppleVault.authorizeManagement(); let token = try vault.cloudSession(workspace:w,origin:origin); if delete { try await AccountClient().delete(origin:origin,token:token) } else { try await AccountClient().revoke(origin:origin,token:token) }; try vault.removeCloudSession(workspace:w,origin:origin); status = delete ? "Cloud account deleted" : "Cloud session revoked" } catch { status = error.localizedDescription } }
    private func refreshLocal(_ w: UUID) async {
        guard let store, workspace == w else { return }
        let generation = UUID(); evolutionRefreshID = generation
        do {
            let rows = try await store.localTasks(workspace:w)
            let ledger = try await store.learningLedger(workspace:w)
            guard workspace == w, evolutionRefreshID == generation else { return }
            localTasks = rows.sorted{$0.createdAt > $1.createdAt}; skillLedger = ledger
            evolutionReport = nil
            let report = try await store.evolutionReport(workspace:w)
            if workspace == w && evolutionRefreshID == generation && !Task.isCancelled { evolutionReport = report }
        } catch { if workspace == w && evolutionRefreshID == generation { status = "Local task journal unavailable" } }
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
    func hasSavedAccess(_ provider: Provider, workspace w: UUID) -> Bool {
        guard workspace == w else { return false }; return vault.hasCredential(CredentialRef(workspace: w, provider: provider))
    }
    var expressiveVoiceID: String? {
        guard let w = workspace, let id = UserDefaults.standard.string(forKey: "kelvin.voice.expressive." + w.uuidString), ExpressiveVoiceClient.validID(id), (try? vault.voiceToken(workspace: w)) != nil else { return nil }; return id
    }
    func loadExpressiveVoices(key: String) async throws -> [ExpressiveVoice] {
        guard let w = workspace else { throw KelvinError.wrongWorkspace }
        let access = key.isEmpty ? try vault.voiceToken(workspace: w) : key
        let rows = try await ExpressiveVoiceClient().voices(key: access); guard workspace == w else { throw KelvinError.wrongWorkspace }; return rows
    }
    func saveExpressiveVoice(key: String, id: String) async throws {
        guard let w = workspace, ExpressiveVoiceClient.validID(id) else { throw KelvinError.invalidInput }
        try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }
        let access = key.isEmpty ? try vault.voiceToken(workspace: w) : key
        let rows = try await ExpressiveVoiceClient().voices(key: access); guard rows.contains(where: { $0.id == id }), workspace == w else { throw KelvinError.denied }
        try vault.setVoiceToken(access, workspace: w); UserDefaults.standard.set(id, forKey: "kelvin.voice.expressive." + w.uuidString); objectWillChange.send()
    }
    func removeExpressiveVoice() async throws {
        guard let w = workspace else { throw KelvinError.wrongWorkspace }; try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }
        try vault.removeVoiceToken(workspace: w); UserDefaults.standard.removeObject(forKey: "kelvin.voice.expressive." + w.uuidString); objectWillChange.send()
    }
    func expressiveAudio(for message: Message, conversation c: UUID, authorized: Bool) async throws -> Data {
        guard authorized, let w = workspace, let row = conversations.first(where: { $0.id == c && $0.workspaceID == w }), row.localOnly != true, message.role == .assistant, row.messages.contains(message), let id = expressiveVoiceID else { throw KelvinError.denied }
        let key = try vault.voiceToken(workspace: w), protected = try await vault.protectedValues()
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        return try await ExpressiveVoiceClient().speech(text: message.text, tone: message.voiceTone, voiceID: id, key: key, protectedValues: protected, authorized: authorized)
    }
    func saveGitHub(_ token: String) async {
        guard let w = workspace else { return }
        do { try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; try vault.setGitHubToken(token,workspace:w); status = "GitHub credential saved locally" }
        catch { if workspace == w { status = error.localizedDescription } }
    }
    func revokeGitHub() async {
        guard let w = workspace else { return }
        do { try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }; try vault.removeGitHubToken(workspace:w); status = "GitHub credential removed locally" }
        catch { if workspace == w { status = error.localizedDescription } }
    }
    @discardableResult func prepareLocal(_ skill: LocalSkill, workspace expected:UUID? = nil) async -> Bool {
        guard let store, let w = workspace, expected == nil || expected == w else { return false }
        do {
            let protected = try await vault.protectedValues()
            if case .reconcile(let a,let b) = skill { try TrustEngine.rejectSecrets([a,b],protectedValues:protected) }
            if case .contacts(let name) = skill { try TrustEngine.rejectSecrets([name],protectedValues:protected) }
            if case .learning(let plan,let input,_) = skill { try TrustEngine.rejectSecrets([plan.name,input],protectedValues:protected) }
            guard workspace == w else { throw KelvinError.wrongWorkspace }
            let task = try LocalTask(workspace:w,skill:skill); try await store.createLocalTask(task,workspace:w); await refreshLocal(w); return true
        } catch { if workspace == w { status = error.localizedDescription }; return false }
    }
    @discardableResult func prepareLearned(_ name:String,input:String,workspace w:UUID) async -> Bool {
        guard let store, workspace == w else { return false }
        do {
            try TrustEngine.rejectSecrets([name,input],protectedValues:try await vault.protectedValues())
            guard workspace == w else { throw KelvinError.wrongWorkspace }
            let task = try await store.learnedTask(name:name,input:input,workspace:w)
            try await store.createLocalTask(task,workspace:w); await refreshLocal(w); return true
        } catch { if workspace == w { status = error.localizedDescription }; return false }
    }
    func changeLearned(_ revision:LearnedRevision,workspace w:UUID,activate:Bool) async {
        guard let store, workspace == w else { return }
        do {
            try await store.changeLearnedRevision(revision.id,workspace:w,activate:activate)
            let rows = try await store.localTasks(workspace:w)
            let cancelled = Set(rows.filter{$0.phase == .cancelled}.map(\.id))
            localQueue.removeAll{cancelled.contains($0.id)}
            for id in cancelled { localJobs[id]?.cancel() }
            await refreshLocal(w)
        } catch { if workspace == w { status = error.localizedDescription } }
    }
    func reviewLocal(_ task:LocalTask,outcome:LocalTask.ResultReview?) async {
        guard let store, workspace == task.workspaceID else { return }
        do {
            try await store.reviewLocalResult(task,workspace:task.workspaceID,value:outcome)
            let rows = try await store.localTasks(workspace:task.workspaceID)
            let cancelled = Set(rows.filter{$0.phase == .cancelled}.map(\.id))
            localQueue.removeAll{cancelled.contains($0.id)}
            for id in cancelled { localJobs[id]?.cancel() }
            await refreshLocal(task.workspaceID)
        }
        catch { if workspace == task.workspaceID { status = "Result review not saved; refresh Activity." } }
    }
    func deleteLocal(_ task:LocalTask) async {
        guard let store, workspace == task.workspaceID, localJobs[task.id] == nil else { return }
        do { try await store.removeLocalTask(task.id,workspace:task.workspaceID); await refreshLocal(task.workspaceID) } catch { status = error.localizedDescription }
    }
    func controlLocal(_ task: LocalTask, action: String) async {
        guard let store, workspace == task.workspaceID else { return }
        let w = task.workspaceID
        do {
            var next = task
            switch action {
            case "approve": guard localJobs[task.id] == nil else { throw KelvinError.busy }; try next.approve()
            case "resume": guard localJobs[task.id] == nil else { throw KelvinError.busy }; try next.resume()
            case "pause": try next.pause()
            case "cancel": try next.cancel()
            default: throw KelvinError.invalidInput
            }
            try await store.updateLocalTask(previous:task,next:next)
            if action == "pause" || action == "cancel" { localQueue.removeAll{$0.id == task.id}; localJobs[task.id]?.cancel() }
            else { localQueue.append(next); drainLocalQueue() }
            await refreshLocal(w)
        } catch { if workspace == w { status = error.localizedDescription }; await refreshLocal(w) }
    }
    nonisolated private static func findContacts(_ name:String) async throws -> String {
        let contacts = CNContactStore()
        guard try await contacts.requestAccess(for:.contacts) else { throw KelvinError.denied }
        try Task.checkCancellation()
        let keys: [CNKeyDescriptor] = [CNContactGivenNameKey as CNKeyDescriptor,CNContactFamilyNameKey as CNKeyDescriptor,CNContactPhoneNumbersKey as CNKeyDescriptor,CNContactEmailAddressesKey as CNKeyDescriptor]
        let matches = try contacts.unifiedContacts(matching:CNContact.predicateForContacts(matchingName:name),keysToFetch:keys)
        var rows: [String] = ["Found \(matches.count) matching accessible contacts; showing up to 20."]
        for c in matches.prefix(20) { try Task.checkCancellation(); let title = c.givenName + " " + c.familyName; let values = c.phoneNumbers.prefix(10).map{$0.value.stringValue} + c.emailAddresses.prefix(10).map{String($0.value)}; rows.append(([title]+values).joined(separator:" · ")) }
        return String(rows.joined(separator:"\n").prefix(40_000))
    }
    private func drainLocalQueue() {
        while localJobs.count < 3, !localQueue.isEmpty { launchLocal(localQueue.removeFirst()) }
    }
    func enableTaskNotifications() async {
        do { let granted = try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge]); status = granted ? "Task notifications enabled" : "Notifications not authorized" } catch { status = "Notification permission unavailable" }
    }
    private func notifyLocal(_ id:UUID) async {
        let center = UNUserNotificationCenter.current(), settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent(); content.title = "Kelvin"; content.body = KelvinLanguage.text("A local task has a new result. Open Activity to review."); content.sound = .default
        try? await center.add(UNNotificationRequest(identifier:id.uuidString,content:content,trigger:nil))
    }
    private func launchLocal(_ queued: LocalTask) {
        guard let store, localJobs[queued.id] == nil else { return }
        let w = queued.workspaceID
        localJobs[queued.id] = Task { [weak self] in
            guard let self else { return }; defer { localJobs[queued.id] = nil; drainLocalQueue() }
            var running = queued
            do { try running.begin(); try await store.updateLocalTask(previous:queued,next:running); await refreshLocal(w) }
            catch { await refreshLocal(w); return }
            do {
                try Task.checkCancellation()
                let token: String?; if case .githubStatus = running.skill { token = try vault.githubToken(workspace:w) } else { token = nil }
                let protected = try await vault.protectedValues()
                let skill = running.skill
                let worker = Task.detached(priority:.userInitiated) { () async throws -> (String,GitHubWorkflowObservation?) in
                    if case .contacts(let name) = skill { return (try await Self.findContacts(name),nil) }
                    if case .githubStatus = skill {
                        guard let token else { throw KelvinError.noCredential }
                        let observation = try await LocalSkillExecutor.observeGitHub(skill,token:token)
                        return (observation.summary,observation)
                    }
                    return (try await LocalSkillExecutor.execute(skill),nil)
                }
                let (result,observation) = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                try Task.checkCancellation(); try TrustEngine.rejectSecrets([result],protectedValues:protected + (token.map{[$0]} ?? []))
                var done = running
                if let observation { try done.finishGitHub(observation) } else { try done.finish(result) }
                try await store.updateLocalTask(previous:running,next:done); await notifyLocal(queued.id)
            } catch {
                // A stale worker may not overwrite a durable pause or cancellation.
                if let rows = try? await store.localTasks(workspace:w), rows.contains(running) {
                    var failed = running; do { let reason = (error as? KelvinError)?.localizedDescription ?? "Operation could not be verified"; try failed.fail(reason); try await store.updateLocalTask(previous:running,next:failed); await notifyLocal(queued.id) } catch { if workspace == w { status = "Task state changed; review Activity" } }
                }
            }
            await refreshLocal(w)
        }
    }
    private func refreshRemote(_ w: UUID) async {
        guard let store else { return }; do { let rows = try await store.remoteRuns(workspace:w); if workspace == w { remoteRuns = rows.sorted{$0.createdAt > $1.createdAt} } } catch { if workspace == w { status = "Unable to load remote journal" } }
    }
    var savedRemoteOrigin: String { guard let w = workspace else { return "" }; return UserDefaults.standard.string(forKey:"kelvin.remote.origin." + w.uuidString) ?? "" }
    func hasRemoteAccess(origin: String) -> Bool { guard let w = workspace else { return false }; return (try? vault.agentToken(workspace:w,origin:origin)) != nil }
    @discardableResult func startRemote(origin:String, token enteredToken:String, prompt:String) async -> UUID? {
        guard let store, let w = workspace, remoteJobs.count < 3 else { return nil }
        do {
            let run = try RemoteRun(workspace:w,origin:origin,prompt:prompt)
            try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }
            let token = enteredToken.isEmpty ? try vault.agentToken(workspace:w,origin:run.origin) : enteredToken
            let protected = try await vault.protectedValues(); guard VaultIntent.detect(prompt) == nil else { throw KelvinError.denied }; try TrustEngine.rejectSecrets([prompt],protectedValues:protected + [token])
            let identity = try vault.gatewayIdentity(workspace:w,origin:run.origin)
            // Explicit launch authorizes storage of this dedicated session credential for later Stop.
            try vault.setAgentToken(token,workspace:w,origin:run.origin)
            UserDefaults.standard.set(run.origin,forKey:"kelvin.remote.origin." + w.uuidString)
            try await store.createRemoteRun(run,workspace:w); await refreshRemote(w)
            remoteJobs[run.id] = Task { [weak self] in
                guard let self else { return }; defer { remoteJobs[run.id] = nil; remotePreviews[run.id] = nil }
                do { try await RemoteAgentClient().run(run,token:token,identity:identity,store:store,protectedValues:protected,onChange:{ [weak self] in await self?.refreshRemote(w) }, onPreview:{ [weak self] preview in await self?.publishRemotePreview(preview, run:run) }); if workspace == w { status = "OpenClaw terminal event received; verify external effects separately." } }
                catch {
                    // A pre-submission failure is known not to have delivered the prompt.
                    if let rows = try? await store.remoteRuns(workspace:w), let current = rows.first(where:{$0.id == run.id}), current.phase == .prepared { var next = current; next.failBeforeSubmission(); do { try await store.updateRemoteRun(previous:current,next:next) } catch { if workspace == w { status = "Remote journal update failed" } } }
                    if workspace == w { status = (error as? GatewayPairingError)?.localizedDescription ?? "OpenClaw request not confirmed. Review Activity and the host before retrying." }
                }
                await refreshRemote(w); await refreshLocal(w)
            }
            return run.id
        } catch { if workspace == w { status = error.localizedDescription }; return nil }
    }
    func reviewRemote(_ run:RemoteRun, outcome:RemoteRun.OutcomeReview?) async {
        guard let store, workspace == run.workspaceID else { return }
        do { try await store.reviewRemoteOutcome(run,workspace:run.workspaceID,value:outcome); await refreshRemote(run.workspaceID); await refreshLocal(run.workspaceID) }
        catch { if workspace == run.workspaceID { status = "Review not saved; refresh the remote journal." } }
    }
    private func publishRemotePreview(_ preview: String, run: RemoteRun) { if workspace == run.workspaceID, remoteRuns.contains(where: { $0.id == run.id && $0.phase == .running }) { remotePreviews[run.id] = preview } }
    func stopRemote(_ run:RemoteRun) async {
        guard let store, workspace == run.workspaceID else { return }
        do { let token = try vault.agentToken(workspace:run.workspaceID,origin:run.origin); let identity = try vault.gatewayIdentity(workspace:run.workspaceID,origin:run.origin); try await RemoteAgentClient().stop(run,token:token,identity:identity,store:store,onChange:{ [weak self] in await self?.refreshRemote(run.workspaceID) }); if workspace == run.workspaceID { status = "Stop targeted; awaiting authoritative terminal event." } } catch { if workspace == run.workspaceID { status = "Stop not confirmed. Check the remote host." } }
        await refreshRemote(run.workspaceID)
    }
    func revokeAgentCredential(origin:String) async { guard let w = workspace else {return}; do { try await AppleVault.authorizeManagement(); guard workspace == w else {throw KelvinError.wrongWorkspace}; try vault.removeAgentToken(workspace:w,origin:origin); status = "Local credential removed. Revoke device access on Gateway separately." } catch { status = error.localizedDescription } }
    func probeGateway(origin: String, token: String) async {
        guard let w = workspace else { return }; do { try await AppleVault.authorizeManagement(); let identity = try vault.gatewayIdentity(workspace:w,origin:origin); let version = try await GatewayProbe().check(origin:origin,bootstrapToken:token,identity:identity); status = "OpenClaw \(version) · authenticated read-only handshake" } catch { status = "Gateway connection not verified: \(error.localizedDescription)" }
    }
    func backupMemory() async { guard let data = await exportMemory() else { return }; do { let id = try await CloudMemoryBackup().upload(data); status = "iCloud backup ID: \(id.uuidString)" } catch { status = error.localizedDescription } }
    func restoreBackup(_ code:String) async { guard let id = UUID(uuidString:code) else { status = "Invalid backup ID"; return }; do { let data = try await CloudMemoryBackup().download(id); await importMemory(data) } catch { status = error.localizedDescription } }
    func deleteBackup(_ code:String) async { guard let id = UUID(uuidString:code) else { status = "Invalid backup ID"; return }; do { try await CloudMemoryBackup().delete(id); status = "iCloud backup deleted" } catch { status = error.localizedDescription } }
    func exportSpyderVaultEntries() async throws -> [PersonalVaultEntry] {
        guard let w = workspace else { throw KelvinError.wrongWorkspace }
        try await AppleVault.authorizeManagement(); try Task.checkCancellation()
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        var entries: [PersonalVaultEntry] = []
        for item in try vault.listItems(workspace: w) where item.kind != .apiKey {
            let secret = try vault.revealItem(item.id, workspace: w)
            entries.append(try PersonalVaultEntry(id: item.id, title: item.title, login: item.username, secret: secret))
        }
        for summary in try vault.listDocuments(workspace: w) where summary.mediaType == "application/pdf" && summary.byteCount <= 3_000_000 {
            let document = try vault.revealDocument(summary.id, workspace: w)
            entries.append(try PersonalVaultEntry(id: document.id, title: document.title, login: "", secret: "", document: document.bytes))
        }
        return entries
    }
    func exportSpyderMemory() async throws -> Data {
        guard let store else { throw KelvinError.invalidInput }
        let data = try await store.exportPersonalMemory()
        let bundle = try PersonalMemoryBundle.read(data)
        try TrustEngine.rejectSecrets(bundle.protectedTexts, protectedValues: try await vault.protectedValues())
        try Task.checkCancellation(); return data
    }
    func importSpyderMemory(_ data: Data) async throws {
        guard let store else { throw KelvinError.invalidInput }
        let restored = try await store.importPersonalMemory(data, protectedValues: try await vault.protectedValues())
        workspaces = await store.workspaces()
        if let first = restored.first { await select(first.id) }
    }
    func exportMemory() async -> Data? {guard let store, let w = workspace else {return nil}; do {let data = try await store.export(workspace:w); try TrustEngine.rejectSecrets(PortableMemory.texts(try PortableMemory.decode(data)), protectedValues:try await vault.protectedValues()); return data} catch {status = error.localizedDescription; return nil}}
    func importMemory(_ data: Data) async {guard let store else {return}; do {try TrustEngine.rejectSecrets(PortableMemory.texts(try PortableMemory.decode(data)),protectedValues:try await vault.protectedValues()); let w = try await store.importArchive(data); workspaces = await store.workspaces(); await select(w.id)} catch {status = error.localizedDescription}}
}

private final class BasicDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: @Sendable (Double) -> Void
    init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > KelvinBasicModel.maximumDownloadBytes || totalBytesExpectedToWrite > KelvinBasicModel.maximumDownloadBytes { downloadTask.cancel(); return }
        progress(min(1, Double(totalBytesWritten) / Double(max(1, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : KelvinBasicModel.maximumDownloadBytes))))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard request.url?.scheme == "https", request.url?.user == nil, request.url?.password == nil else { completionHandler(nil); return }
        completionHandler(request)
    }
}

// Subscription credentials stay inside the isolated OpenClaw profile on the paired Mac.
// These fields are an allowlisted diagnostic projection, never raw CLI output or tokens.
struct KelvinChatGPTStatus: Decodable {
    var state: String
    var code: String
    var models: [String] = []
    var model: String?
    var deviceCode: String?
    var url: String?
    var verifiedAt: Double?
    var account: String?
    var reply: String?
    var operation: String?
    var working: Bool { ["starting", "awaiting", "checking", "cancelling"].contains(state) }
    var verified: Bool { state == "connected" && code == "VERIFIED" && model != nil }
    static var initial: Self { .init(state: "unknown", code: "NOT_CHECKED") }
    var explanation: String {
        switch code {
        case "NOT_CHECKED": return "Check your paired Mac or connect an account."
        case "WORKING": return "Checking OpenClaw and account access…"
        case "DEVICE_AUTH_REQUIRED": return "Enter this short-lived code only on the official OpenAI page."
        case "VERIFIED": return "A real subscription model request succeeded."
        case "TEST_REQUIRED": return "Account saved. Select a model and run a real connection test."
        case "NOT_CONNECTED", "DISCONNECTED": return "No verified ChatGPT subscription connection."
        case "HOST_OPT_IN_REQUIRED": return "Enable the ChatGPT adapter once on your trusted Mac. See the update instructions."
        case "CLI_NOT_FOUND": return "The approved OpenClaw executable is unavailable. Check the Mac installation."
        case "CLI_INCOMPATIBLE", "CLI_CONTRACT_UNKNOWN": return "The installed OpenClaw CLI is incompatible with this adapter. Check its version and supported commands."
        case "DEVICE_AUTH_DISABLED", "BROWSER_CALLBACK_REQUIRED": return "Enable device-code authentication in ChatGPT Security, then retry. Browser-only callbacks require the Mac."
        case "AUTH_TIMEOUT": return "Authorization expired. Request a fresh code."
        case "AUTH_EXPIRED": return "OpenAI rejected or expired the login. Disconnect and reconnect."
        case "ACCESS_DENIED": return "OpenAI denied access. Verify account, workspace permissions and model entitlement."
        case "USAGE_LIMIT": return "The account reached a usage or rate limit. Try later or choose another connection manually."
        case "BILLING_UNAVAILABLE": return "OpenAI reports a billing or entitlement restriction. No paid fallback was attempted."
        case "MODEL_UNAVAILABLE": return "This model is unavailable. Refresh models and test a different one."
        case "STATE_BUSY": return "Another account operation is in progress. Check its status before retrying."
        case "PROFILE_AMBIGUOUS", "SUBSCRIPTION_NOT_VERIFIED": return "A unique OAuth subscription profile could not be verified. No API-key fallback is allowed."
        case "NETWORK_FAILURE": return "OpenClaw or OpenAI did not respond. Check the Mac network and retry manually."
        case "CANCELLING": return "Stopping the local authorization process…"
        case "CANCELLED": return "The operation was cancelled. Check account status before reconnecting."
        case "PAIRING_REQUIRED": return "Pair your Mac under Advanced connections first."
        case "PAIRING_DENIED": return "The Mac rejected this pairing. Verify or renew it locally."
        case "BRIDGE_UPDATE_REQUIRED": return "Your Mac companion must be updated to support subscription login."
        case "GATEWAY_UNREACHABLE": return "The paired Mac is unreachable. Check private HTTPS, Tailscale and the companion service."
        case "OPERATION_NOT_AUTHORIZED": return "Device authorization was cancelled or unavailable. Unlock and try again."
        case "REQUEST_ALREADY_USED": return "This request was already submitted. Check its outcome before sending a new request."
        case "UNSAFE_STORAGE": return "The Mac rejected unsafe local storage permissions. Repair permissions locally."
        case "INVALID_MODEL_RESPONSE": return "The model did not return a valid test response. Choose another model or test again."
        default: return "The operation could not be verified. Check diagnostics on your Mac before retrying."
        }
    }
}
struct KelvinChatGPTFailure: LocalizedError {
    let code: String
    var errorDescription: String? { KelvinChatGPTStatus(state: "error", code: code).explanation + " [\(code)]" }
}

extension AppState {
    func chatGPTRequest(_ action: String, model: String? = nil, prompt: String? = nil, operationID: UUID? = nil, for w: UUID) async throws -> KelvinChatGPTStatus {
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        guard let origin = UserDefaults.standard.string(forKey: "kelvin.mac.origin.\(w.uuidString)"), let token = try? vault.macPair(workspace:w) else { throw KelvinChatGPTFailure(code:"PAIRING_REQUIRED") }
        let base = try Self.macURL(origin)
        guard var components = URLComponents(url:base,resolvingAgainstBaseURL:false) else { throw KelvinError.invalidInput }
        components.path = "/v1/kelvin/chatgpt"
        guard let url = components.url else { throw KelvinError.invalidInput }
        var payload: [String: String] = ["workspace":w.uuidString.lowercased(),"action":action]
        if let model { payload["model"] = model }
        if let prompt { try TrustEngine.rejectSecrets([prompt],protectedValues:try await vault.protectedValues()); payload["prompt"] = prompt }
        if let operationID { payload["operation"] = operationID.uuidString.lowercased() }
        var req=URLRequest(url:url);req.httpMethod="POST";req.setValue("application/json",forHTTPHeaderField:"Content-Type");req.setValue("Bearer "+token,forHTTPHeaderField:"Authorization");req.httpBody=try JSONEncoder().encode(payload)
        let result: (Data,Int)
        do { result = try await URLTransport().send(req) } catch { try Task.checkCancellation(); throw KelvinChatGPTFailure(code:"GATEWAY_UNREACHABLE") }
        try Task.checkCancellation(); guard workspace == w else { throw KelvinError.wrongWorkspace }
        if result.1 == 403 { throw KelvinChatGPTFailure(code:"PAIRING_DENIED") }
        if result.1 == 404 { throw KelvinChatGPTFailure(code:"BRIDGE_UPDATE_REQUIRED") }
        guard [200,409].contains(result.1),result.0.count <= 100_000,let value=try? JSONDecoder().decode(KelvinChatGPTStatus.self,from:result.0),value.code.range(of:"^[A-Z_]{1,64}$",options:.regularExpression) != nil,value.models.count <= 80,value.models.allSatisfy({$0.range(of:"^openai/[A-Za-z0-9][A-Za-z0-9._-]{0,127}$",options:.regularExpression) != nil}) else { throw KelvinChatGPTFailure(code:"CLI_CONTRACT_UNKNOWN") }
        return value
    }
    func authorizeChatGPTManagement(for w: UUID) async throws {
        try await AppleVault.authorizeManagement(); guard workspace == w else { throw KelvinError.wrongWorkspace }
    }
    func vaultChatReply(_ text: String, model: String, workspace w: UUID, requestID: UUID) async throws -> String {
        guard workspace == w, VaultIntent.detect(text) == nil else { throw KelvinError.denied }
        let protected = try await vault.protectedValues()
        guard PassCloudPrivacy.permits(text, secrets: protected) else { throw KelvinError.denied }
        try Task.checkCancellation()
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        return try await chatGPTReply(text, model: "direct/" + model, workspace: w, requestID: requestID)
    }
    private func chatGPTReply(_ text: String, model: String, workspace w: UUID, requestID: UUID) async throws -> String {
        guard text.utf8.count <= 4000 else { throw KelvinError.invalidInput }
        if model.hasPrefix("direct/") {
            let slug = String(model.dropFirst("direct/".count))
            guard PassChatGPTStatus.validModel(slug), workspace == w else { throw KelvinError.wrongWorkspace }
            let protected = try await vault.protectedValues()
            try TrustEngine.rejectSecrets([text], protectedValues: protected)
            let account = PassSIWCAccount.shared
            do {
                // A new process or expired verification requires a fresh real test; never switch models.
                if account.status().confirmedModel != slug {
                    let verified = try await account.verify(preferred: slug)
                    guard verified == slug else { throw PassChatGPTError(code: "MODEL_UNAVAILABLE") }
                }
                try Task.checkCancellation(); guard workspace == w else { throw KelvinError.wrongWorkspace }
                let result = try await account.ask(model: slug, prompt: text, operation: requestID)
                try Task.checkCancellation(); guard workspace == w else { throw KelvinError.wrongWorkspace }
                guard result.operation == requestID.uuidString.lowercased(), result.confirmedModel == slug, let reply = result.reply, !reply.isEmpty else { throw PassChatGPTError(code: "INVALID_MODEL_RESPONSE") }
                try TrustEngine.rejectSecrets([reply], protectedValues: try await vault.protectedValues())
                return reply
            } catch let error as PassChatGPTError { throw KelvinDirectSIWCFailure(error: error) }
        }
        do {
            var result = try await chatGPTRequest("ask",model:model,prompt:text,operationID:requestID,for:w)
            for _ in 0..<110 {
                if !result.working { break }
                try await Task.sleep(for:.seconds(2))
                result = try await chatGPTRequest("status",operationID:requestID,for:w)
            }
            guard result.operation == requestID.uuidString.lowercased(),result.verified,let reply=result.reply,!reply.isEmpty else { throw KelvinChatGPTFailure(code:result.working ? "NETWORK_FAILURE" : result.code) }
            try TrustEngine.rejectSecrets([reply],protectedValues:try await vault.protectedValues()); return reply
        } catch {
            if Task.isCancelled {
                // Explicit Stop cancels only this operation; no blind resend or provider fallback.
                Task { [weak self] in _ = try? await self?.chatGPTRequest("cancel",operationID:requestID,for:w) }
            }
            throw error
        }
    }
}
