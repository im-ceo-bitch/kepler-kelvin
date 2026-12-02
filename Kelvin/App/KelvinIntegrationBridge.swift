import SwiftUI
import ChatGPTUI
import UIKit
import Combine
import PDFKit
import UniformTypeIdentifiers
import PhotosUI
import AVFoundation
import WebKit
import Security

/// The upstream ChatGPTUI owns presentation. This adapter is the sole route to the existing Kelvin engine.
@MainActor final class KelvinIntegrationBridge: ObservableObject {
    let ui = ChatState()
    let engine = AppState()
    let audio = VoiceInput()
    @Published var panel: KelvinHostSection?
    @Published var showAgents = false
    @Published var vaultIntent: VaultIntent?
    @Published var importFile = false
    @Published var reviewDocument = false
    @Published var renameChat = false
    @Published var deleteChat = false
    @Published var renameDraft = ""
    @Published var shareText: String?
    private var documentDraft: (text: String, workspace: UUID, conversation: UUID?, generation: UUID)?
    private var chatForMutation: Conversation?
    private var shareWorkspace: UUID?
    private var contextChanging = false
    let live = NekoAppleVoice()
    @Published var liveStatus = "Local voice"
    @Published var liveCameraConfirmation = false
    @Published var livePhotoRequested = false
    @Published var liveNotice: String?
    @Published var cameraFrame: UIImage?
    private var liveJob: Task<Void, Never>?
    private var liveWorkspace: UUID?
    private var liveImages = false
    private var liveGeneration = UUID()
    private var capture: LiveCameraCapture?
    private var liveUserID: UUID?
    private var liveAssistantID: UUID?
    private var liveTurn: String?
    private var lastLiveUser = ""
    private var liveHasAssistant = false
    private var expressiveAuthorized = false
    private var selectedWorkTask: UUID?
    var canEnableExpressive: Bool { engine.expressiveVoiceID != nil && current?.localOnly != true && settings.2 == false }
    var liveMemoryChoices: [String] { engine.liveMemoryChoices(liveWorkspace) }
    var liveCanUseImages: Bool { live.phase == .listening && liveImages }
    var liveIsActive: Bool { live.active }
    var liveSessionID: UUID { liveGeneration }
    var liveTranscript: String { live.presence.userTranscript }
    @Published var remoteConfirmation = false
    private var pendingRemote: (id: UUID, text: String, workspace: UUID)?
    private var remoteAliases: [UUID: UUID] = [:]
    private var observing = Set<AnyCancellable>()
    private var operation: Task<Void, Never>?
    private var audioStart: Task<Void, Never>?
    private var generation = UUID()
    private var activeChat: UUID?
    private var ready = false
    private var dictating = false
    private var voiceListening = false
    private var readID: UUID?
    private var voiceGeneration = false
    private var loadedWorkspace: UUID?

    init() {
        ui.hostBrand = "Kelvin"
        ui.appearance = UserDefaults.standard.string(forKey: "kelvin.ui.appearance") ?? "System"
        ui.accentName = UserDefaults.standard.string(forKey: "kelvin.ui.accent") ?? "Lime"
        ui.webSearch = false
        ui.hostCommands = [
            .chat: [], .work: ["Task tools", "Activity", "Vault"], .workTask: ["Task tools", "Activity"],
            .codex: ["Connections & devices", "Activity"], .scheduled: ["Task tools", "Activity"],
            .projects: ["Workspaces"], .memory: ["Manage memory"], .settings: ["Manage chats"],
            .general: ["Connections & devices"], .personality: ["Personalization"], .customize: ["Personalization"],
            .plugins: ["Models & providers", "Connections & devices", "Browser"], .sites: ["Browser"]
        ]
        ui.voice.availableLanguages = ["Auto", "Russian", "English", "Chinese", "Japanese", "Korean", "Spanish", "Portuguese", "Turkish", "Uzbek"]
        ui.hostConversations = []
        ui.settings.account = .init(displayName: "Kelvin", username: "Kelvin", avatarInitials: "K")
        ui.settings.about = .init(appName: "Kelvin", version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "", build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")
        ui.voice.animatesOrbTexture = true
        ui.memorySummary = .init(sections: [])
        ui.scheduled = .init(tasks: [])
        ui.pluginCatalog = .init(installedIDs: [])
        ui.codex = .init(tasks: []); ui.codex.replaceHostTasks([]); ui.codex.cloudConnected = false; ui.codex.desktopConnected = false
        ui.dot = .init(messages: []); ui.dot.computerAvailable = false; ui.dot.computerName = "Not connected"
        ui.dot.onAction = { [weak self] action in
            guard let self else { return }
            if case .beginCall = action { self.ui.dot.applyCallPresentation(.init(phase: .failed)); self.notice("Dot voice is not connected.") }
            if case .send = action { self.notice("Dot delivery is not connected.") }
        }
        ui.codex.onAction = { [weak self] action in self?.handleCodex(action) }
        ui.projects.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .create(let draft): self.createProject(draft)
            case .open(let id): self.openProject(id)
            case .search: break
            @unknown default: break
            }
        }
        engine.$remoteRuns.sink { [weak self] _ in Task { @MainActor in self?.refreshRemote() } }.store(in: &observing)
        engine.$remotePreviews.sink { [weak self] _ in Task { @MainActor in self?.refreshRemote() } }.store(in: &observing)
        engine.$localTasks.sink { [weak self] _ in Task { @MainActor in self?.refreshTasks() } }.store(in: &observing)
        ui.finance.data = .init(); ui.finance.transactions = []; ui.finance.pinned = false
        ui.health.data = .init(); ui.health.pinned = false
        ui.onAction = { [weak self] action in self?.handle(action) }
        ui.voice.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .requestLiveVideo:
                if self.liveCanUseImages { self.liveCameraConfirmation = true }
                else { self.liveNotice = "Connect Kelvin Live with image sharing enabled first." }
            case .endLiveVideo: self.stopCamera()
            case .attachment(let name):
                if name == "Photos" && self.liveCanUseImages { self.livePhotoRequested = true }
                else { self.liveNotice = "Only selected photos in an authorized Kelvin Live session can be transmitted. Other attachment routes remain previews." }
            case .requestScreenSharing: self.ui.voice.isSharingScreen = false; self.liveNotice = "Screen sharing is supported by the Mac runtime, not the current iOS runtime."
            case .stopScreenSharing: self.ui.voice.isSharingScreen = false
            case .flipCamera, .cameraFlash: self.liveNotice = "The existing Live capture engine uses its default camera; this control is not connected."
            case .effort: self.liveNotice = "The connected voice runtime controls reasoning effort."
            @unknown default: break
            }
        }
        ui.settings.onAction = { [weak self] action in
            if case .openLink(_, let url) = action { self?.open(url) }
        }
        engine.$conversation.removeDuplicates().sink { [weak self] value in Task { @MainActor in self?.ui.hostSelectedConversation = value } }.store(in: &observing)
        engine.$conversations.sink { [weak self] _ in Task { @MainActor in self?.refreshHistory() } }.store(in: &observing)
        engine.$memories.sink { [weak self] _ in Task { @MainActor in self?.refreshMemory() } }.store(in: &observing)
        engine.$workspace.sink { [weak self] _ in Task { @MainActor in self?.refreshHistory(); self?.refreshProjects() } }.store(in: &observing)
        engine.$workspaces.sink { [weak self] _ in Task { @MainActor in self?.refreshProjects() } }.store(in: &observing)
        live.$phase.sink { [weak self] _ in Task { @MainActor in self?.refreshLive() } }.store(in: &observing)
        live.$presence.sink { [weak self] _ in Task { @MainActor in self?.refreshLive() } }.store(in: &observing)
        live.$detail.sink { [weak self] _ in Task { @MainActor in self?.refreshLive() } }.store(in: &observing)
        audio.$amplitude.sink { [weak self] value in
            Task { @MainActor in
                guard let self else { return }
                if self.dictating { self.ui.dictationLevels = Array((self.ui.dictationLevels + [value]).suffix(28)) }
            }
        }.store(in: &observing)
        audio.$recording.removeDuplicates().dropFirst().sink { [weak self] recording in
            Task { @MainActor in
                guard let self, !recording else { return }
                if self.dictating { self.finishDictation() }
                else if self.voiceListening {
                    self.voiceListening = false
                    self.ui.voice.draft = self.audio.transcript
                    if let error = self.audio.error { self.notice(error) }
                }
            }
        }.store(in: &observing)
        audio.$speaking.removeDuplicates().dropFirst().sink { [weak self] speaking in
            Task { @MainActor in
                guard let self, !speaking, !self.audio.preparingSpeech else { return }
                if self.readID != nil { self.readID = nil; self.ui.readAloudPlaying = false }
            }
        }.store(in: &observing)
        audio.$error.compactMap { $0 }.sink { [weak self] error in Task { @MainActor in self?.notice(error) } }.store(in: &observing)
    }

    func start() async {
        guard !ready else { return }
        await engine.start()
        ready = engine.workspace != nil
        if !ready { notice(engine.status.isEmpty ? "Kelvin storage is unavailable." : engine.status) }
        engine.conversation = nil
        refreshHistory(); refreshMemory(); refreshModel(); refreshRemote(); refreshProjects()
    }
    private var current: Conversation? { engine.conversations.first { $0.id == engine.conversation } }
    private var settings: (ModelConfig, RoutingPolicy, Bool, String?) {
        guard let w = engine.workspace else { return (.init(provider: .gemini, model: ""), .init(), true, nil) }
        let defaults = UserDefaults.standard, suffix = w.uuidString
        let config = defaults.data(forKey: "kelvin.config.\(suffix)").flatMap { try? JSONDecoder().decode(ModelConfig.self, from: $0) }
        let routing = defaults.data(forKey: "kelvin.routing.\(suffix)").flatMap { try? JSONDecoder().decode(RoutingPolicy.self, from: $0) } ?? .init()
        let subscription = defaults.string(forKey: "kelvin.chatgpt.model.\(suffix)").flatMap { $0.range(of: "^openai/[A-Za-z0-9][A-Za-z0-9._-]{0,127}$", options: .regularExpression) != nil ? $0 : nil }
        return (config ?? .init(provider: .gemini, model: ""), routing, config == nil || defaults.bool(forKey: "kelvin.basic.\(suffix)"), subscription)
    }
    private func refreshModel() {
        let (config, _, basic, sub) = settings
        ui.hostModelOptions = ["Kelvin Basic"] + (config.model.isEmpty ? [] : [config.model]) + (sub.map { [$0] } ?? [])
        ui.model = current?.localOnly == true ? "Kelvin Basic" : sub ?? (basic ? "Kelvin Basic" : config.model)
        ui.workModel = ui.model
    }
    private func refreshHistory() {
        if loadedWorkspace != engine.workspace {
            if loadedWorkspace != nil {
                cancel(); resetAudio(); stopLive(); selectedWorkTask = nil; ui.workTask = .init(); ui.hostTasks = []; ui.newChat(); ui.messages = []; remoteAliases = [:]; cancelRemote(); documentDraft = nil; shareText = nil; chatForMutation = nil; vaultIntent = nil
            }
            loadedWorkspace = engine.workspace
        }
        ui.hostConversations = engine.conversations.reversed().filter { $0.archived != true }.map { c in
            let title = c.title == "Conversation" ? c.messages.first(where: { $0.role == .user }).map { String($0.text.prefix(80)) } ?? "New conversation" : c.title
            return .init(id: c.id, title: title, pinned: c.pinned == true)
        }
    }
    private func refreshMemory() {
        // No Vault contents are surfaced; only the current workspace's confirmed memory records.
        ui.memorySummary = .init(sections: engine.memories.filter(\.confirmed).map { .init(id: $0.id.uuidString, title: $0.category.rawValue.capitalized, text: $0.text) }); ui.memorySummary.refresh()
    }
    private func messages(_ row: Conversation?) -> [ChatMessage] {
        (row?.messages ?? []).map { .init(id: $0.id, role: $0.role == .user ? .user : .assistant, text: $0.text) }
    }
    private func notice(_ text: String) { ui.hostNotice = text }
    private func open(_ url: URL) { if ["https", "http"].contains(url.scheme?.lowercased() ?? "") { UIApplication.shared.open(url) } }
    private func cancel() {
        generation = UUID(); operation?.cancel(); operation = nil
        if let id = activeChat { engine.stop(id) }; activeChat = nil; voiceGeneration = false
    }
    private func resetAudio() {
        dictating = false; voiceListening = false; readID = nil
        audioStart?.cancel(); audioStart = nil; audio.close()
    }
    private func selectChat(_ id: UUID) {
        guard engine.conversations.contains(where: { $0.id == id }), !engine.runningIDs.contains(id) else { notice("This conversation is busy or unavailable."); return }
        cancel(); resetAudio(); ui.newChat(); engine.conversation = id; ui.messages = messages(current); refreshModel()
    }
    var canEnterNativeTabs: Bool { ready && !contextChanging && operation == nil && engine.activeCount == 0 && !engine.busy && ui.draft.isEmpty && ui.attachments.isEmpty && ui.media.isEmpty && !ui.showsVoice && ui.composerMode != .dictating }
    func rejectTabChange() { notice("Finish the active request or save the draft before opening Kelvin services.") }
    func closeServices() { ui.appearance = UserDefaults.standard.string(forKey: "kelvin.ui.appearance") ?? "System"; audio.language = UserDefaults.standard.string(forKey: "kelvin.voice.language") ?? audio.language; refreshHistory(); refreshMemory(); refreshModel(); refreshRemote(); refreshProjects(); ui.messages = messages(current) }
    private func refreshProjects() {
        ui.hostWorkspaceName = engine.workspaces.first(where: { $0.id == engine.workspace })?.name ?? ""
        ui.projects.hostRows = engine.workspaces.map { .init(id: $0.id, name: $0.name, selected: $0.id == engine.workspace) }
    }
    private func openProject(_ id: UUID) {
        guard !contextChanging, operation == nil, engine.activeCount == 0, engine.workspaces.contains(where: { $0.id == id }) else { notice("Stop active chat requests before switching projects."); return }
        guard id != engine.workspace else { ui.open(.chat); return }
        guard ui.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, ui.attachments.isEmpty, ui.media.isEmpty else { notice("Send or clear the current draft before switching workspaces."); return }
        contextChanging = true; cancel(); resetAudio(); stopLive()
        Task { defer { contextChanging = false }; await engine.select(id); engine.conversation = nil; ui.newChat(); refreshHistory(); refreshMemory(); refreshRemote(); refreshModel(); refreshProjects() }
    }
    private func createProject(_ draft: ProjectDraft) {
        guard !contextChanging, operation == nil, engine.activeCount == 0, ready, ui.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, ui.attachments.isEmpty, ui.media.isEmpty else { ui.projects.isSubmitting = false; notice("Finish or clear the current chat before creating a workspace."); return }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 240 else { ui.projects.isSubmitting = false; notice("Enter a shorter project name."); return }
        let before = engine.workspace; contextChanging = true; cancel(); resetAudio(); stopLive()
        Task { defer { contextChanging = false; ui.projects.isSubmitting = false }; await engine.addWorkspace(name)
            if let w = engine.workspace, w != before { ui.projects.cancelCreation(); engine.conversation = nil; ui.newChat(); refreshHistory(); refreshMemory(); refreshRemote(); refreshModel(); refreshProjects(); notice("Workspace created. Kelvin isolates its chats, memory and access credentials.") }
            else { notice(engine.status.isEmpty ? "Workspace creation failed." : engine.status) }
        }
    }
    private func showPanel(_ section: KelvinHostSection) {
        guard ready, !contextChanging, operation == nil, engine.activeCount == 0 else { notice("Finish or stop active chat requests first."); return }
        if section == .projects && (!ui.draft.isEmpty || !ui.attachments.isEmpty || !ui.media.isEmpty) { notice("Send or clear the current draft before switching workspaces."); return }
        resetAudio(); stopLive(); panel = section
    }
    private func conversationAction(_ action: String) {
        guard let row = current, row.workspaceID == engine.workspace, operation == nil, !engine.busy else { notice("Open an idle conversation first."); return }
        switch action {
        case "rename": chatForMutation = row; renameDraft = row.title; renameChat = true
        case "delete": chatForMutation = row; deleteChat = true
        case "pin": Task { await engine.updateChat(row, pinned: row.pinned != true); refreshHistory() }
        case "archive": Task { await engine.updateChat(row, archived: true); if engine.conversations.first(where: { $0.id == row.id })?.archived == true { ui.newChat() }; refreshHistory() }
        case "share": shareWorkspace = engine.workspace; shareText = row.messages.map { "\($0.role == .user ? "You" : "Kelvin"): \($0.text)" }.joined(separator: "\n\n")
        default: break
        }
    }
    func commitRename() {
        guard let row = chatForMutation, row.workspaceID == engine.workspace else { return }; chatForMutation = nil
        let text = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines); renameDraft = ""
        guard !text.isEmpty, text.utf8.count <= 240 else { notice("Invalid title."); return }
        Task { await engine.updateChat(row, title: text); refreshHistory() }
    }
    func commitDelete() {
        guard let row = chatForMutation, row.workspaceID == engine.workspace else { return }; chatForMutation = nil
        Task { await engine.deleteChat(row); if !engine.conversations.contains(where: { $0.id == row.id }) { ui.newChat() }; refreshHistory() }
    }
    func selectDocument(_ result: Result<URL, Error>) {
        guard let w = engine.workspace, operation == nil, !contextChanging else { return }
        do {
            let url = try result.get(); let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
            let value: String
            if url.pathExtension.lowercased() == "pdf" {
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, (1...20_000_000).contains(size), let pdf = PDFDocument(url: url), !pdf.isLocked, (1...100).contains(pdf.pageCount) else { throw KelvinError.invalidInput }
                var extracted = ""
                for index in 0..<pdf.pageCount { if let text = pdf.page(at: index)?.string { extracted += "\n[Page \(index + 1)]\n" + text }; guard extracted.utf8.count <= 16_000 else { throw KelvinError.budgetExceeded } }
                value = extracted
            } else {
                let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
                let data = try handle.read(upToCount: 16_001) ?? Data(); guard data.count <= 16_000, let text = String(data: data, encoding: .utf8) else { throw KelvinError.invalidInput }; value = text
            }
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw KelvinError.invalidInput }
            documentDraft = ("\n\n[Document: \(url.lastPathComponent)]\n" + value, w, engine.conversation, generation); reviewDocument = true
        } catch { notice("Unable to import a text document or text-based PDF within Kelvin's existing size limits.") }
    }
    func insertDocument() {
        defer { documentDraft = nil }; guard let doc = documentDraft, doc.workspace == engine.workspace, doc.conversation == engine.conversation, doc.generation == generation, ui.composerMode == .idle else { return }
        ui.draft += doc.text
    }
    func discardDocument() { documentDraft = nil }
    func startLive(code: String, consent: Bool, language: String) {
        guard consent, ready, ui.showsVoice, !live.active, operation == nil, let w = engine.workspace else { liveNotice = "Finish the current request first and explicitly authorize voice transmission."; return }
        guard let pair = try? NekoPairing(code: code) else { liveNotice = "Invalid or expired KLV1 pairing code."; return }
        resetAudio(); stopLive(); let id = UUID(); liveGeneration = id; liveWorkspace = w; liveImages = pair.images
        ui.voice.clearConversation(); ui.voice.isMuted = false; liveStatus = "Connecting…"
        liveJob = Task { guard !Task.isCancelled, liveGeneration == id, engine.workspace == w, ui.showsVoice else { return }; await live.start(relay: pair.endpoint, token: pair.token, language: language, acknowledged: consent, localCertificateSHA256: pair.pin) }
    }
    func stopLive() {
        liveGeneration = UUID(); liveJob?.cancel(); liveJob = nil; stopCamera(); if live.active { live.stop() }; liveWorkspace = nil; liveImages = false
        liveStatus = "Local voice"; liveUserID = nil; liveAssistantID = nil; liveTurn = nil; lastLiveUser = ""; liveHasAssistant = false; ui.voice.orbDiameter = nil; ui.voice.isMuted = true
    }
    private func refreshLive() {
        guard liveWorkspace != nil, liveWorkspace == engine.workspace, ui.showsVoice else { return }
        liveStatus = live.phase == .listening ? "Kelvin Live · " + live.presence.pose.rawValue : live.phase == .connecting ? "Connecting…" : live.detail
        if live.phase == .failed || live.phase == .stopped { stopCamera(); ui.voice.isMuted = true; ui.voice.orbDiameter = nil; return }
        guard live.phase == .listening else { return }
        let presence = live.presence
        // Keep provider transcripts in this Live session only; no automatic memory persistence.
        let user = presence.userTranscript
        if !user.isEmpty, user != lastLiveUser {
            if liveHasAssistant { liveUserID = nil; liveHasAssistant = false }
            if liveUserID == nil { liveUserID = UUID() }
            if let id = liveUserID { putLiveMessage(id, role: .user, text: user) }; lastLiveUser = user
        }
        if !presence.caption.isEmpty {
            if liveAssistantID == nil || liveTurn != presence.turnID { liveAssistantID = UUID(); liveTurn = presence.turnID }
            if let id = liveAssistantID { putLiveMessage(id, role: .assistant, text: presence.caption) }; liveHasAssistant = true
        }
        ui.voice.orbDiameter = ui.voice.hasTranscript ? 80 + 30 * presence.audioLevel : 193 + 38 * presence.audioLevel
    }
    private func putLiveMessage(_ id: UUID, role: ChatMessage.Role, text: String) {
        if let index = ui.voice.transcript.firstIndex(where: { $0.id == id }) { ui.voice.transcript[index].text = text }
        else { ui.voice.transcript.append(.init(id: id, role: role, text: text)) }
    }
    func startLiveCamera() async {
        let id = liveGeneration
        guard liveCanUseImages, ui.showsVoice, capture == nil, await AVCaptureDevice.requestAccess(for: .video) else { liveNotice = "Live image sharing or camera permission unavailable."; return }
        guard liveCanUseImages, ui.showsVoice, liveGeneration == id, capture == nil else { return }
        let next = LiveCameraCapture { [weak self] data in Task { @MainActor in
            guard let self, self.liveGeneration == id, self.liveCanUseImages, self.ui.voice.showsLiveCamera else { return }
            if self.live.sendImage(data, source: "camera", confirmed: true) { self.cameraFrame = UIImage(data: data) }
        } } failure: { [weak self] in Task { @MainActor in guard let self, self.liveGeneration == id else { return }; self.stopCamera(); self.liveNotice = "Camera capture stopped." } }
        capture = next; ui.voice.showsLiveCamera = true; next.start()
    }
    func stopCamera() { capture?.stop(); capture = nil; cameraFrame = nil; ui.voice.showsLiveCamera = false; liveCameraConfirmation = false }
    func sendLivePhoto(_ data: Data) {
        guard liveCanUseImages, data.count <= 20_000_000, let image = UIImage(data: data), image.size.width * image.size.height < 50_000_000, let jpeg = image.jpegData(compressionQuality: 0.55), jpeg.count <= 1_400_000, live.sendImage(jpeg, source: "user_image", confirmed: true) else { liveNotice = "Image could not be sent within the existing Live limits."; return }
        liveNotice = "Selected image accepted by the Live send queue."
    }
    func saveLiveMemory(_ text: String) async {
        guard let w = liveWorkspace, w == engine.workspace, live.phase == .listening else { liveNotice = "Live session is no longer active."; return }
        let saved = await engine.saveLiveMemory(text, workspace: w); liveNotice = saved ? "Saved to this workspace's local memory." : "Memory was not saved."; refreshMemory()
    }
    func shareLiveMemory(_ text: String) async {
        guard let w = liveWorkspace, w == engine.workspace, live.phase == .listening, await engine.authorizeLiveMemory(text, workspace: w), liveWorkspace == w, live.phase == .listening else { liveNotice = "Memory was not authorized."; return }
        live.sendText("User-approved memory context: " + text); liveNotice = "Selected memory sent to Live."
    }
    func allowExpressiveVoice(_ value: Bool) { expressiveAuthorized = value && canEnableExpressive; if !value { resetAudio() } }
    func submitLiveTask(_ prompt: String) async {
        guard let w = liveWorkspace, w == engine.workspace, !engine.savedRemoteOrigin.isEmpty, engine.hasRemoteAccess(origin: engine.savedRemoteOrigin) else { liveNotice = "Pair an authorized OpenClaw gateway first."; return }
        let id = await engine.startRemote(origin: engine.savedRemoteOrigin, token: "", prompt: prompt)
        liveNotice = id == nil ? "Task was not confirmed. Check Activity." : "Task accepted into the existing journal. Check Codex or Activity for its actual result."
        refreshRemote()
    }
    func suspendAudio() { expressiveAuthorized = false; resetAudio(); stopLive(); ui.finishDictation(); ui.setVoice(false); engine.pauseTelegram(); shareText = nil; documentDraft = nil }
    private func finishDictation() {
        guard dictating else { return }; dictating = false; audioStart?.cancel(); audio.stop()
        if ui.composerMode == .dictating { ui.finishDictation(transcript: audio.transcript) }
        else if !audio.transcript.isEmpty { ui.draft += (ui.draft.isEmpty ? "" : " ") + audio.transcript }
    }
    private func listen(voice: Bool) {
        resetAudio(); voiceListening = voice; dictating = !voice
        audioStart = Task { [weak self] in
            guard let self else { return }; await self.audio.start()
            if Task.isCancelled { return }
            if !self.audio.recording { if voice { self.voiceListening = false } else { self.finishDictation() } }
        }
    }
    private func launch(_ text: String, responseID: UUID?, voice: Bool = false, prefix: [UUID]? = nil) {
        guard ready, !contextChanging, operation == nil, !engine.busy, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if let responseID { ui.updateResponse(id: responseID, text: "Kelvin is not ready or the request is empty.", finished: true) }; return
        }
        guard !ui.temporaryChat else { if let responseID { ui.updateResponse(id: responseID, text: "Temporary chat is not connected. No message was saved or sent.", finished: true) }; notice("Temporary chat is not connected."); return }
        let token = UUID(); generation = token; voiceGeneration = voice
        let w = engine.workspace
        operation = Task { [weak self] in
            guard let self else { return }
            defer { if generation == token { operation = nil; activeChat = nil; voiceGeneration = false } }
            // Editing/retry makes a safe branch; the original durable conversation remains unchanged.
            if let prefix, let row = current, prefix != row.messages.map(\.id) {
                guard Array(row.messages.map(\.id).prefix(prefix.count)) == prefix else { fail("Conversation changed. Reopen it before retrying.", responseID); return }
                if let last = prefix.last, let m = row.messages.first(where: { $0.id == last }) { await engine.branchChat(row, through: m); if engine.conversation == row.id { fail(engine.status, responseID); return } }
                else { engine.conversation = nil }
            }
            if engine.conversation == nil { await engine.newChat() }
            guard !Task.isCancelled, generation == token, engine.workspace == w else { return }; guard let id = engine.conversation else { fail("Could not create a conversation.", responseID); return }
            activeChat = id
            let (config, policy, basic, subscription) = settings
            let local = current?.localOnly == true
            let useSub = local ? nil : subscription
            guard text.utf8.count <= (useSub == nil ? 24_000 : 4_000) else { fail("Message exceeds the configured request budget.", responseID); return }
            guard !voice || useSub == nil else { fail("This subscription connection currently supports text only.", responseID); return }
            let accepted = engine.send(text, config: config, policy: policy, basic: local || (basic && useSub == nil), voice: voice, subscriptionModel: useSub)
            guard accepted else { fail(engine.status.isEmpty ? "Kelvin could not start this request." : engine.status, responseID); return }
            let previousCount = current?.messages.count ?? 0
            var displayed = ""
            while engine.runningIDs.contains(id) {
                guard !Task.isCancelled, generation == token else { return }
                let next = engine.streamingText[id] ?? ""
                if let responseID, displayed != next { displayed = next; ui.updateResponse(id: responseID, text: next) }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard generation == token, engine.workspace == w, engine.conversation == id else { return }
            let row = current
            if engine.requestStatus[id] == "Completed", let last = row?.messages.last, last.role == .assistant, (row?.messages.count ?? 0) > previousCount {
                if let responseID { ui.updateResponse(id: responseID, text: last.text, finished: true) }
                ui.messages = messages(row)
                if voice, ui.showsVoice {
                    ui.voice.transcript.append(.init(role: .assistant, text: last.text))
                    if expressiveAuthorized, row?.localOnly != true, engine.expressiveVoiceID != nil { audio.speak(last.text, tone: last.voiceTone, expressive: { try await self.engine.expressiveAudio(for: last, conversation: id, authorized: self.expressiveAuthorized && self.ui.showsVoice) }) }
                    else { audio.speak(last.text, tone: last.voiceTone) }
                }
            } else { fail(engine.requestStatus[id] ?? "Request was not completed.", responseID); ui.messages = messages(current) }
            refreshHistory(); refreshMemory()
        }
    }
    private func fail(_ text: String, _ id: UUID?) {
        if let id { ui.updateResponse(id: id, text: text, finished: true) }
        notice(text)
        // A failed presentation is not a fabricated stored assistant message.
    }
    private func refreshRemote() {
        let rows = engine.remoteRuns.map { run in
            let alias = remoteAliases.first(where: { $0.value == run.id })?.key ?? run.id
            let busy = [RemoteRun.Phase.prepared, .submitting, .running, .stopping].contains(run.phase)
            return CodexTaskFixture(id: alias, title: String(run.prompt.prefix(72)), isRunning: busy, messages: [run.prompt], response: run.reply ?? engine.remotePreviews[run.id] ?? run.phase.rawValue, activities: ["OpenClaw · " + run.phase.rawValue])
        }
        var values = rows
        if let pendingRemote, let row = ui.codex.tasks.first(where: { $0.id == pendingRemote.id }), !values.contains(where: { $0.id == row.id }) { values.insert(row, at: 0) }
        ui.codex.replaceHostTasks(values)
        ui.codex.desktopConnected = false; ui.codex.cloudConnected = false
        refreshTasks()
    }
    private func refreshTasks() {
        ui.hostTasks = engine.remoteRuns.reversed().map { .init(id: $0.id, title: String($0.prompt.prefix(72)), detail: "OpenClaw · " + $0.phase.rawValue) } + engine.localTasks.reversed().map { .init(id: $0.id, title: $0.skill.title, detail: "Local · " + $0.phase.rawValue) }
        guard let id = selectedWorkTask else { return }
        if let remote = engine.remoteRuns.first(where: { $0.id == id }) {
            let phase: WorkTaskStatus = [.prepared,.submitting,.running,.stopping].contains(remote.phase) ? .working : remote.phase == .replyReceived ? .completed : .stopped
            let result = remote.reply ?? engine.remotePreviews[id] ?? ""
            ui.workTask.update(messages: [.init(id: id, role: .user, text: remote.prompt)] + (result.isEmpty ? [] : [.init(role: .assistant, text: result)]), status: phase, questions: [], traceItems: [.init(text: "OpenClaw · " + remote.phase.rawValue), .init(text: "External effects require separate verification.", isSecondary: true)])
        } else if let local = engine.localTasks.first(where: { $0.id == id }) {
            let phase: WorkTaskStatus = [.queued,.running].contains(local.phase) ? .working : local.phase == .succeeded ? .completed : .stopped
            ui.workTask.update(messages: [.init(id: id, role: .user, text: local.skill.title)] + (local.result.map { [WorkTaskMessage(role: .assistant, text: $0)] } ?? []), status: phase, questions: [], traceItems: [.init(text: local.skill.detail), .init(text: local.phase.rawValue + " · attempt \(local.attempt)/3")])
        } else { selectedWorkTask = nil; if ui.page == .workTask { ui.open(.work) } }
    }
    private func openTask(_ id: UUID) {
        guard ui.hostTasks.contains(where: { $0.id == id }) else { return }; selectedWorkTask = id
        ui.workTask = .init(taskID: id, title: ui.hostTasks.first(where: { $0.id == id })?.title ?? "Work")
        ui.workTask.onAction = { [weak self] action in self?.handleWork(action) }; refreshTasks(); ui.open(.workTask)
    }
    private func handleWork(_ action: WorkTaskAction) {
        guard let id = selectedWorkTask else { return }
        switch action {
        case .stop(let requested):
            guard requested == id else { return }
            Task { if let run = engine.remoteRuns.first(where: { $0.id == id }) { await engine.stopRemote(run) } else if let local = engine.localTasks.first(where: { $0.id == id }) { await engine.controlLocal(local, action: "cancel") }; refreshTasks(); ui.workTask.resolveStopRequest() }
        case .followUp(_, let text): ui.open(.codex); ui.codex.newTask(); ui.codex.draft = text; notice("Review the new independent task before sending.")
        case .share: shareText = ui.workTask.messages.map(\.text).joined(separator: "\n\n")
        case .delete: showPanel(.tasks)
        case .openActivity: break
        case .addToProject: notice("Tasks remain in their original isolated workspace.")
        case .attachments, .uploadedFiles: notice("The existing task transport does not upload files.")
        default: notice("Use Task tools or Activity for this task's existing controls.")
        }
    }
    private func handleCodex(_ action: CodexUIAction) {
        switch action {
        case .submit(let id, let text, _):
            guard pendingRemote == nil, let w = engine.workspace, !engine.savedRemoteOrigin.isEmpty, engine.hasRemoteAccess(origin: engine.savedRemoteOrigin) else {
                _ = ui.codex.updateTask(id, response: "No authorized OpenClaw gateway. Configure Kelvin services.", activities: [], isRunning: false); return
            }
            guard !engine.remoteRuns.contains(where: { $0.id == (remoteAliases[id] ?? id) }) else { _ = ui.codex.updateTask(id, response: "Start a new task for another independent request.", activities: [], isRunning: false); return }
            _ = ui.codex.updateTask(id, response: "Awaiting explicit authorization.", activities: [], isRunning: true); pendingRemote = (id, text, w); remoteConfirmation = true
        case .stop(let id):
            if pendingRemote?.id == id { cancelRemote(); return }
            if let run = engine.remoteRuns.first(where: { $0.id == (remoteAliases[id] ?? id) }) { Task { await engine.stopRemote(run); refreshRemote() } }
        case .pair: notice("Pair the dedicated OpenClaw gateway in Kelvin services.")
        default: break
        }
    }
    func cancelRemote() {
        if let pendingRemote { _ = ui.codex.updateTask(pendingRemote.id, response: "Not sent.", activities: [], isRunning: false) }; pendingRemote = nil
    }
    func authorizeRemote() {
        guard let request = pendingRemote, request.workspace == engine.workspace else { cancelRemote(); return }
        Task {
            let id = await engine.startRemote(origin: engine.savedRemoteOrigin, token: "", prompt: request.text)
            guard engine.workspace == request.workspace else { pendingRemote = nil; return }
            pendingRemote = nil
            if let id { remoteAliases[request.id] = id; refreshRemote() }
            else { _ = ui.codex.updateTask(request.id, response: engine.status, activities: [], isRunning: false) }
        }
    }
    private func handle(_ action: ChatAction) {
        switch action {
        case .send(let text, let files, _, let media, let context):
            guard let id = ui.responseID else { return }
            guard ui.page != .images, context == nil else { fail("This feature is not connected to Kelvin. No request was sent.", id); return }
            guard files.isEmpty && media.isEmpty else { fail("The existing text runtime accepts document text, not raw image or file bytes. Use Files to review document text, or Kelvin Live for images.", id); return }
            if let intent = VaultIntent.detect(text) { ui.updateResponse(id: id, text: "Open protected Vault", finished: true); ui.messages = messages(current); vaultIntent = intent; return }
            let prefix = ui.messages.dropLast(2).map(\.id)
            launch(text, responseID: id, prefix: prefix)
        case .retry(_, let id):
            guard let last = ui.messages.dropLast().last, last.role == .user else { fail("No original user request was found.", id); return }
            launch(last.text, responseID: id, prefix: ui.messages.dropLast(2).map(\.id))
        case .stop:
            let id = activeChat; cancel()
            let token = generation
            Task { while let id, engine.runningIDs.contains(id) { try? await Task.sleep(for: .milliseconds(100)) }; if generation == token, engine.conversation == id { ui.messages = messages(current) } }
        case .newChat: expressiveAuthorized = false; cancel(); resetAudio(); stopLive(); documentDraft = nil; engine.conversation = nil; refreshModel()
        case .openConversation(let id): selectChat(id)
        case .branch(let id):
            guard operation == nil, let row = current, let message = row.messages.first(where: { $0.id == id }) else { return }
            Task { await engine.branchChat(row, through: message); ui.messages = messages(current); refreshHistory() }
        case .hostServices: showPanel(.providers)
        case .hostCommand(let value):
            if value == "Agents" {
                guard ready, !contextChanging, engine.workspace != nil else { notice("Select a workspace first."); return }
                guard operation == nil, !ui.showsVoice, ui.composerMode != .dictating, panel == nil else { notice("Finish the current interaction first."); return }
                ui.showsDrawer = false
                showAgents = true
            } else if let section = KelvinHostSection(rawValue: value) { showPanel(section) }
        case .requestFileImport: if ready, !contextChanging, operation == nil { importFile = true }
        case .conversationCommand(let value): conversationAction(value)
        case .openHostTask(let id): openTask(id)
        case .selectModel(let value):
            guard let w = engine.workspace, operation == nil, !engine.busy else { refreshModel(); return }
            let (config, _, _, sub) = settings
            if value == "Kelvin Basic" || value == config.model {
                let defaults = UserDefaults.standard
                defaults.removeObject(forKey: "kelvin.chatgpt.model.\(w.uuidString)")
                defaults.set(value == "Kelvin Basic", forKey: "kelvin.basic.\(w.uuidString)")
                ui.newChat()
            } else if value != sub { notice("Configure this model in Kelvin services first.") }
            refreshModel()
        case .openDestination(let destination):
            if destination == "Refresh Kelvin memory" { refreshMemory() }
        case .beginDictation: listen(voice: false)
        case .endDictation: finishDictation()
        case .beginVoice: if !ui.voice.isMuted && !live.active { listen(voice: true) }
        case .endVoice: expressiveAuthorized = false; if voiceGeneration { cancel() }; resetAudio(); stopLive()
        case .voiceMuted(let muted): if muted { resetAudio(); stopLive() } else if !live.active { listen(voice: true) }
        case .voiceText(let text):
            if live.phase == .listening, liveWorkspace == engine.workspace { if VaultIntent.detect(text) == nil { live.sendText(text) } else { liveNotice = "Use the protected Vault outside Live." }; return }
            if live.active { liveNotice = "Wait for Live to connect."; return }
            if VaultIntent.detect(text) != nil { liveNotice = "Use the protected Vault outside voice mode."; return }
            guard operation == nil else { notice("Wait for the current request to finish or stop it."); return }
            resetAudio(); ui.voice.transcript.append(.init(role: .user, text: text)); launch(text, responseID: nil, voice: true)
        case .voiceLanguage(let language):
            let map = ["English":"en-US", "Russian":"ru-RU", "Turkish":"tr-TR", "Uzbek":"uz-UZ"]
            if let code = map[language] { audio.language = code; UserDefaults.standard.set(code, forKey: "kelvin.voice.language") }
        case .readAloud(let id, let playing):
            resetAudio(); if playing, let message = ui.messages.first(where: { $0.id == id }) { readID = id; audio.speak(message.text) }
        case .copyMessage(_, let text), .markdown(.copyCode(let text)): UIPasteboard.general.string = text
        case .markdown(.openLink(let url)): open(url)
        case .share(let id): if let message = ui.messages.first(where: { $0.id == id }) { shareWorkspace = engine.workspace; shareText = message.text }
        case .attach, .attachMedia: notice("Raw files and images are not supported by Kelvin's existing text transport.")
        case .requestPhotoLibrary: ui.photoPicker.close(); notice("Selected photos can be sent through the Kelvin Live voice session with image sharing enabled.")
        case .camera(let action): if case .open = action { notice("The existing text engine has no camera transport. Open Kelvin Live to share camera images.") }
        case .voiceNavigation(let destination):
            if destination == .sidebar { ui.setVoice(false); ui.showsDrawer = true }
            else { liveNotice = "Use the voice attachment menu to select a supported source." }
        default: break
        }
    }
}

@MainActor struct KelvinInterfaceHost: View {
    @StateObject private var bridge = KelvinIntegrationBridge()
    @Environment(\.scenePhase) private var phase
    private enum NativeTab: String, Hashable { case kelvin, tasks, vault, services, you }
    @State private var selectedTab: NativeTab = .kelvin
    var body: some View {
        TabView(selection: Binding(get: { selectedTab }, set: { next in
            guard next != selectedTab else { return }
            if selectedTab == .kelvin && next != .kelvin && !bridge.canEnterNativeTabs { bridge.rejectTabChange(); return }
            if selectedTab != .kelvin && bridge.engine.busy { return }
            selectedTab = next
            if next == .kelvin { Task { @MainActor in await Task.yield(); bridge.closeServices() } }
        })) {
            ChatGPTView(state: bridge.ui, hostVoiceAccessory: AnyView(KelvinLiveAccessory(bridge: bridge))) {
                KelvinHostCameraPreview(bridge: bridge)
            }
            .toolbarVisibility(bridge.ui.showsDrawer ? .hidden : .visible, for: .tabBar)
            .tabItem { Label("Kelvin", systemImage: "waveform") }.tag(NativeTab.kelvin)
            Group { if selectedTab == .tasks { KelvinServicePanel(sharedState: bridge.engine, section: .activity, embeddedTab: true) } else { Color.clear } }
                .tabItem { Label("Tasks", systemImage: "checklist") }.tag(NativeTab.tasks)
            Group { if selectedTab == .vault { KelvinServicePanel(sharedState: bridge.engine, section: .vault, embeddedTab: true) } else { Color.clear } }
                .tabItem { Label("Vault", systemImage: "lock.shield") }.tag(NativeTab.vault)
            Group { if selectedTab == .services { KelvinServicePanel(sharedState: bridge.engine, section: .connections, embeddedTab: true) } else { Color.clear } }
                .tabItem { Label("Services", systemImage: "square.grid.2x2") }.tag(NativeTab.services)
            Group { if selectedTab == .you {
                KelvinServicePanel(sharedState: bridge.engine, section: .account, embeddedTab: true, openChatSettings: {
                    selectedTab = .kelvin; bridge.closeServices(); bridge.ui.open(.settings)
                })
            } else { Color.clear } }
                .tabItem { Label("You", systemImage: "person.crop.circle") }.tag(NativeTab.you)
        }
        .tint(bridge.ui.accentColor)
        .preferredColorScheme(bridge.ui.appearance == "System" ? nil : bridge.ui.appearance == "Light" ? .light : .dark)
        .sensoryFeedback(.selection, trigger: selectedTab)
            .task { await bridge.start() }
            .onChange(of: bridge.ui.appearance) { _, value in UserDefaults.standard.set(value, forKey: "kelvin.ui.appearance") }
            .onChange(of: bridge.ui.accentName) { _, value in UserDefaults.standard.set(value, forKey: "kelvin.ui.accent") }
            .fullScreenCover(isPresented: $bridge.showAgents) {
                if let workspace = bridge.engine.workspace { KelvinAgentsHost(workspace: workspace) }
            }
            .sheet(item: $bridge.panel, onDismiss: { bridge.closeServices() }) { section in
                KelvinServicePanel(sharedState: bridge.engine, section: section)
            }
            .sheet(item: $bridge.vaultIntent) { intent in if let w = bridge.engine.workspace { VaultIntentSheet(state: bridge.engine, workspace: w, intent: intent) } }
            .fileImporter(isPresented: $bridge.importFile, allowedContentTypes: [.plainText, .pdf, .json, .commaSeparatedText], onCompletion: bridge.selectDocument)
            .confirmationDialog("Insert extracted document text?", isPresented: $bridge.reviewDocument, titleVisibility: .visible) {
                Button("Insert for review") { bridge.insertDocument() }; Button("Cancel", role: .cancel) { bridge.discardDocument() }
            } message: { Text("Review the text in the composer before sending. Nothing has been uploaded.") }
            .alert("Rename conversation", isPresented: $bridge.renameChat) {
                TextField("Title", text: $bridge.renameDraft); Button("Save") { bridge.commitRename() }; Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete this conversation permanently?", isPresented: $bridge.deleteChat) { Button("Delete", role: .destructive) { bridge.commitDelete() }; Button("Cancel", role: .cancel) {} }
            .sheet(isPresented: Binding(get: { bridge.shareText != nil }, set: { if !$0 { bridge.shareText = nil } })) { if let value = bridge.shareText { KelvinShareSheet(text: value) } }
            .confirmationDialog("Authorize OpenClaw task?", isPresented: $bridge.remoteConfirmation, titleVisibility: .visible) {
                Button("Authorize and send") { bridge.authorizeRemote() }
                Button("Cancel", role: .cancel) { bridge.cancelRemote() }
            } message: { Text("The dedicated computer agent may execute actions. Only the typed task is sent; external effects must be verified separately.") }
            .onChange(of: phase) { _, value in if value != .active { bridge.suspendAudio() } }
    }
}

@MainActor private struct KelvinShareSheet: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [text], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
@MainActor private struct KelvinHostCameraPreview: View {
    @ObservedObject var bridge: KelvinIntegrationBridge
    var body: some View {
        if let image = bridge.cameraFrame { Image(uiImage: image).resizable().scaledToFill().clipped() }
        else { ZStack { Color.black; Text("No active camera feed").font(.caption).foregroundStyle(.white) } }
    }
}
@MainActor private struct KelvinLiveAccessory: View {
    @ObservedObject var bridge: KelvinIntegrationBridge
    @State private var setup = false
    @State private var code = ""
    @State private var consent = false
    @State private var language = "ru"
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var pendingPhoto: Data?
    @State private var photoSession: UUID?
    @State private var confirmPhoto = false
    @State private var memoryDraft = ""
    @State private var reviewMemory = false
    @State private var taskDraft = ""
    @State private var reviewTask = false
    @State private var taskBusy = false
    @State private var shareMemory = false
    @State private var selectedMemory = ""
    @State private var expressive = false
    @State private var reviewExpressive = false
    var body: some View {
        HStack(spacing: 12) {
            Text(bridge.liveStatus).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Menu {
                if bridge.liveIsActive {
                    Button("Disconnect Live", role: .destructive) { bridge.stopLive() }
                    Button("Save transcript to memory") { memoryDraft = bridge.liveTranscript; reviewMemory = true }.disabled(bridge.liveTranscript.isEmpty)
                    Button("Share approved memory") { selectedMemory = ""; shareMemory = true }.disabled(bridge.liveMemoryChoices.isEmpty)
                    Button("Send OpenClaw task") { taskDraft = ""; reviewTask = true }.disabled(taskBusy)
                    if bridge.liveCanUseImages { Button("Choose photo") { bridge.livePhotoRequested = true } }
                } else { Button("Connect Kelvin Live") { setup = true }; if bridge.canEnableExpressive { Button(expressive ? "Turn off expressive voice" : "Enable expressive voice") { if expressive { expressive = false; bridge.allowExpressiveVoice(false) } else { reviewExpressive = true } } } }
            } label: { Label("Kelvin Live", systemImage: "waveform").font(.caption.weight(.semibold)).padding(8).glassEffect(.regular.interactive(), in: Capsule()) }
        }.padding(.horizontal, 20)
        .sheet(isPresented: $setup, onDismiss: { code = ""; consent = false }) {
            NavigationStack { Form {
                Section("Existing Mac relay") { SecureField("KLV1 pairing code", text: $code).textInputAutocapitalization(.never).autocorrectionDisabled(); Picker("Language", selection: $language) { Text("Russian").tag("ru"); Text("English").tag("en"); Text("Chinese").tag("zh"); Text("Japanese").tag("ja"); Text("Korean").tag("ko"); Text("Spanish").tag("es"); Text("Portuguese").tag("pt") } }
                Section { Toggle("Authorize sending microphone audio to the configured cloud voice provider", isOn: $consent); Text("Use a trusted Wi-Fi network and a fresh code from the existing Kelvin Live Mac relay. Cloud quota may be consumed. Muting disconnects the relay.").font(.footnote) }
                Button("Connect") { let value = code; let allowed = consent; code = ""; consent = false; setup = false; bridge.startLive(code: value, consent: allowed, language: language) }.disabled(!consent || code.isEmpty)
            }.navigationTitle("Kelvin Live").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { setup = false } } } }
        }
        .confirmationDialog("Share live camera frames with the configured voice provider?", isPresented: $bridge.liveCameraConfirmation, titleVisibility: .visible) { Button("Authorize camera sharing") { Task { await bridge.startLiveCamera() } }; Button("Cancel", role: .cancel) {} }
        .photosPicker(isPresented: $bridge.livePhotoRequested, selection: $selectedPhoto, matching: .images)
        .onChange(of: selectedPhoto) { _, item in guard let item else { return }; let session = bridge.liveSessionID; Task { if let data = try? await item.loadTransferable(type: Data.self), data.count <= 20_000_000, bridge.liveCanUseImages, bridge.liveSessionID == session { pendingPhoto = data; photoSession = session; confirmPhoto = true }; selectedPhoto = nil } }
        .confirmationDialog("Send selected photo to the Live provider?", isPresented: $confirmPhoto, titleVisibility: .visible) { Button("Send photo") { if let bytes = pendingPhoto, photoSession == bridge.liveSessionID { bridge.sendLivePhoto(bytes) }; pendingPhoto = nil; photoSession = nil }; Button("Cancel", role: .cancel) { pendingPhoto = nil } }
        .sheet(isPresented: $shareMemory, onDismiss: { selectedMemory = "" }) { NavigationStack { List { ForEach(bridge.liveMemoryChoices, id: \.self) { item in Button { selectedMemory = item } label: { HStack { Text(item); Spacer(); if item == selectedMemory { Image(systemName: "checkmark") } } } } }.navigationTitle("Share approved memory").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { shareMemory = false } }; ToolbarItem(placement: .confirmationAction) { Button("Send") { let text = selectedMemory; shareMemory = false; Task { await bridge.shareLiveMemory(text) } }.disabled(selectedMemory.isEmpty) } } } }
        .confirmationDialog("Send spoken answers to ElevenLabs?", isPresented: $reviewExpressive, titleVisibility: .visible) { Button("Allow for this conversation") { expressive = true; bridge.allowExpressiveVoice(true) }; Button("Cancel", role: .cancel) {} } message: { Text("The existing voice service may consume quota. Private conversations always use native voice.") }
        .alert("Review local memory", isPresented: $reviewMemory) { TextField("Memory", text: $memoryDraft); Button("Save") { let value = memoryDraft; memoryDraft = ""; Task { await bridge.saveLiveMemory(value) } }; Button("Cancel", role: .cancel) { memoryDraft = "" } }
        .alert("Authorize OpenClaw task", isPresented: $reviewTask) { TextField("Task instructions", text: $taskDraft); Button("Authorize and send") { let value = taskDraft; taskDraft = ""; taskBusy = true; Task { await bridge.submitLiveTask(value); taskBusy = false } }; Button("Cancel", role: .cancel) { taskDraft = "" } } message: { Text("The existing agent may execute actions on your computer. Verify its actual result in Activity.") }
        .alert("Kelvin Live", isPresented: Binding(get: { bridge.liveNotice != nil }, set: { if !$0 { bridge.liveNotice = nil } })) { Button("OK") { bridge.liveNotice = nil } } message: { Text(bridge.liveNotice ?? "") }
        .onDisappear { code = ""; consent = false; pendingPhoto = nil; memoryDraft = ""; taskDraft = "" }
    }
}

// Block 03: isolated, owner-paired Agents UI. Never uses or discloses provider/Vault/OpenClaw credentials.
private struct KelvinAgentsConnection: Equatable {
    let origin: URL
    let token: String
    static func validated(_ origin: String, _ token: String) -> Self? {
        guard token.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
              var parts = URLComponents(string: origin.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { return nil }
        parts.path = "/"
        guard let url = parts.url else { return nil }
        return .init(origin: url, token: token)
    }
    func permits(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == origin.host?.lowercased() && (url.port ?? 443) == (origin.port ?? 443) && url.user == nil && url.password == nil
    }
}
private enum KelvinAgentsKeychain {
    static func query(_ workspace: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.kelvin.ac.agents-ui", kSecAttrAccount as String: workspace.uuidString]
    }
    static func load(_ workspace: UUID) -> KelvinAgentsConnection? {
        var q = query(workspace); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let parts = try? JSONDecoder().decode([String].self, from: data), parts.count == 2 else { return nil }
        return KelvinAgentsConnection.validated(parts[0], parts[1])
    }
    static func save(_ connection: KelvinAgentsConnection, _ workspace: UUID) -> Bool {
        guard let data = try? JSONEncoder().encode([connection.origin.absoluteString, connection.token]) else { return false }
        let q = query(workspace)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = q; add[kSecValueData as String] = data; add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
    static func remove(_ workspace: UUID) -> Bool {
        let result = SecItemDelete(query(workspace) as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
    }
}
@MainActor private struct KelvinAgentsHost: View {
    let workspace: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var origin = ""
    @State private var token = ""
    @State private var connection: KelvinAgentsConnection?
    @State private var notice = ""
    @State private var generation = UUID()
    var body: some View {
        NavigationStack {
            Group {
                if let connection {
                    VStack(spacing: 0) {
                        if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary).padding(8) }
                        KelvinAgentsWeb(connection: connection, notice: $notice).id(generation)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            Text("Connect your team").font(.largeTitle.bold())
                            Text("Use the private HTTPS address and dedicated Agents pairing code created on your Mac. This grants owner access to the team. Never use a public shared proxy or a provider API key.").foregroundStyle(.secondary)
                            TextField("https://your-private-agents-host", text: $origin).textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                            SecureField("Agents pairing code", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                            Button("Connect") {
                                guard let value = KelvinAgentsConnection.validated(origin, token.trimmingCharacters(in: .whitespacesAndNewlines)) else { notice = "Enter a valid HTTPS origin and 64-character pairing code."; return }
                                guard KelvinAgentsKeychain.save(value, workspace) else { notice = "Could not save the pairing securely in Keychain."; return }
                                connection = value; token = ""; notice = ""; generation = UUID()
                            }.buttonStyle(.borderedProminent)
                            if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                            Text("The Mac service must be running. Pairing can be revoked locally at any time.").font(.footnote).foregroundStyle(.secondary)
                        }.padding(24)
                    }
                }
            }
            .navigationTitle("Agents").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly) }
                ToolbarItem(placement: .topBarTrailing) {
                    if connection != nil {
                        Menu {
                            Button("Reconnect", systemImage: "arrow.clockwise") { notice = ""; generation = UUID() }
                            Button("Forget pairing", systemImage: "link.badge.minus", role: .destructive) {
                                guard KelvinAgentsKeychain.remove(workspace) else { notice = "Could not remove pairing."; return }
                                connection = nil; token = ""; notice = ""; generation = UUID()
                            }
                        } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("Agents connection")
                    }
                }
            }
        }.onAppear {
            if connection == nil, let saved = KelvinAgentsKeychain.load(workspace) { origin = saved.origin.absoluteString; connection = saved }
        }
    }
}
@MainActor private struct KelvinAgentsWeb: UIViewRepresentable {
    let connection: KelvinAgentsConnection
    @Binding var notice: String
    func makeCoordinator() -> Coordinator { Coordinator(connection: connection, notice: $notice) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.scrollView.contentInsetAdjustmentBehavior = .never
        var request = URLRequest(url: connection.origin, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.setValue("Bearer " + connection.token, forHTTPHeaderField: "Authorization")
        web.load(request)
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) { uiView.stopLoading(); uiView.navigationDelegate = nil }
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let connection: KelvinAgentsConnection
        @Binding var notice: String
        init(connection: KelvinAgentsConnection, notice: Binding<String>) { self.connection = connection; _notice = notice }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url, connection.permits(url), navigationAction.targetFrame?.isMainFrame == true else { decisionHandler(.cancel); return }
            // Only the authenticated application document; no arbitrary same-host navigation or external links.
            guard url.path.isEmpty || url.path == "/", url.query == nil else { decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            guard let response = navigationResponse.response as? HTTPURLResponse, let url = response.url,
                  connection.permits(url), response.statusCode == 200, response.mimeType == "text/html" else {
                notice = "Agents connection denied or unavailable. Check the private Mac service and pairing code."
                decisionHandler(.cancel); return
            }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { notice = "Could not connect to the private Agents service. Check HTTPS and Mac connectivity." }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { notice = "Agents page failed to load. Use Reconnect." }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { notice = "Agents page stopped. Use Reconnect; pending Mac tasks may still be running." }
    }
}
