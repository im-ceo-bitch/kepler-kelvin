import SwiftUI
import ChatGPTUI
import NativeComposerKit
import UIKit
import Combine
import PDFKit
import UniformTypeIdentifiers
import PhotosUI
import AVFoundation
import Security

/// Presentation state and rich-response rendering are isolated from the native Wallet-style Kelvin shell.
@MainActor final class KelvinIntegrationBridge: ObservableObject {
    let ui = ChatState()
    let engine = AppState()
    let audio = VoiceInput()
    @Published var panel: KelvinHostSection?
    @Published var nativeRoute: KelvinNativeRoute?
    @Published var dashboardNotice: String?
    var chatIsVisible = true
    private var panelWorkspace: UUID?
    private var panelConversation: UUID?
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
        ui.accentName = UserDefaults.standard.string(forKey: "kelvin.ui.accent") ?? "Black"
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
    private func notice(_ text: String) { if chatIsVisible { ui.hostNotice = text } else { dashboardNotice = text } }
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
    // Selecting a tab is presentation only; never discard the draft or interrupt a running request.
    var canEnterNativeTabs: Bool { !contextChanging && !ui.showsVoice && ui.composerMode != .dictating && ui.editingMessageID == nil && !ui.camera.isPresented && !ui.photoPicker.isPresented }
    func rejectTabChange() { notice("Close the active voice, camera or editing session before switching tabs.") }
    func closeServices() {
        ui.appearance = UserDefaults.standard.string(forKey: "kelvin.ui.appearance") ?? "System"
        audio.language = UserDefaults.standard.string(forKey: "kelvin.voice.language") ?? audio.language
        let changed = panelWorkspace != engine.workspace || panelConversation != engine.conversation
        let selected = engine.conversation
        refreshHistory(); refreshMemory(); refreshModel(); refreshRemote(); refreshProjects()
        if changed {
            if let selected { selectChat(selected) }
            else { ui.newChat() }
        }
        panelWorkspace = nil; panelConversation = nil
    }
    func requestNativeRoute(_ route: KelvinNativeRoute) {
        guard canEnterNativeTabs else { rejectTabChange(); return }
        ui.showsDrawer = false; ui.showsAttachmentMenu = false
        nativeRoute = route
    }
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
    func showPanel(_ section: KelvinHostSection) {
        guard ready, !contextChanging, operation == nil, engine.activeCount == 0 else { notice("Finish or stop active chat requests first."); return }
        if [.projects, .account, .connections, .providers, .activity, .conversations].contains(section) && (!ui.draft.isEmpty || !ui.attachments.isEmpty || !ui.media.isEmpty || ui.editingMessageID != nil) { notice("Send or clear the current draft before opening controls that may change your conversation or workspace."); return }
        guard !ui.showsVoice, ui.composerMode != .dictating else { rejectTabChange(); return }
        panelWorkspace = engine.workspace; panelConversation = engine.conversation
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
    func openTask(_ id: UUID) {
        refreshTasks()
        guard ui.hostTasks.contains(where: { $0.id == id }) else { notice("This task is no longer available in the current workspace."); return }; selectedWorkTask = id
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
            if value == "Agents" { requestNativeRoute(.agents) }
            else if value == "Monitor" { requestNativeRoute(.monitor) }
            else if value == "Vault" { requestNativeRoute(.vault) }
            else if let section = KelvinHostSection(rawValue: value) { showPanel(section) }
        case .requestFileImport: if ready, !contextChanging, operation == nil { importFile = true }
        case .conversationCommand(let value): conversationAction(value)
        case .openHostTask(let id): openTask(id)
        case .selectModel(let value):
            guard let w = engine.workspace, operation == nil, !engine.busy, ui.draft.isEmpty, ui.attachments.isEmpty, ui.media.isEmpty, ui.editingMessageID == nil else { refreshModel(); notice("Finish the current draft or request before changing models."); return }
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
    @Environment(\.locale) private var appLocale
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var launchVisible = true
    @State private var launchCollapsed = false
    @State private var selectedTab: KelvinNativeTab = .kelvin
    @State private var menuPresented = false
    @State private var settingsPresented = false
    @State private var historyQuery = ""
    private var menuAvailable: Bool { !launchVisible && phase == .active && bridge.panel == nil && !settingsPresented && bridge.canEnterNativeTabs }
    private var menuConfiguration: OverlayConfiguration {
        var config = OverlayConfiguration.reference
        config.edgeSwipeEnabled = menuAvailable
        return config
    }
    private func openMenu() { if menuAvailable { menuPresented = true } }
    private func selectConversation(_ id: UUID?) {
        guard bridge.canEnterNativeTabs, bridge.ui.composerMode == .idle, bridge.ui.draft.isEmpty, bridge.ui.attachments.isEmpty, bridge.ui.media.isEmpty else {
            bridge.ui.hostNotice = "Send or clear the current draft and finish the response before switching chats."; return
        }
        menuPresented = false; selectedTab = .kelvin
        if let id { bridge.ui.onAction(.openConversation(id)) } else { bridge.ui.newChat() }
        bridge.ui.open(.chat)
    }
    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                KelvinWordmark(width: 102).padding(.bottom, 18)
                OverlaySidebarRow(KelvinLanguage.text("Kelvin", locale: appLocale), systemImage: "waveform", style: .primary) { navigate(.chat) }
                OverlaySidebarRow(KelvinLanguage.text("Tasks", locale: appLocale), systemImage: "checklist", style: .primary) { navigate(.tasks) }
                OverlaySidebarRow(KelvinLanguage.text("Vault", locale: appLocale), systemImage: "lock.shield", style: .primary) { navigate(.vault) }
                OverlaySidebarRow(KelvinLanguage.text("Services", locale: appLocale), systemImage: "square.grid.2x2", style: .primary) { navigate(.services) }
                OverlaySidebarRow(KelvinLanguage.text("You", locale: appLocale), systemImage: "person.crop.circle", style: .primary) { navigate(.you) }
                OverlaySidebarHeading(KelvinLanguage.text("Conversations", locale: appLocale))
                OverlaySidebarRow(KelvinLanguage.text("New conversation", locale: appLocale), systemImage: "square.and.pencil") { selectConversation(nil) }
                TextField("Search chats", text: $historyQuery).textFieldStyle(.plain).padding(12).background(KelvinDesign.surface, in: Capsule())
                ForEach((bridge.ui.hostConversations ?? []).filter { historyQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(historyQuery) }) { chat in
                    OverlaySidebarRow(chat.title, systemImage: chat.pinned ? "pin" : "bubble.left") { selectConversation(chat.id) }
                }
                OverlaySidebarRow(KelvinLanguage.text("Manage chats", locale: appLocale), systemImage: "tray.full") { menuPresented = false; bridge.showPanel(.conversations) }
                OverlaySidebarHeading(KelvinLanguage.text("Kelvin", locale: appLocale))
                OverlaySidebarRow(KelvinLanguage.text("Workspaces", locale: appLocale), systemImage: "folder") { navigate(.projects) }
                OverlaySidebarRow(KelvinLanguage.text("Settings", locale: appLocale), systemImage: "gearshape") { navigate(.settings) }
            }.padding(.leading, 27).padding(.trailing, 10).padding(.top, 28).padding(.bottom, 24)
        }.scrollIndicators(.hidden)
    }
    @State private var taskSection: KelvinTaskSection = .overview
    @State private var serviceSection: KelvinServiceSection = .overview
    private func navigate(_ route: KelvinNativeRoute) {
        guard bridge.canEnterNativeTabs else { bridge.rejectTabChange(); return }
        menuPresented = false; bridge.ui.showsDrawer = false; bridge.ui.showsAttachmentMenu = false
        switch route {
        case .chat: selectedTab = .kelvin; bridge.ui.open(.chat)
        case .tasks: taskSection = .overview; selectedTab = .tasks
        case .agents: taskSection = .agents; selectedTab = .tasks
        case .scheduled: taskSection = .scheduled; selectedTab = .tasks
        case .vault: selectedTab = .vault
        case .services: serviceSection = .overview; selectedTab = .services
        case .monitor: serviceSection = .monitor; selectedTab = .services
        case .connections: serviceSection = .connections; selectedTab = .services
        case .you: selectedTab = .you
        case .settings: settingsPresented = true
        case .plugins: serviceSection = .connections; selectedTab = .services; bridge.showPanel(.providers)
        case .projects: bridge.showPanel(.projects)
        case .scheduledDetail: taskSection = .scheduled; selectedTab = .tasks; bridge.showPanel(.tasks)
        case .task(let id): selectedTab = .kelvin; bridge.openTask(id)
        }
    }
    private var sharePresented: Binding<Bool> {
        Binding<Bool>(get: { bridge.shareText != nil }, set: { presented in
            if !presented { bridge.shareText = nil }
        })
    }

    @ViewBuilder private var shareContent: some View {
        if let value = bridge.shareText {
            KelvinShareSheet(text: value)
        }
    }

    private var tabContent: some View {
        TabView(selection: Binding(get: { selectedTab }, set: { next in
            guard next != selectedTab else { return }
            if selectedTab == .kelvin && !bridge.canEnterNativeTabs { bridge.rejectTabChange(); return }
            menuPresented = false; bridge.ui.showsDrawer = false; bridge.ui.showsAttachmentMenu = false
            bridge.chatIsVisible = next == .kelvin
            selectedTab = next
        })) {
            KelvinWalletChat(bridge: bridge, ui: bridge.ui, active: selectedTab == .kelvin, navigate: navigate, newConversation: { selectConversation(nil) })
                .tabItem { Label("Kelvin", systemImage: "waveform") }.tag(KelvinNativeTab.kelvin)
            KelvinNativeTasks(state: bridge.engine, selection: $taskSection, active: selectedTab == .tasks, navigate: navigate, panel: bridge.showPanel)
                .tabItem { Label("Tasks", systemImage: "checklist") }.tag(KelvinNativeTab.tasks)
            // Vault is intentionally destroyed when leaving the tab: secrets and authorization must not persist off-screen.
            Group { if selectedTab == .vault { KelvinNativeVault(state: bridge.engine, navigate: navigate, panel: bridge.showPanel) } else { Color.clear } }
                .tabItem { Label("Vault", systemImage: "lock.shield") }.tag(KelvinNativeTab.vault)
            KelvinNativeServices(state: bridge.engine, selection: $serviceSection, active: selectedTab == .services, navigate: navigate, panel: bridge.showPanel)
                .tabItem { Label("Services", systemImage: "square.grid.2x2") }.tag(KelvinNativeTab.services)
            KelvinNativeYou(state: bridge.engine, ui: bridge.ui, active: selectedTab == .you, navigate: navigate, panel: bridge.showPanel)
                .tabItem { Label("You", systemImage: "person.crop.circle") }.tag(KelvinNativeTab.you)
        }
        .onChange(of: selectedTab) { _, tab in bridge.chatIsVisible = tab == .kelvin }
        .alert("Kelvin", isPresented: Binding(get: { bridge.dashboardNotice != nil }, set: { if !$0 { bridge.dashboardNotice = nil } })) {
            Button("OK") { bridge.dashboardNotice = nil }
        } message: { Text(LocalizedStringKey(bridge.dashboardNotice ?? "")) }
        .onChange(of: bridge.nativeRoute) { _, route in if let route { navigate(route); bridge.nativeRoute = nil } }
        .tint(KelvinDesign.accent(bridge.ui.accentName))
        .preferredColorScheme(bridge.ui.appearance == "System" ? nil : bridge.ui.appearance == "Light" ? .light : .dark)
        .sensoryFeedback(.selection, trigger: selectedTab)
    }

    private var overlayContent: some View {
        NavigationOverlay(isPresented: $menuPresented, configuration: menuConfiguration) {
            tabContent.environment(\.kelvinOpenMenu, { openMenu() })
        } menu: { sidebar } closedControls: { EmptyView() } openControls: { EmptyView() }
        .onChange(of: menuAvailable) { _, available in if !available { menuPresented = false } }
        .onChange(of: selectedTab) { _, _ in menuPresented = false }
        .onChange(of: bridge.ui.showsDrawer) { _, open in if open { openMenu(); bridge.ui.showsDrawer = false } }
    }
    private var startupContent: some View {
        overlayContent
            .allowsHitTesting(!launchVisible)
            .accessibilityHidden(launchVisible)
            .overlay {
                if launchVisible { KelvinLaunchMark(collapsed: launchCollapsed).transition(.opacity).zIndex(1) }
            }
            .task {
                let started = Date()
                await bridge.start()
                guard launchVisible, !Task.isCancelled else { return }
                if !reduceMotion {
                    try? await Task.sleep(for: .seconds(max(0, 0.82 - Date().timeIntervalSince(started))))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.42)) { launchCollapsed = true }
                    try? await Task.sleep(for: .milliseconds(420))
                }
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { launchVisible = false }
            }
            .onChange(of: bridge.ui.appearance) { _, value in UserDefaults.standard.set(value, forKey: "kelvin.ui.appearance") }
            .onChange(of: bridge.ui.accentName) { _, value in UserDefaults.standard.set(value, forKey: "kelvin.ui.accent") }
    }

    private var serviceContent: some View {
        startupContent
            .sheet(isPresented: $settingsPresented) { KelvinWalletSettings(ui: bridge.ui) }
            .fullScreenCover(isPresented: Binding(get: { bridge.ui.showsVoice }, set: { bridge.ui.setVoice($0) })) { KelvinWalletVoice(bridge: bridge, ui: bridge.ui, voice: bridge.ui.voice) }
            .sheet(item: $bridge.panel, onDismiss: { bridge.closeServices() }) { section in
                KelvinServicePanel(sharedState: bridge.engine, section: section)
            }
            .sheet(item: $bridge.vaultIntent) { intent in if let w = bridge.engine.workspace { VaultIntentSheet(state: bridge.engine, workspace: w, intent: intent) } }
            .fileImporter(isPresented: $bridge.importFile, allowedContentTypes: [.plainText, .pdf, .json, .commaSeparatedText], onCompletion: bridge.selectDocument)
    }

    private var dialogContent: some View {
        serviceContent
            .confirmationDialog("Insert extracted document text?", isPresented: $bridge.reviewDocument, titleVisibility: .visible) {
                Button("Insert for review") { bridge.insertDocument() }; Button("Cancel", role: .cancel) { bridge.discardDocument() }
            } message: { Text("Review the text in the composer before sending. Nothing has been uploaded.") }
            .alert("Rename conversation", isPresented: $bridge.renameChat) {
                TextField("Title", text: $bridge.renameDraft); Button("Save") { bridge.commitRename() }; Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete this conversation permanently?", isPresented: $bridge.deleteChat) { Button("Delete", role: .destructive) { bridge.commitDelete() }; Button("Cancel", role: .cancel) {} }
    }

    var body: some View {
        dialogContent
            .tint(KelvinDesign.accent(bridge.ui.accentName))
            .preferredColorScheme(bridge.ui.appearance == "System" ? nil : bridge.ui.appearance == "Light" ? .light : .dark)
            .alert("Kelvin", isPresented: Binding(get: { bridge.ui.hostNotice != nil && !bridge.ui.showsVoice }, set: { if !$0 { bridge.ui.hostNotice = nil } })) { Button("OK") { bridge.ui.hostNotice = nil } } message: { Text(LocalizedStringKey(bridge.ui.hostNotice ?? "")) }
            .sheet(isPresented: sharePresented) { shareContent }
            .confirmationDialog("Authorize OpenClaw task?", isPresented: $bridge.remoteConfirmation, titleVisibility: .visible) {
                Button("Authorize and send") { bridge.authorizeRemote() }
                Button("Cancel", role: .cancel) { bridge.cancelRemote() }
            } message: { Text("The dedicated computer agent may execute actions. Only the typed task is sent; external effects must be verified separately.") }
            .onChange(of: phase) { _, value in if value != .active { bridge.suspendAudio() } }
    }
}

// Kelvin-owned native shell. No upstream screen, composer, menu or navigation view is mounted.
@MainActor private struct KelvinWalletChat: View {
    @ObservedObject var bridge: KelvinIntegrationBridge
    @Bindable var ui: ChatState
    let active: Bool
    let navigate: (KelvinNativeRoute) -> Void
    let newConversation: () -> Void
    @Environment(\.kelvinOpenMenu) private var openMenu
    @State private var composerFocused = false
    @State private var composerKeyboardVisible = false
    @State private var composerAttachments: [ComposerAttachment] = []
    @Environment(\.locale) private var locale
    private var accent: Color { KelvinDesign.accent(ui.accentName) }
    var body: some View {
        NavigationStack {
            Group {
                if ui.page == .workTask { taskDetail }
                else if ui.page == .codex { remoteTask }
                else { chatContent }
            }
            .background(KelvinDesign.background.ignoresSafeArea())
            .toolbar(composerFocused || composerKeyboardVisible ? .hidden : .automatic, for: .tabBar)
            .navigationTitle(ui.page == .workTask ? ui.workTask.title : ui.page == .codex ? "Remote task" : "Kelvin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if ui.page == .workTask || ui.page == .codex { Button { ui.open(.chat) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Back") }
                    else { Button { composerFocused = false; openMenu() } label: { Image(systemName: "line.3.horizontal") }.accessibilityLabel("Open menu") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("New conversation", systemImage: "square.and.pencil") { newConversation() }
                        if ui.hostSelectedConversation != nil {
                            Button("Rename", systemImage: "pencil") { ui.onAction(.conversationCommand("rename")) }
                            Button("Pin or unpin", systemImage: "pin") { ui.onAction(.conversationCommand("pin")) }
                            Button("Archive", systemImage: "archivebox") { ui.onAction(.conversationCommand("archive")) }
                            Button("Share", systemImage: "square.and.arrow.up") { ui.onAction(.conversationCommand("share")) }
                            Button("Delete", systemImage: "trash", role: .destructive) { ui.onAction(.conversationCommand("delete")) }
                        }
                        Button("Voice", systemImage: "waveform") { composerFocused = false; ui.setVoice(true) }
                        Button("Settings", systemImage: "gearshape") { navigate(.settings) }
                    } label: { Image(systemName: "ellipsis") }.accessibilityLabel("Conversation actions")
                }
            }
        }
    }
    private var chatContent: some View {
        NativeComposerHost(focused: composerFocused, keyboardVisibilityChanged: { composerKeyboardVisible = $0 }) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if ui.messages.isEmpty {
                            KelvinNativeHome(state: bridge.engine, active: active, navigate: navigate, startVoice: { composerFocused = false; ui.setVoice(true) }).padding(.top, 24)
                        } else {
                            ForEach(ui.messages) { message in messageRow(message) }
                        }
                        Color.clear.frame(height: 1).id("kelvin-end")
                    }.padding(.horizontal, KelvinDesign.pageInset).padding(.vertical, 12).frame(maxWidth: 720).frame(maxWidth: .infinity)
                }.scrollDismissesKeyboard(.interactively).defaultScrollAnchor(.bottom)
                .onChange(of: ui.messages.count) { _, _ in proxy.scrollTo("kelvin-end", anchor: .bottom) }
            }
        } composer: {
            composer
        } bottomBar: { EmptyView() }
        .onChange(of: active) { _, isActive in if !isActive { composerFocused = false; composerKeyboardVisible = false } }
        .onDisappear { composerFocused = false; composerKeyboardVisible = false }
    }
    @ViewBuilder private func messageRow(_ message: ChatMessage) -> some View {
        if message.role == .user {
            HStack { Spacer(minLength: 32); Text(message.text).textSelection(.enabled).padding(15).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous)) }
                .contextMenu { Button("Copy", systemImage: "doc.on.doc") { ui.copyMessage(message) }; Button("Edit", systemImage: "pencil") { ui.beginEditing(message); composerFocused = true }.disabled(ui.composerMode != .idle) }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if message.text.isEmpty && ui.responseID == message.id { ProgressView().accessibilityLabel("Generating response") }
                else {
                    KelvinRichResponseView(message.text, theme: responseTheme) { ui.onAction(.markdown($0)) }
                    HStack(spacing: 18) {
                        Button { ui.copyMessage(message) } label: { Image(systemName: ui.copiedMessage == message.id ? "checkmark" : "doc.on.doc") }.accessibilityLabel("Copy response")
                        Button { ui.toggleReadAloud(message.id) } label: { Image(systemName: ui.speakingMessage == message.id && ui.readAloudPlaying ? "stop.circle" : "speaker.wave.2") }.accessibilityLabel("Read aloud")
                        Button { ui.onAction(.share(message.id)) } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share response")
                        Button { ui.retry(message.id) } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Retry").disabled(ui.composerMode != .idle)
                    }.font(.subheadline).buttonStyle(.plain).foregroundStyle(.secondary).padding(.vertical, 5)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var responseTheme: KelvinRichResponseTheme {
        var theme = KelvinRichResponseTheme(); theme.foreground = KelvinDesign.foreground; theme.link = accent; theme.codeBackground = KelvinDesign.surface; theme.rule = KelvinDesign.line; return theme
    }
    private var composerModels: [String] {
        var values = ui.hostModelOptions
        if !values.contains(ui.model) { values.append(ui.model) }
        return values
    }
    private var nativeComposerConfiguration: ComposerConfiguration {
        var c = ComposerConfiguration()
        c.placeholder = KelvinLanguage.text("Message Kelvin", locale: locale)
        c.modelPrefix = ""; c.accent = accent; c.sendForeground = KelvinDesign.accentLabel(ui.accentName)
        c.useLiquidGlass = true
        c.showCamera = false; c.showPhotos = false; c.showFiles = true; c.showPlugins = true
        c.showModel = true; c.useSystemModelMenu = true; c.showMicrophone = ui.composerMode != .responding
        c.builtInRecording = false; c.clearOnSend = false; c.dismissKeyboardOnSend = false
        c.inputLocked = ui.composerMode == .responding
        c.microphoneSymbol = ui.composerMode == .dictating ? "checkmark" : "mic"
        c.fileTitle = KelvinLanguage.text("Import document", locale: locale)
        c.pluginTitle = KelvinLanguage.text("Models & providers", locale: locale)
        c.attachmentTitle = KelvinLanguage.text("Attachments and tools", locale: locale)
        c.voiceTitle = KelvinLanguage.text(ui.composerMode == .dictating ? "Finish dictation" : "Dictate", locale: locale)
        c.sendTitle = KelvinLanguage.text("Send", locale: locale)
        c.stopTitle = KelvinLanguage.text("Stop response", locale: locale)
        c.closeTitle = KelvinLanguage.text("Close", locale: locale)
        return c
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if ui.editingMessageID != nil { HStack { Text("Editing message").font(.caption); Spacer(); Button("Cancel") { ui.cancelEditing(); composerFocused = false } }.padding(.horizontal, KelvinDesign.pageInset) }
            NativeComposer(text: $ui.draft, attachments: $composerAttachments,
                model: Binding(get: { composerModels.firstIndex(of: ui.model) ?? 0 }, set: { index in
                    let values = composerModels
                    if values.indices.contains(index), values[index] != ui.model { ui.selectModel(values[index]) }
                }), focused: $composerFocused, models: composerModels,
                configuration: nativeComposerConfiguration, isGenerating: ui.composerMode == .responding,
                onSend: { _ in if ui.send() != nil { composerFocused = false } },
                onVoice: { if ui.composerMode == .dictating { ui.onAction(.endDictation) } else { ui.beginDictation() } },
                onPlugins: { composerFocused = false; bridge.showPanel(.providers) },
                onStop: { ui.stop() },
                onFiles: { composerFocused = false; ui.onAction(.requestFileImport) },
                canSubmit: { submission in ui.canSend && submission.attachments.isEmpty })
            .padding(.vertical, 6)
        }.frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
    private var taskDetail: some View {
        ScrollView { VStack(alignment: .leading, spacing: 16) {
            Text(LocalizedStringKey(ui.workTask.status.rawValue)).font(.headline)
            ForEach(ui.workTask.messages) { item in KelvinRichResponseView(item.text, theme: responseTheme) { ui.onAction(.markdown($0)) } }
            ForEach(ui.workTask.traceItems) { item in Text(item.text).font(.caption).foregroundStyle(.secondary) }
            Button("Stop task") { ui.workTask.requestStop() }.buttonStyle(KelvinCapsuleAction()).disabled(ui.workTask.stopRequested || ui.workTask.status != .working)
            Button("Share") { ui.workTask.onAction(.share) }
            TextField("Follow-up task", text: Binding(get: { ui.workTask.followUpDraft }, set: { ui.workTask.followUpDraft = $0 }), axis: .vertical)
                .padding(14).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 28))
            Button("Review follow-up") { _ = ui.workTask.sendFollowUp() }.buttonStyle(KelvinCapsuleAction())
                .disabled(ui.workTask.status == .working || ui.workTask.followUpDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.padding(KelvinDesign.pageInset) }
    }
    private var remoteTask: some View {
        VStack(spacing: 16) {
            TextField("Task instructions", text: Binding(get: { ui.codex.draft }, set: { ui.codex.draft = $0 }), axis: .vertical).padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 28))
            Button("Review task") { _ = ui.codex.send() }.buttonStyle(KelvinCapsuleAction()).disabled(ui.codex.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Spacer()
        }.padding(KelvinDesign.pageInset)
    }
}

@MainActor private struct KelvinWalletSettings: View {
    @Bindable var ui: ChatState
    @Environment(\.dismiss) private var dismiss
    @State private var accentPicker = false
    @AppStorage(KelvinLanguage.preferenceKey) private var appLanguage = KelvinLanguage.defaultCode
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Language").font(.title2.weight(.bold))
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("App language", selection: $appLanguage) {
                            Text(verbatim: "Русский").tag("ru")
                            Text(verbatim: "English").tag("en")
                        }.pickerStyle(.menu)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18).modifier(KelvinWalletCardSurface())
                    Text("Appearance").font(.title2.weight(.bold))
                    VStack(spacing: 0) {
                        Picker("Appearance", selection: $ui.appearance) { ForEach(["System", "Light", "Dark"], id: \.self) { Text(LocalizedStringKey($0)).tag($0) } }.pickerStyle(.menu)
                        Divider().padding(.vertical, 14)
                        HStack {
                            Label("Accent color", systemImage: "paintpalette")
                            Spacer()
                            Button { accentPicker = true } label: {
                                HStack { Circle().fill(KelvinDesign.accent(ui.accentName)).frame(width: 13, height: 13); Text(LocalizedStringKey(ui.accentName)); Image(systemName: "chevron.up.chevron.down").font(.caption) }
                            }.buttonStyle(.plain).accessibilityLabel("Accent color, \(ui.accentName)")
                                .popover(isPresented: $accentPicker, arrowEdge: .top) {
                                    ScrollView {
                                        VStack(spacing: 0) {
                                            ForEach(KelvinDesign.accents.map { $0.0 }, id: \.self) { name in
                                                Button {
                                                    ui.accentName = name; UserDefaults.standard.set(name, forKey: "kelvin.ui.accent"); accentPicker = false
                                                } label: {
                                                    HStack(spacing: 12) {
                                                        Image(systemName: "checkmark").opacity(ui.accentName == name ? 1 : 0).frame(width: 20)
                                                        Circle().fill(KelvinDesign.accent(name)).frame(width: 12, height: 12)
                                                        Text(LocalizedStringKey(name)); Spacer()
                                                    }.frame(minHeight: 38).contentShape(Rectangle())
                                                }.buttonStyle(.plain).accessibilityAddTraits(ui.accentName == name ? .isSelected : [])
                                            }
                                        }.padding(14)
                                    }.frame(width: 238, height: 450).presentationCompactAdaptation(.popover)
                                }
                        }
                    }.padding(18).modifier(KelvinWalletCardSurface())
                    KelvinNativeIconSettings().modifier(KelvinWalletCardSurface())
                    Text("Kelvin").font(.title2.weight(.bold))
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Version \(ui.settings.about.version)").font(.body)
                        Text("Build \(ui.settings.about.build)").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18).modifier(KelvinWalletCardSurface())
                }.padding(KelvinDesign.pageInset).frame(maxWidth: 720).frame(maxWidth: .infinity)
            }.background(KelvinDesign.background.ignoresSafeArea()).navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.tint(KelvinDesign.accent(ui.accentName)).preferredColorScheme(ui.appearance == "System" ? nil : ui.appearance == "Light" ? .light : .dark)
    }
}

@MainActor private struct KelvinWalletVoice: View {
    @ObservedObject var bridge: KelvinIntegrationBridge
    @Bindable var ui: ChatState
    @Bindable var voice: VoicePresentationState
    var body: some View {
        VStack(spacing: 16) {
            HStack { KelvinWordmark(width: 90); Spacer(); KelvinIconButton(symbol: "xmark", label: "End voice session") { ui.setVoice(false) } }.padding(.horizontal, 20)
            KelvinVoiceCharacter(bridge: bridge, audio: bridge.audio).frame(width: 148, height: 148)
            KelvinLiveAccessory(bridge: bridge)
            if voice.showsLiveCamera { KelvinHostCameraPreview(bridge: bridge).frame(height: 120).clipShape(RoundedRectangle(cornerRadius: 28)) }
            ScrollView { VStack(alignment: .leading, spacing: 12) { ForEach(voice.transcript) { item in Text(item.text).frame(maxWidth: .infinity, alignment: item.role == .user ? .trailing : .leading).padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 28)) } }.padding(.horizontal, 20) }
            if !voice.isActive { Button("Start voice") { ui.startVoice() }.buttonStyle(KelvinCapsuleAction()).padding(.horizontal, 20) }
            else {
                HStack {
                    TextField("Type a message", text: $voice.draft).padding(12).background(KelvinDesign.surface, in: Capsule())
                    Button { let text = voice.draft.trimmingCharacters(in: .whitespacesAndNewlines); guard !text.isEmpty else { return }; voice.draft = ""; ui.onAction(.voiceText(text)) } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }.disabled(voice.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(.horizontal, 20)
                HStack(spacing: 18) {
                    KelvinIconButton(symbol: voice.isMuted ? "mic.slash" : "mic", label: voice.isMuted ? "Unmute" : "Mute") { voice.isMuted.toggle(); ui.onAction(.voiceMuted(voice.isMuted)) }
                    KelvinIconButton(symbol: voice.showsLiveCamera ? "video.slash" : "video", label: "Camera") { if voice.showsLiveCamera { voice.closeLiveVideo() } else { voice.requestLiveVideo() } }
                    Menu { ForEach(voice.availableLanguages, id: \.self) { language in Button(language) { voice.language = language; ui.onAction(.voiceLanguage(language)) } } } label: { Image(systemName: "globe").frame(width: 42, height: 42) }.kelvinGlass()
                    KelvinIconButton(symbol: "xmark", label: "End voice session") { ui.setVoice(false) }
                }.padding(.bottom, 12)
            }
        }.padding(.top, 12).background(KelvinDesign.background.ignoresSafeArea()).tint(KelvinDesign.accent(ui.accentName))
            .alert("Kelvin", isPresented: Binding(get: { ui.hostNotice != nil }, set: { if !$0 { ui.hostNotice = nil } })) { Button("OK") { ui.hostNotice = nil } } message: { Text(LocalizedStringKey(ui.hostNotice ?? "")) }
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
@MainActor private struct KelvinVoiceCharacter: View {
    @ObservedObject var bridge: KelvinIntegrationBridge
    @ObservedObject var audio: VoiceInput
    private var expression: FormaExpression {
        if bridge.liveIsActive { return FormaExpression(rawValue: bridge.live.presence.pose.rawValue) ?? .idle }
        if audio.speaking { return .speaking }; if audio.recording { return .listening }
        if bridge.ui.composerMode == .responding || bridge.engine.busy { return .thinking }
        return .idle
    }
    var body: some View {
        KelvinPresence(expression: expression, audioLevel: CGFloat(bridge.liveIsActive ? bridge.live.presence.audioLevel : audio.amplitude))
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
                } else { Button("Connect Kelvin Live") { setup = true }; if bridge.canEnableExpressive { Button(LocalizedStringKey(expressive ? "Turn off expressive voice" : "Enable expressive voice")) { if expressive { expressive = false; bridge.allowExpressiveVoice(false) } else { reviewExpressive = true } } } }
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
        .alert("Kelvin Live", isPresented: Binding(get: { bridge.liveNotice != nil }, set: { if !$0 { bridge.liveNotice = nil } })) { Button("OK") { bridge.liveNotice = nil } } message: { Text(LocalizedStringKey(bridge.liveNotice ?? "")) }
        .onDisappear { code = ""; consent = false; pendingPhoto = nil; memoryDraft = ""; taskDraft = "" }
    }
}

// Block 03: isolated, owner-paired Agents UI. Never uses or discloses provider/Vault/OpenClaw credentials.
struct KelvinAgentsConnection: Equatable {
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
enum KelvinAgentsKeychain {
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

// Native Agents: the existing owner-paired API, no embedded browser or provider credentials.
private final class KelvinAgentsNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
struct KelvinAgentsFailure: LocalizedError {
    let message: String
    var denied = false
    var errorDescription: String? { message }
}
@MainActor final class KelvinAgentsAPI {
    let connection: KelvinAgentsConnection
    private let session: URLSession
    init(_ connection: KelvinAgentsConnection) {
        self.connection = connection
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.urlCache = nil; config.timeoutIntervalForRequest = 45
        session = URLSession(configuration: config, delegate: KelvinAgentsNoRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    func call(_ op: String, _ body: [String: Any] = [:]) async throws -> [String: Any] {
        let url = connection.origin.appendingPathComponent("api").appendingPathComponent("native-agents")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("Bearer " + connection.token, forHTTPHeaderField: "Authorization")
        request.setValue(String(connection.origin.absoluteString.dropLast()), forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["op": op, "body": body])
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, let final = http.url, connection.permits(final), final.path == "/api/native-agents" else { throw KelvinAgentsFailure(message: "Invalid Agents response.") }
        guard data.count <= 8_000_000 else { throw KelvinAgentsFailure(message: "Response exceeds the native client limit.") }
        if http.statusCode == 403 { throw KelvinAgentsFailure(message: "Pairing denied or revoked. Check your Mac.", denied: true) }
        if http.statusCode == 404 { throw KelvinAgentsFailure(message: "Update and restart the Agents service on Mac for native API support.") }
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw KelvinAgentsFailure(message: "Invalid Agents data.") }
        guard http.statusCode == 200 else { throw KelvinAgentsFailure(message: String((result["error"] as? String ?? "Agents request failed (\(http.statusCode)).").prefix(500))) }
        return result
    }
}
private struct KelvinAgentRow: Identifiable, Equatable {
    let id: String, name: String, title: String, soul: String, shape: String, color: String, thread: String?, instance: String, model: String, state: String, status: String
    let busy: Bool, manager: Bool, group: Bool
    let members: [String]
    let engineeringID: String?
    init?(_ row: [String: Any], group: Bool = false) {
        guard let id = row["id"] as? String, !id.isEmpty else { return nil }
        self.id = id; self.group = group; manager = row["manager"] as? Bool == true
        name = row["name"] as? String ?? "Agent"; title = row["title"] as? String ?? (group ? "Team conversation" : "")
        soul = row["soul"] as? String ?? ""
        let appearance = row["appearance"] as? [String: Any] ?? [:], selection = row["modelSelection"] as? [String: Any] ?? [:]
        shape = appearance["shape"] as? String ?? "circle"; color = appearance["color"] as? String ?? row["mascotBodyColor"] as? String ?? "#171717"
        let tasks = row["tasks"] as? [[String: Any]] ?? []
        thread = row["threadId"] as? String ?? row["mainThreadId"] as? String ?? tasks.first?["threadId"] as? String
        instance = selection["instanceId"] as? String ?? ""; model = selection["model"] as? String ?? ""
        state = row["state"] as? String ?? "ready"; status = row["lastStatus"] as? String ?? ""
        busy = row["busy"] as? Bool == true || row["working"] as? Bool == true || tasks.contains { $0["busy"] as? Bool == true }
        members = row["memberIds"] as? [String] ?? []
        engineeringID = (row["engineeringJob"] as? [String: Any])?["id"] as? String
    }
    var expression: FormaExpression { if state == "pending" { return .confirmation }; if busy { return .working }; if status == "ok" { return .success }; if ["error", "unverified"].contains(status) { return .error }; return .idle }
    var label: String { if state == "pending" { return "Needs Mac reconciliation" }; if busy { return "Working" }; if !status.isEmpty { return status }; return "Available" }
    var target: [String: Any]? { guard let thread, !manager, state != "pending" else { return nil }; return ["id": id, "thread": thread, "group": group] }
}
private struct KelvinAgentModel: Identifiable, Hashable {
    let instance: String, model: String, label: String
    var id: String { instance + "\u{1f}" + model }
}
@MainActor private final class KelvinAgentStore: ObservableObject {
    @Published var rows: [KelvinAgentRow] = []
    @Published var models: [KelvinAgentModel] = []
    @Published var backend = ""
    @Published var notice = ""
    @Published var connected = false
    @Published var mutating = false
    @Published var hasRoster = false
    let api: KelvinAgentsAPI
    private var refreshing = false
    private let validate: @MainActor ([String]) async throws -> Void
    init(_ connection: KelvinAgentsConnection, validate: @escaping @MainActor ([String]) async throws -> Void) { api = KelvinAgentsAPI(connection); self.validate = validate }
    func refresh(force: Bool = false) async {
        guard !refreshing, force || !mutating else { return }; refreshing = true; defer { refreshing = false }
        do {
            let r = try await api.call("roster"); try Task.checkCancellation()
            let bots = (r["bots"] as? [[String: Any]] ?? []).compactMap { KelvinAgentRow($0) }
            let groups = (r["groups"] as? [[String: Any]] ?? []).compactMap { KelvinAgentRow($0, group: true) }
            rows = bots + groups; backend = r["backend"] as? String ?? "openmaus"; hasRoster = true; connected = true
        } catch is CancellationError {} catch {
            connected = false; notice = error.localizedDescription
            if (error as? KelvinAgentsFailure)?.denied == true { rows = []; models = []; hasRoster = false; backend = "" }
        }
    }
    func loadModels() async {
        do {
            let r = try await api.call("models")
            models = (r["models"] as? [[String: Any]] ?? []).flatMap { provider -> [KelvinAgentModel] in
                guard let instance = provider["instanceId"] as? String, let snap = provider["snapshot"] as? [String: Any], snap["state"] as? String == "available", snap["authenticated"] as? Bool != false else { return [] }
                let catalog = provider["models"] as? [String: Any] ?? [:]
                var ids = (catalog["options"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
                if let def = catalog["default"] as? String { ids.insert(def, at: 0) }
                return Array(Set(ids)).sorted().map { KelvinAgentModel(instance: instance, model: $0, label: (provider["displayName"] as? String ?? instance) + " · " + $0) }
            }
            if let n = r["notice"] as? String, !n.isEmpty { notice = n }
        } catch { notice = error.localizedDescription }
    }
    @discardableResult func mutate(_ op: String, _ body: [String: Any]) async -> Bool {
        guard connected, !mutating else { return false }; mutating = true; notice = ""
        defer { mutating = false }
        do {
            while refreshing { try await Task.sleep(for: .milliseconds(50)) }
            try await validate(["text", "name", "title", "soul"].compactMap { body[$0] as? String })
            _ = try await api.call(op, body)
            await refresh(force: true)
            return true
        } catch {
            notice = error.localizedDescription + " · Inspect current state before repeating."
            await refresh(force: true)
            return false
        }
    }
}

@MainActor struct KelvinNativeAgents: View {
    let workspace: UUID
    let active: Bool
    let engine: AppState
    @State private var store: KelvinAgentStore?
    @State private var origin = ""
    @State private var token = ""
    @State private var notice = ""
    @State private var pairing = false
    @State private var forget = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let store { KelvinAgentRoster(store: store, active: active, disconnect: { forget = true }) }
            else {
                Text("Your team").font(.title2.bold())
                Text("Connect the existing Agents service on your Mac using its dedicated HTTPS origin and pairing code.").font(.subheadline).foregroundStyle(.secondary)
                KelvinPrimaryButton(title: "Connect team") { pairing = true }
            }
            if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary) }
        }
        .task(id: workspace) { if let saved = KelvinAgentsKeychain.load(workspace) { origin = saved.origin.absoluteString; store = makeStore(saved) } }
        .confirmationDialog("Forget this device pairing?", isPresented: $forget) {
            Button("Forget pairing", role: .destructive) { if KelvinAgentsKeychain.remove(workspace) { store = nil; token = "" } else { notice = "Could not remove pairing." } }
        }
        .sheet(isPresented: $pairing) {
            NavigationStack { ScrollView { VStack(alignment: .leading, spacing: 18) {
                Text("Connect your team").font(.largeTitle.bold())
                Text("Use the private Agents HTTPS origin. Never enter a provider API key or your OpenClaw credentials.").foregroundStyle(.secondary)
                TextField("https://your-private-agents-host", text: $origin).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                SecureField("64-character pairing code", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                KelvinPrimaryButton(title: "Connect") {
                    guard let c = KelvinAgentsConnection.validated(origin, token.trimmingCharacters(in: .whitespacesAndNewlines)), KelvinAgentsKeychain.save(c, workspace) else { notice = "Invalid pairing or Keychain unavailable."; return }
                    store = makeStore(c); token = ""; notice = ""; pairing = false
                }
                Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary)
            }.padding(24) }.toolbar { Button("Close") { token = ""; pairing = false } } }
        }
    }
    private func makeStore(_ connection: KelvinAgentsConnection) -> KelvinAgentStore {
        KelvinAgentStore(connection) { [engine, workspace] texts in
            try await engine.validateAgentOutbound(texts, workspace: workspace, pairing: connection.token)
        }
    }
}
@MainActor private struct KelvinAgentRoster: View {
    @ObservedObject var store: KelvinAgentStore
    let active: Bool
    let disconnect: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var gallery = true
    @State private var filter = "All"
    @State private var selected: KelvinAgentRow?
    @State private var creating = false
    @State private var groupCreate = false
    @State private var showEngineering = false
    private var visible: [KelvinAgentRow] { store.rows.filter { !$0.manager && (filter == "All" || (filter == "Working" && $0.busy) || (filter == "Completed" && !$0.busy && $0.status == "ok")) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("My team").font(.title2.bold()); Spacer(); Button { gallery.toggle() } label: { Image(systemName: gallery ? "list.bullet" : "square.grid.2x2").frame(width: 36, height: 36) }.accessibilityLabel("Switch layout")
                Menu { Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.refresh() } }; Button("Forget pairing", systemImage: "link.badge.minus", role: .destructive, action: disconnect) } label: { Image(systemName: "ellipsis.circle").font(.title2) } }
            HStack { Circle().fill(store.connected ? KelvinDesign.signal : Color.secondary).frame(width: 7, height: 7); Text(LocalizedStringKey(store.connected ? "Connected · " + store.backend : (store.hasRoster ? "Offline · Last received roster" : "Not connected"))).font(.caption).foregroundStyle(.secondary); Spacer() }
            if !store.notice.isEmpty { Text(LocalizedStringKey(store.notice)).font(.footnote).foregroundStyle(.secondary) }
            Picker("Filter", selection: $filter) { ForEach(["All", "Working", "Completed"], id: \.self) { Text(LocalizedStringKey($0)) } }.pickerStyle(.segmented)
            LazyVGrid(columns: gallery ? [GridItem(.flexible()), GridItem(.flexible())] : [GridItem(.flexible())], spacing: 12) {
                ForEach(visible) { row in
                    Button { selected = row } label: {
                        Group { if gallery { VStack(alignment: .leading, spacing: 12) { avatar(row).frame(maxWidth: .infinity); labels(row) } } else { HStack(spacing: 14) { avatar(row); labels(row); Spacer(); Image(systemName: "chevron.right").foregroundStyle(.secondary) } } }
                            .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(KelvinDesign.cardSurface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius))
                    }.buttonStyle(.plain)
                }
                Button { creating = true } label: { VStack(spacing: 12) { Image(systemName: "plus").font(.title); Text("New agent").font(.subheadline.weight(.medium)) }.frame(maxWidth: .infinity, minHeight: 128).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius)) }.buttonStyle(.plain).disabled(!store.connected)
            }
            if store.backend == "openmaus" { Button("New group", systemImage: "person.2.badge.plus") { groupCreate = true }.disabled(!store.connected) }
            if store.backend == "openclaw" { Button("Engineering jobs", systemImage: "hammer") { showEngineering = true }.disabled(!store.connected) }
        }
        .task(id: active && phase == .active && selected == nil && !creating && !groupCreate && !showEngineering) { guard active && phase == .active && selected == nil && !creating && !groupCreate && !showEngineering else { return }; while !Task.isCancelled { await store.refresh(); do { try await Task.sleep(for: .seconds(8)) } catch { return } } }
        .sheet(item: $selected) { row in KelvinAgentChat(store: store, agentID: row.id, initial: row) }
        .sheet(isPresented: $creating) { KelvinAgentEditor(store: store, row: nil) }
        .sheet(isPresented: $groupCreate) { KelvinAgentGroupEditor(store: store, row: nil) }
        .sheet(isPresented: $showEngineering) { KelvinAgentEngineering(store: store) }
    }
    private func avatar(_ row: KelvinAgentRow) -> some View { KelvinPresence(expression: store.connected ? row.expression : .offline, animated: active, bodyColor: KelvinAgentColors.color(row.color), characterShape: row.shape).frame(width: gallery ? 82 : 52, height: gallery ? 82 : 52) }
    private func labels(_ row: KelvinAgentRow) -> some View { VStack(alignment: .leading, spacing: 5) { Text(row.name).font(.headline).lineLimit(1); Text([row.model, row.title].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2); Label(LocalizedStringKey(store.connected ? row.label : "Offline"), systemImage: row.busy ? "circle.fill" : "circle").font(.caption2).foregroundStyle(row.busy && store.connected ? KelvinDesign.signal : Color.secondary) } }
}
private enum KelvinAgentColors {
    static func color(_ value: String) -> Color { guard value.count == 7, value.first == "#", let rgb = UInt32(value.dropFirst(), radix: 16) else { return .primary }; return Color(red: Double((rgb >> 16) & 255)/255, green: Double((rgb >> 8) & 255)/255, blue: Double(rgb & 255)/255) }
}

@MainActor private struct KelvinAgentEditor: View {
    @ObservedObject var store: KelvinAgentStore
    let row: KelvinAgentRow?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var title = ""
    @State private var soul = ""
    @State private var shape = "circle"
    @State private var color = "#171717"
    @State private var modelID = ""
    @State private var confirmArchive = false
    @State private var confirmSession = false
    @State private var pendingOperation = ""
    @State private var tools = false
    private let shapes = ["circle", "blob", "pebble", "squircle", "tablet", "wedge", "hex", "cloud", "teardrop"]
    private let colors = ["#171717", "#6D7993", "#7F948A", "#AC8797", "#AD987E", "#7195DF", "#9270CF"]
    private var selectedModel: KelvinAgentModel? { store.models.first { $0.id == modelID } }
    private var validProfile: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !soul.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 100 && title.utf8.count <= 200 && soul.utf8.count <= 24000 }
    var body: some View {
        NavigationStack { ScrollView { VStack(alignment: .leading, spacing: 18) {
            KelvinPresence(expression: .idle, bodyColor: KelvinAgentColors.color(color), characterShape: shape).frame(width: 134, height: 134).frame(maxWidth: .infinity)
            Text("Appearance").font(.title2.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 68))], spacing: 9) {
                ForEach(shapes, id: \.self) { item in Button { shape = item } label: { VStack(spacing: 3) { KelvinPresence(animated: false, bodyColor: KelvinAgentColors.color(color), characterShape: item).frame(width: 45, height: 45); Text(item).font(.caption2) }.frame(maxWidth: .infinity).padding(6).background(shape == item ? KelvinDesign.surface : Color.clear, in: RoundedRectangle(cornerRadius: 16)) }.buttonStyle(.plain) }
            }
            HStack { ForEach(colors, id: \.self) { item in Button { color = item } label: { Circle().fill(KelvinAgentColors.color(item)).frame(width: 30, height: 30).overlay { if color == item { Circle().strokeBorder(.white, lineWidth: 3) } }.overlay { Circle().strokeBorder(Color.secondary.opacity(0.3)) } }.buttonStyle(.plain).accessibilityLabel(item) } }
            Text("Name & role").font(.title2.bold())
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            TextField("Role", text: $title).textFieldStyle(.roundedBorder)
            Text("Instructions").font(.headline)
            TextEditor(text: $soul).frame(minHeight: 130).padding(8).scrollContentBackground(.hidden).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 24))
            Text("Model").font(.title2.bold())
            if store.models.isEmpty { Text("No authenticated model reported by the server.").font(.footnote).foregroundStyle(.secondary) }
            Picker("Model", selection: $modelID) { Text("Select available model").tag(""); ForEach(store.models) { Text($0.label).tag($0.id) } }.pickerStyle(.menu)
            if store.backend == "openclaw" { Text("Chat-only policy. Tools, skills and elevated execution remain locked. Changing model or instructions starts a new session; previous history stays on Mac.").font(.footnote).foregroundStyle(.secondary) }
            if let row {
                KelvinPrimaryButton(title: "Save appearance") { Task { _ = await store.mutate("appearance", ["id": row.id, "shape": shape, "color": color]) } }.disabled(store.mutating || !store.connected)
                KelvinPrimaryButton(title: "Save role & instructions") { pendingOperation = "profile"; confirmSession = true }.disabled(!validProfile || store.mutating || !store.connected)
                KelvinPrimaryButton(title: "Save model") { pendingOperation = "model"; confirmSession = true }.disabled(selectedModel == nil || store.mutating || !store.connected)
                if store.backend != "openclaw" { Button("Skills & memory") { tools = true } }
                Button("Archive agent", role: .destructive) { confirmArchive = true }.disabled(store.mutating || !store.connected)
            } else {
                KelvinPrimaryButton(title: "Create agent") { Task { await create() } }.disabled(!validProfile || selectedModel == nil || store.mutating || !store.connected)
            }
            if store.mutating { ProgressView() }; Text(LocalizedStringKey(store.notice)).font(.footnote).foregroundStyle(.secondary)
        }.padding(20) }.navigationTitle(row == nil ? "New agent" : "Manage agent").navigationBarTitleDisplayMode(.inline).toolbar { Button("Close") { dismiss() }.disabled(store.mutating) } }
        .interactiveDismissDisabled(store.mutating)
        .task { if let row { name = row.name; title = row.title; soul = row.soul; shape = row.shape; color = row.color; modelID = row.instance + "\u{1f}" + row.model }; await store.loadModels() }
        .confirmationDialog("Apply changes?", isPresented: $confirmSession, titleVisibility: .visible) { Button("Apply") { Task { await update() } } } message: { Text(store.backend == "openclaw" ? "This starts a new session. Existing history remains on Mac." : "Apply changes to this specialist.") }
        .confirmationDialog("Archive this specialist?", isPresented: $confirmArchive) { Button("Archive", role: .destructive) { if let row { Task { if await store.mutate("archive", ["id": row.id]) { dismiss() } } } } }
        .sheet(isPresented: $tools) { if let row { KelvinAgentTools(store: store, row: row) } }
    }
    private func create() async {
        guard let model = selectedModel, validProfile else { return }
        if await store.mutate("create", ["name": name, "title": title, "soul": soul, "instance": model.instance, "model": model.model, "shape": shape, "color": color]) {
            dismiss()
        }
    }
    private func update() async {
        guard let row else { return }
        if pendingOperation == "profile" { _ = await store.mutate("profile", ["id": row.id, "name": name, "title": title, "soul": soul]) }
        if pendingOperation == "model", let model = selectedModel { _ = await store.mutate("model", ["id": row.id, "instance": model.instance, "model": model.model]) }
    }
}
private struct KelvinAgentTranscript: Identifiable, Equatable {
    let id: String, text: String, user: Bool, author: String, requestID: String?
    let pending: Bool
    init?(_ row: [String: Any]) {
        guard let id = row["id"] as? String else { return nil }; self.id = id
        let card = row["card"] as? [String: Any] ?? [:]
        requestID = card["requestId"] as? String
        pending = requestID != nil && !["resolved", "answered", "dismissed", "expired", "stopped"].contains { card[$0] as? Bool == true }
        let role = row["role"] as? String ?? ""
        user = ["user", "human"].contains(role)
        author = row["author"] as? String ?? (row["from"] as? [String: Any])?["name"] as? String ?? row["botName"] as? String ?? ""
        if requestID != nil { text = ["title", "subtitle", "text", "question", "prompt", "description"].compactMap { card[$0] as? String }.first { !$0.isEmpty } ?? "Permission request" }
        else { guard ["user", "human", "bot", "assistant"].contains(role), let content = row["text"] as? String ?? row["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }; text = content }
    }
}
@MainActor private struct KelvinAgentChat: View {
    @ObservedObject var store: KelvinAgentStore
    let agentID: String
    let initial: KelvinAgentRow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @StateObject private var audio = VoiceInput()
    @State private var history: [KelvinAgentTranscript] = []
    @State private var draft = ""
    @State private var notice = ""
    @State private var loadedThread: String?
    @FocusState private var focused: Bool
    @State private var manage = false
    @State private var voice = false
    @State private var busy = false
    @State private var awaiting = false
    @State private var uncertain = false
    @State private var hasMore = false
    @State private var followsTail = true
    @State private var mentions: Set<String> = []
    @State private var confirmation: KelvinAgentTranscript?
    private var row: KelvinAgentRow { store.rows.first { $0.id == agentID } ?? initial }
    private var available: Bool { store.connected && store.rows.contains { $0.id == agentID } && row.target != nil && loadedThread == row.thread }
    private var canSend: Bool { available && !busy && !awaiting && !uncertain && !row.busy && !audio.recording && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.utf8.count <= (store.backend == "openclaw" ? 24000 : 8000) && (!row.group || !mentions.intersection(Set(row.members)).isEmpty) }
    private var expression: FormaExpression { if !store.connected { return .offline }; if audio.recording { return .listening }; if audio.speaking { return .speaking }; if awaiting || row.busy { return .working }; return row.expression }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    KelvinPresence(expression: expression, audioLevel: CGFloat(audio.amplitude), bodyColor: KelvinAgentColors.color(row.color), characterShape: row.shape).frame(width: 49, height: 49)
                    VStack(alignment: .leading, spacing: 4) { Text(row.name).font(.headline); Text(store.connected ? row.label : "Offline").font(.caption).foregroundStyle(.secondary) }; Spacer()
                    if row.busy || awaiting { Button("Stop", systemImage: "stop.circle") { Task { await stop() } }.labelStyle(.iconOnly).disabled(busy || !available) }
                    Button("Manage", systemImage: "slider.horizontal.3") { manage = true }.labelStyle(.iconOnly).disabled(!store.connected || row.state == "pending")
                }.padding(.horizontal, 20).padding(.vertical, 8)
                if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.vertical, 5) }
                if voice { voicePanel } else { transcript }
                if uncertain { Button("Refresh & acknowledge status") { Task { await store.refresh(); await refresh(); if available && !row.busy { uncertain = false; awaiting = false } } }.font(.caption).padding(6) }
                if !voice { composer }
            }.background(KelvinDesign.background).navigationTitle("Agents").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }; ToolbarItem(placement: .primaryAction) { Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.refresh(); await refresh() } }.labelStyle(.iconOnly) } }
        }
        .task(id: phase) { guard phase == .active else { return }; while !Task.isCancelled { await store.refresh(); await refresh(); do { try await Task.sleep(for: .seconds(8)) } catch { return } } }
        .onDisappear { audio.close() }
        .onChange(of: phase) { _, p in if p != .active { audio.close() } }
        .onChange(of: audio.recording) { old, new in if old && !new && !audio.transcript.isEmpty { draft = audio.transcript } }
        .sheet(isPresented: $manage) { if row.group { KelvinAgentGroupEditor(store: store, row: row) } else { KelvinAgentEditor(store: store, row: row) } }
        .confirmationDialog("Deny this request?", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })) { Button("Deny", role: .destructive) { if let item = confirmation, let id = item.requestID, let thread = row.thread { Task { _ = await store.mutate("respond", ["thread": thread, "request": id, "behavior": "deny"]); await refresh() } }; confirmation = nil } }
    }
    private var transcript: some View {
        ScrollViewReader { proxy in ScrollView { LazyVStack(alignment: .leading, spacing: 22) {
            if hasMore { Text("Recent server history only. Older messages remain on Mac.").font(.caption).foregroundStyle(.secondary) }
            if history.isEmpty { VStack(spacing: 14) { KelvinPresence(expression: expression, bodyColor: KelvinAgentColors.color(row.color), characterShape: row.shape).frame(width: 100, height: 100); Text(row.name).font(.title.bold()); Text(row.title).foregroundStyle(.secondary) }.frame(maxWidth: .infinity).padding(.vertical, 45) }
            ForEach(history) { item in
                if item.user { Text(item.text).textSelection(.enabled).padding(14).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 24)).frame(maxWidth: .infinity, alignment: .trailing) }
                else { VStack(alignment: .leading, spacing: 12) {
                    if !item.author.isEmpty { Text(item.author).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                    KelvinRichResponseView(item.text, onAction: markdown)
                    if item.pending { Text("Review full context on Mac before approving.").font(.caption).foregroundStyle(.secondary); if store.backend != "openclaw" { Button("Deny request", role: .destructive) { confirmation = item } } }
                    HStack(spacing: 20) { Button("Copy", systemImage: "square.on.square") { UIPasteboard.general.string = item.text }.labelStyle(.iconOnly); Button("Read aloud", systemImage: "speaker.wave.2") { if audio.speaking { audio.close() } else { audio.speak(item.text) } }.labelStyle(.iconOnly) }.font(.subheadline).foregroundStyle(.secondary)
                } }
            }
            if awaiting || row.busy { HStack { ProgressView(); Text("Waiting for the actual agent response…").font(.caption).foregroundStyle(.secondary) } }
            Color.clear.frame(height: 1).id("tail")
        }.padding(20) }.scrollDismissesKeyboard(.interactively)
            .onChange(of: history.last?.id) { _, _ in if followsTail { proxy.scrollTo("tail", anchor: .bottom) } }
            .simultaneousGesture(DragGesture().onChanged { _ in followsTail = false })
            .overlay(alignment: .bottomTrailing) { if !followsTail { Button { followsTail = true; proxy.scrollTo("tail", anchor: .bottom) } label: { Image(systemName: "arrow.down.circle.fill").font(.title2).padding(12) }.accessibilityLabel("Latest message") } }
        }
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Message \(row.name)…", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($focused)
                .accessibilityLabel("Message \(row.name)")
            if row.group { ScrollView(.horizontal, showsIndicators: false) { HStack { ForEach(store.rows.filter { row.members.contains($0.id) }) { member in Button { if mentions.contains(member.id) { mentions.remove(member.id) } else { mentions.insert(member.id) } } label: { Label(member.name, systemImage: mentions.contains(member.id) ? "checkmark.circle.fill" : "at").font(.caption).padding(7) }.buttonStyle(.bordered) } } } }
            HStack { Button("Voice", systemImage: "waveform") { focused = false; voice = true }.labelStyle(.iconOnly); Spacer(); Button("Send", systemImage: "arrow.up.circle.fill") { Task { await send() } }.labelStyle(.iconOnly).font(.system(size: 34)).disabled(!canSend) }
        }.padding(14).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 32)).padding(.horizontal, 12).padding(.bottom, 8)
    }
    private var voicePanel: some View {
        ScrollView { VStack(spacing: 22) {
            KelvinPresence(expression: expression, audioLevel: CGFloat(audio.amplitude), bodyColor: KelvinAgentColors.color(row.color), characterShape: row.shape).frame(width: 160, height: 160)
            Text(LocalizedStringKey(audio.recording ? "Listening" : audio.speaking ? "Speaking" : row.busy || awaiting ? "Working" : "Voice")).font(.title2.bold())
            Text("On-device dictation and speech playback. Review text before sending; no live duplex agent transport.").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let error = audio.error { Text(error).font(.caption).foregroundStyle(.secondary) }
            Text(audio.recording ? audio.transcript : draft).textSelection(.enabled)
            HStack(spacing: 22) { Button(LocalizedStringKey(audio.recording ? "Stop listening" : "Speak"), systemImage: audio.recording ? "stop.circle" : "mic.circle") { if audio.recording { audio.stop() } else { Task { await audio.start() } } }.labelStyle(.iconOnly).font(.largeTitle); Button("Send", systemImage: "arrow.up.circle.fill") { Task { await send() } }.labelStyle(.iconOnly).font(.largeTitle).disabled(!canSend); Button("Text", systemImage: "keyboard") { audio.close(); voice = false }.labelStyle(.iconOnly).font(.title) }
            if let last = history.last(where: { !$0.user && $0.requestID == nil }) { Text(last.text).font(.subheadline).textSelection(.enabled); Button(LocalizedStringKey(audio.speaking ? "Stop playback" : "Read response")) { if audio.speaking { audio.close() } else { audio.speak(last.text) } } }
        }.padding(24) }
    }
    private func markdown(_ action: MarkdownAction) { switch action { case .copyCode(let text): UIPasteboard.general.string = text; case .openLink(let url): if ["https", "http"].contains(url.scheme?.lowercased() ?? "") { openURL(url) }; default: break } }
    private func refresh() async {
        guard !busy else { return }
        guard store.connected else { if !store.hasRoster { history = []; loadedThread = nil; awaiting = false; audio.close() }; return }
        guard let target = row.target else { return }
        let thread = row.thread
        if loadedThread != thread { history = []; loadedThread = nil; awaiting = false }
        do { let r = try await store.api.call("history", target); try Task.checkCancellation(); guard row.thread == thread else { return }; history = (r["messages"] as? [[String: Any]] ?? []).compactMap(KelvinAgentTranscript.init); loadedThread = thread; hasMore = r["hasMore"] as? Bool == true; if !row.busy { awaiting = false }; if !uncertain { notice = "" } } catch is CancellationError {} catch {
            notice = error.localizedDescription
            if (error as? KelvinAgentsFailure)?.denied == true { history = []; loadedThread = nil; awaiting = false; audio.close(); await store.refresh() }
        }
    }
    private func send() async {
        guard canSend, var target = row.target else { return }; busy = true; followsTail = true; let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        target["text"] = text; target["sendId"] = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(); if row.group { target["mentions"] = Array(mentions.intersection(Set(row.members))).sorted() }
        if await store.mutate("send", target) { draft = ""; awaiting = true; notice = "" } else { uncertain = true; notice = "Submission not confirmed. Inspect server history before resending." }
        busy = false; await refresh()
    }
    private func stop() async { guard let target = row.target else { return }; busy = true; if let job = row.engineeringID { _ = await store.mutate("engineering-stop", ["id": job]) } else { _ = await store.mutate("stop", target) }; busy = false; await refresh() }
}

@MainActor private struct KelvinAgentGroupEditor: View {
    @ObservedObject var store: KelvinAgentStore
    let row: KelvinAgentRow?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var members: Set<String> = []
    var body: some View { NavigationStack { List {
        if row == nil { TextField("Group name", text: $name) }
        Section("Members · 1–4") { ForEach(store.rows.filter { !$0.manager && !$0.group && $0.state != "pending" }) { agent in
            Button { if members.contains(agent.id) { members.remove(agent.id) } else if members.count < 4 { members.insert(agent.id) } } label: { HStack { Text(agent.name); Spacer(); if members.contains(agent.id) { Image(systemName: "checkmark") } } }
        } }
        Text(LocalizedStringKey(store.notice)).font(.footnote).foregroundStyle(.secondary)
        Button("Save") { Task { let body: [String: Any] = row.map { ["id": $0.id, "members": Array(members).sorted()] } ?? ["name": name, "members": Array(members).sorted()]; if await store.mutate(row == nil ? "group-create" : "group-members", body) { dismiss() } } }.disabled(members.isEmpty || (row == nil && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || store.mutating)
    }.navigationTitle("Team conversation").toolbar { Button("Close") { dismiss() } } }.task { if let row { members = Set(row.members); name = row.name } }.interactiveDismissDisabled(store.mutating) }
}
@MainActor private struct KelvinAgentTools: View {
    @ObservedObject var store: KelvinAgentStore
    let row: KelvinAgentRow
    @Environment(\.dismiss) private var dismiss
    @State private var skills: [Skill] = []
    @State private var memory = ""
    @State private var hash = ""
    @State private var notice = ""
    private struct Skill: Identifiable { let id: String; let enabled: Bool }
    var body: some View { NavigationStack { ScrollView { VStack(alignment: .leading, spacing: 16) {
        Text("Skills").font(.title2.bold())
        Button("Load skills") { Task { await loadSkills() } }
        ForEach(skills) { skill in Toggle(skill.id, isOn: Binding(get: { skill.enabled }, set: { value in Task { _ = await store.mutate("skill-toggle", ["id": row.id, "name": skill.id, "enabled": value]); await loadSkills() } })).disabled(store.mutating) }
        Text("Memory").font(.title2.bold())
        Button("Load memory") { Task { await loadMemory() } }
        if !hash.isEmpty { TextEditor(text: $memory).frame(minHeight: 160).background(KelvinDesign.surface); Button("Save memory") { Task { if await store.mutate("memory-write", ["id": row.id, "expected": hash, "text": memory]) { await loadMemory() } } }.disabled(store.mutating) }
        Text(LocalizedStringKey(notice.isEmpty ? store.notice : notice)).font(.footnote).foregroundStyle(.secondary)
    }.padding(20) }.navigationTitle("Skills & memory").toolbar { Button("Close") { dismiss() } } }.interactiveDismissDisabled(store.mutating) }
    private func loadSkills() async { do { let r = try await store.api.call("skills", ["id": row.id]); skills = (r["skills"] as? [[String: Any]] ?? []).compactMap { v in guard let name = v["name"] as? String ?? v["id"] as? String else { return nil }; return Skill(id: name, enabled: v["enabled"] as? Bool == true) }; notice = "" } catch { notice = error.localizedDescription } }
    private func loadMemory() async { do { let r = try await store.api.call("memory", ["id": row.id]); memory = r["text"] as? String ?? ""; hash = r["hash"] as? String ?? ""; notice = "" } catch { notice = error.localizedDescription } }
}
@MainActor private struct KelvinAgentEngineering: View {
    @ObservedObject var store: KelvinAgentStore
    @Environment(\.dismiss) private var dismiss
    @State private var jobs: [Job] = []
    @State private var details = ""
    @State private var notice = ""
    @State private var pending: Job?
    @State private var operation = ""
    private struct Job: Identifiable { let id: String, goal: String, status: String, stage: String }
    var body: some View { NavigationStack { ScrollView { VStack(alignment: .leading, spacing: 16) {
        Text("Engineering").font(.largeTitle.bold()); Text("Existing Mac workflows. Approval and resume remain on Mac.").font(.subheadline).foregroundStyle(.secondary)
        ForEach(jobs) { job in VStack(alignment: .leading, spacing: 9) {
            Text(job.goal).font(.headline); Text(job.status + " · " + job.stage).font(.caption).foregroundStyle(.secondary)
            HStack { Button("Details") { Task { await inspect(job) } }; Spacer(); if job.status == "ready" { Button("Start") { pending = job; operation = "start" } }; Button("Pause") { pending = job; operation = "pause" }; Button("Stop", role: .destructive) { pending = job; operation = "stop" } }.font(.caption).disabled(store.mutating)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 28)) }
        if !details.isEmpty { Text(details).font(.footnote).textSelection(.enabled) }; Text(LocalizedStringKey(notice.isEmpty ? store.notice : notice)).font(.footnote).foregroundStyle(.secondary)
    }.padding(20) }.toolbar { Button("Close") { dismiss() }; Button("Refresh") { Task { await refresh() } } } }.task { await refresh() }
        .confirmationDialog("Confirm workflow operation", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) { Button(operation.capitalized) { if let job = pending { Task { _ = await store.mutate("engineering-" + operation, ["id": job.id]); await refresh() } }; pending = nil } }
    }
    private func refresh() async { do { let r = try await store.api.call("engineering-list"); jobs = (r["jobs"] as? [[String: Any]] ?? []).compactMap { v in guard let id = v["id"] as? String else { return nil }; return Job(id: id, goal: v["goal"] as? String ?? id, status: v["status"] as? String ?? "unknown", stage: v["stage"] as? String ?? "") }; notice = "" } catch { notice = error.localizedDescription } }
    private func inspect(_ job: Job) async { do { let r = try await store.api.call("engineering-details", ["id": job.id]); let data = try JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]); details = String(data: data, encoding: .utf8) ?? "" } catch { notice = error.localizedDescription } }
}
