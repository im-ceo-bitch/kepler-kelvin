import SwiftUI
import UniformTypeIdentifiers
import PDFKit

private enum KelvinTab: String, CaseIterable {
    case chat = "Kelvin", tasks = "Tasks", vault = "Vault", services = "Services", profile = "You"
    var icon: String { switch self { case .chat: return "bubble.left"; case .tasks: return "checklist"; case .vault: return "lock.shield"; case .services: return "square.grid.2x2"; case .profile: return "person.crop.circle" } }
}

private enum KelvinPage: String, CaseIterable, Identifiable {
    case discover = "Discover", infrastructure = "Infrastructure", browser = "Browser"
    case home = "Home", conversations = "Conversations", chat = "Conversation", activity = "Activity", workspaces = "Workspaces", connections = "Connections", memory = "Memory", vault = "Vault", personal = "Personal"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: return "house"
        case .discover: return "compass.drawing"
        case .browser: return "globe"
        case .infrastructure: return "desktopcomputer"
        case .conversations, .chat: return "bubble.left.and.bubble.right"
        case .activity: return "waveform.path"
        case .workspaces: return "square.stack"
        case .connections: return "link"
        case .memory: return "books.vertical"
        case .vault: return "lock.shield"
        case .personal: return "person.crop.circle"
        }
    }
}

private enum KelvinAppearance: String, CaseIterable {
    case system = "System", light = "Light", dark = "Dark"
    var scheme: ColorScheme? { self == .system ? nil : self == .light ? .light : .dark }
}

@MainActor struct RootView: View {
    @StateObject private var state = AppState()
    @AppStorage("kelvin.understanding.learningEnabled") private var learningEnabled = false
    @AppStorage("kelvin.ui.appearance") private var appearance = KelvinAppearance.system.rawValue
    @AppStorage("kelvin.ui.introductionSeen") private var introductionSeen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var page: KelvinPage = .home
    @State private var basicMode = true
    @State private var showAdvanced = false
    @State private var setupProvider: Provider?
    @State private var setupKey = ""
    @State private var setupModels: [String] = []
    @State private var setupModel = ""
    @State private var setupNotice = ""
    @State private var setupBusy = false
    @State private var chatDrafts: [UUID: String] = [:]
    @State private var homeDraft = ""
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var drawer = false
    @State private var started = false
    @State private var launchRevealing = true
    @State private var launchCollapsed = false
    @State private var launchStarted = Date()
    @State private var operation = false
    @State private var showIntro = false
    @State private var introStep = 0
    @State private var showVoiceInfo = false
    @State private var renamingChat: Conversation?
    @State private var renameText = ""
    @State private var showRename = false
    @State private var deletingChat: Conversation?
    @State private var showChatDelete = false
    @State private var showArchived = false
    @State private var importingText = false
    @State private var pendingText: String?
    @State private var importWorkspace: UUID?
    @State private var importConversation: UUID?
    @State private var confirmText = false
    @State private var showWorkspacePicker = false
    @State private var confirmDraftDiscard = false
    @State private var pendingWorkspace: UUID?
    @State private var provider: Provider = .gemini
    @State private var model = ""
    @State private var endpoint = ""
    @State private var routing = RoutingPolicy()
    @State private var key = ""
    @State private var vaultProvider: Provider = .gemini
    @State private var configs: [UUID: ModelConfig] = [:]
    @State private var prompt = ""
    @State private var name = ""
    @State private var search = ""
    @State private var memorySearch = ""
    @State private var memoryDraft = ""
    @State private var memoryCategory: MemoryCategory = .preferences
    @State private var discoveryAnswer = ""
    @State private var linkFrom: UUID?
    @State private var linkTo: UUID?
    @State private var linkRelation = ""
    @State private var gatewayOrigin = ""
    @State private var gatewayToken = ""
    @State private var remotePrompt = ""
    @State private var dedicatedGateway = false
    @State private var confirmRemoteRun = false
    @State private var cloudOrigin = ""
    @State private var cloudToken = ""
    @State private var confirmAccountDelete = false
    @State private var localSHA256 = ""
    @State private var importingLocalModel = false
    @State private var confirmLocalRemove = false
    @State private var backupCode = ""
    @State private var confirmCloudBackup = false
    @State private var confirmCloudDelete = false
    @State private var share = false
    @State private var editing: MemoryRecord?
    @State private var editor = false
    @State private var deleting: MemoryRecord?
    @State private var confirmDelete = false
    @State private var doc = ArchiveDocument(data: Data())
    @State private var exporting = false
    @State private var importing = false
    @State private var confirmExport = false
    @State private var confirmRemoveKey = false
    @State private var chatOutcome: FormaExpression = .idle
    @FocusState private var composerFocused: Bool

    private var workspaceName: String { state.workspaces.first { $0.id == state.workspace }?.name ?? "Workspace" }
    private var currentChat: Conversation? { state.conversations.first { $0.id == state.conversation } }
    private var canChangeContext: Bool { started && !operation }
    private var ready: Bool { started && state.workspace != nil && !operation }
    private var modelID: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validModel: Bool {
        (provider == .onDevice ? state.localModelInstalled && modelID == "kelvin-local" : modelID.range(of: "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$", options: .regularExpression) != nil) && (provider != .gemini || !modelID.contains(":")) && (provider != .local || endpoint.hasPrefix("https://"))
    }
    private var inputBytes: Int { prompt.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count }
    private var historyBytes: Int {
        guard page == .chat, state.conversation != nil else { return 0 }
        return (currentChat?.messages.suffix(11) ?? []).reduce(0) { $0 + $1.text.utf8.count }
    }
    private var exceedsBudget: Bool { inputBytes > 24_000 }
    private var effectiveBasic: Bool { basicMode || currentChat?.localOnly == true }
    private var canSend: Bool { ready && !state.busy && state.activeCount < 3 && (effectiveBasic || LocalIntelligence.isLocalCommand(prompt) || (routing.mode == .manual ? validModel : (try? routing.candidates(primary: ModelConfig(provider: provider, model: modelID, endpoint: provider == .local ? endpoint : nil))) != nil)) && inputBytes > 0 && !exceedsBudget }
    private var expression: FormaExpression { state.busy ? .thinking : chatOutcome }
    private var visibleChats: [Conversation] {
        state.conversations.reversed().filter { c in
            (c.archived == true) == showArchived && (search.isEmpty || displayTitle(c).localizedCaseInsensitiveContains(search) || c.messages.contains { $0.text.localizedCaseInsensitiveContains(search) })
        }.sorted { ($0.pinned == true ? 1 : 0) > ($1.pinned == true ? 1 : 0) }
    }
    private func displayTitle(_ chat: Conversation) -> String {
        if chat.title != "Conversation" { return chat.title }
        return chat.messages.first(where: { $0.role == .user }).map { String($0.text.prefix(80)) } ?? "New conversation"
    }
    private func setPage(_ target: KelvinPage) {
        composerFocused = false
        if page == .vault && target != .vault { key = "" }; if page == .connections && target != .connections { gatewayToken = ""; remotePrompt = ""; dedicatedGateway = false; cloudToken = "" }
        if target == .vault && page != .vault { key = "" }
        if target == .conversations && page != .conversations { showArchived = false }
        if target == .home && page != .home && state.conversation == nil { chatOutcome = .idle }
        page = target
        setDrawer(false)
    }
    private func closeDrawer() { setDrawer(false) }
    private func setDrawer(_ open: Bool) {
        if open { composerFocused = false }
        drawer = open
    }
    private func newConversation() {
        guard canChangeContext else { return }
        saveDraft(); state.conversation = nil; homeDraft = ""; prompt = ""; chatOutcome = .idle; state.status = ""
        setPage(.home) // Create the stored conversation only when its first message is sent.
    }
    private func openConversation(_ c: Conversation) {
        guard (canChangeContext || (state.busy && c.id == state.conversation)), c.workspaceID == state.workspace else { return }
        if state.conversation != c.id { saveDraft(); prompt = chatDrafts[c.id] ?? "" }
        state.conversation = c.id; chatOutcome = .idle; setPage(.chat)
    }
    private func saveDraft() { if let id = state.conversation { chatDrafts[id] = prompt } else { homeDraft = prompt } }
    private func rememberConfig() {
        if let w = state.workspace {
            let config = ModelConfig(provider: provider, model: model, endpoint: provider == .local ? endpoint : nil)
            configs[w] = config
            if validModel, let data = try? JSONEncoder().encode(config) { UserDefaults.standard.set(data, forKey:"kelvin.config.\(w.uuidString)") }
        }
    }
    private func restoreConfig() {
        let config = state.workspace.flatMap { id in configs[id] ?? UserDefaults.standard.data(forKey:"kelvin.config.\(id.uuidString)").flatMap { try? JSONDecoder().decode(ModelConfig.self,from:$0) } }
        basicMode = config == nil || (state.workspace.map { UserDefaults.standard.bool(forKey: "kelvin.basic.\($0.uuidString)") } ?? true); chatDrafts = [:]; homeDraft = ""
        provider = config?.provider ?? .gemini; model = config?.model ?? ""; endpoint = config?.endpoint ?? ""
        routing = state.workspace.flatMap { UserDefaults.standard.data(forKey: "kelvin.routing.\($0.uuidString)") }.flatMap { try? JSONDecoder().decode(RoutingPolicy.self, from: $0) } ?? RoutingPolicy()
        vaultProvider = provider == .onDevice ? .gemini : provider; key = ""; prompt = ""; search = ""; memorySearch = ""; discoveryAnswer = ""; linkFrom = nil; linkTo = nil; linkRelation = ""; gatewayOrigin = ""; gatewayToken = ""; remotePrompt = ""; dedicatedGateway = false; cloudOrigin = ""; cloudToken = ""; backupCode = ""; chatOutcome = .idle
    }
    private func changeWorkspace(_ id: UUID) {
        guard canChangeContext else { return }
        if id == state.workspace { return }
        rememberConfig(); operation = true; state.status = ""
        Task { await state.select(id); restoreConfig(); state.conversation = nil; operation = false; setPage(.home) }
    }
    private func requestWorkspace(_ id: UUID) {
        guard id != state.workspace, canChangeContext else { return }
        if !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pendingWorkspace = id
            if showWorkspacePicker { showWorkspacePicker = false } else { confirmDraftDiscard = true }
        } else { showWorkspacePicker = false; changeWorkspace(id) }
    }
    private func createWorkspace() {
        guard canChangeContext, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines), old = state.workspace
        rememberConfig(); operation = true; state.status = ""
        Task {
            await state.addWorkspace(n)
            if state.workspace != old { name = ""; restoreConfig(); state.conversation = nil; setPage(.home) }
            operation = false
        }
    }
    private func readDocument(_ url:URL) throws -> String {
        if url.pathExtension.lowercased() == "pdf" {
            guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size > 0, size <= 20_000_000, let doc = PDFDocument(url:url), !doc.isLocked, (1...100).contains(doc.pageCount) else { throw KelvinError.invalidInput }
            var text = ""
            for i in 0..<doc.pageCount {
                if let page = doc.page(at:i)?.string, !page.isEmpty { text += "\n[Page \(i+1)]\n" + page }
                guard text.utf8.count <= 16_000 else { throw KelvinError.budgetExceeded }
            }
            guard !text.isEmpty else { throw KelvinError.invalidInput }; return text
        }
        let handle = try FileHandle(forReadingFrom:url); defer {try? handle.close()}
        let bytes = try handle.read(upToCount:16_001) ?? Data(); guard bytes.count <= 16_000, let text = String(data:bytes,encoding:.utf8), !text.isEmpty else { throw KelvinError.invalidInput }; return text
    }
    private func send() {
        guard canSend else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = ModelConfig(provider: provider, model: modelID, endpoint: provider == .local ? endpoint : nil)
        let needsConversation = page == .home || state.conversation == nil
        let useBasic = effectiveBasic
        guard !exceedsBudget else { state.status = "The message and recent history exceed the provider input limit."; return }
        operation = true; state.status = ""; chatOutcome = .idle; composerFocused = false
        Task {
            if needsConversation { state.conversation = nil; await state.newChat() }
            if state.conversation != nil {
                if state.send(text, config: config, policy: routing, basic: useBasic) { prompt = ""; homeDraft = ""; if let id = state.conversation { chatDrafts[id] = nil }; setPage(.chat) }
            }
            operation = false
        }
    }

    var body: some View { fileDialogs }

    private var rootLayout: some View {
        GeometryReader { geo in
            let regular = horizontalSizeClass == .regular && geo.size.width >= 700
            Group {
                if regular {
                    HStack(spacing: 0) {
                        sidebar(permanent: true).frame(width: 285)
                        Divider()
                        mainSurface(regular: true)
                    }
                } else {
                    KelvinDrawerShell(isOpen: drawer, onRequest: setDrawer,
                        sidebar: sidebar(permanent: false), content: mainSurface(regular: false),
                        gestureEnabled: started && !launchRevealing && !operation && page != .browser)
                }
            }
            .background(KelvinDesign.background)
            .onChange(of: regular) { _, isRegular in if isRegular { setDrawer(false) } }
        }
    }

    private func mainSurface(regular: Bool) -> some View {
        VStack(spacing: 0) {
            header(regular: regular)
            if state.activeCount > 0 && page != .chat { activeRequestBar }
            if !state.status.isEmpty && !state.busy && page != .chat { statusBar }
            if !started { Spacer(); ProgressView("Opening Kelvin…"); Spacer() }
            else {
                pageBody.frame(maxWidth: .infinity, maxHeight: .infinity)
                if !composerFocused { tabBar }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(KelvinDesign.background)
    }

    private var launchLayout: some View {
        rootLayout
            .allowsHitTesting(!launchRevealing)
            .accessibilityHidden(launchRevealing)
            .overlay {
                if launchRevealing {
                    KelvinLaunchMark(collapsed: launchCollapsed)
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
    }

    private func finishLaunch() async {
        guard started, launchRevealing else { return }
        let remaining = max(0, 0.82 - Date().timeIntervalSince(launchStarted))
        if !reduceMotion { try? await Task.sleep(for: .seconds(remaining)) }
        guard !Task.isCancelled else { return }
        if !reduceMotion {
            withAnimation(.easeInOut(duration: 0.42)) { launchCollapsed = true }
            try? await Task.sleep(for: .milliseconds(420))
        }
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { launchRevealing = false }
        if !reduceMotion { try? await Task.sleep(for: .milliseconds(220)) }
        guard !Task.isCancelled else { return }
        if !introductionSeen { introStep = 0; showIntro = true }
    }

    private var lifecycleView: some View {
        launchLayout
        .preferredColorScheme(KelvinAppearance(rawValue: appearance)?.scheme)
        .task {
            guard !started else { return }
            await state.start(); restoreConfig(); state.conversation = nil; started = true
        }
        .task(id: started) { await finishLaunch() }
        .onChange(of: state.busy) { old, new in
            if old && !new {
                chatOutcome = state.status == "Completed" ? .success : state.status.localizedCaseInsensitiveContains("cancel") ? .idle : .error
            }
        }
        .onChange(of: vaultProvider) { _, _ in key = "" }
        .onChange(of: page) { old, _ in if old == .connections { rememberConfig() } }
        .task(id: chatOutcome) {
            if chatOutcome == .success { try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled && chatOutcome == .success { chatOutcome = .idle } }
        }
    }

    private var sheetView: some View {
        lifecycleView
        .sheet(isPresented: Binding(get: { setupProvider != nil }, set: { if !$0 { clearSetup() } })) { providerSetup.interactiveDismissDisabled(setupBusy) }
        .onChange(of: scenePhase) { _, phase in if phase == .background { key = ""; setupKey = ""; setupModels = []; setupModel = "" } }
        .sheet(isPresented: $showIntro, onDismiss: { introductionSeen = true }) { introduction }
        .sheet(isPresented: $editor, onDismiss: clearMemoryDraft) { memoryEditor }
        .sheet(isPresented: $showVoiceInfo) { KelvinVoiceView(state: state, config: ModelConfig(provider: provider, model: modelID, endpoint: provider == .local ? endpoint : nil), routing: routing, basic: effectiveBasic).onDisappear { if state.conversation != nil { setPage(.chat) } } }
    }

    private var conversationDialogs: some View {
        sheetView
        .alert("Rename conversation", isPresented: $showRename) { TextField("Title", text: $renameText); Button("Save") { if let c = renamingChat { let title = renameText; Task { await state.updateChat(c, title: title) } } }; Button("Cancel", role: .cancel) {} }
        .confirmationDialog("Delete conversation permanently?", isPresented: $showChatDelete) { Button("Delete", role: .destructive) { if let c = deletingChat { Task { await state.deleteChat(c); if state.conversation == nil { setPage(.conversations) } } } } }
        .confirmationDialog("Insert document text into this draft?", isPresented: $confirmText) { Button("Insert for review") { if let text = pendingText, state.workspace == importWorkspace, state.conversation == importConversation { prompt += text }; pendingText = nil }; Button("Cancel", role: .cancel) { pendingText = nil } } message: { Text("Text will be visible in the draft. It is not sent until you submit the message.") }
        .sheet(isPresented: $showWorkspacePicker, onDismiss: { if pendingWorkspace != nil { confirmDraftDiscard = true } }) { workspacePicker }
        .confirmationDialog("Switch workspace and discard the unsent message?", isPresented: $confirmDraftDiscard, titleVisibility: .visible) {
            Button("Switch workspace", role: .destructive) { if let id = pendingWorkspace { changeWorkspace(id) }; pendingWorkspace = nil }
            Button("Keep draft", role: .cancel) { pendingWorkspace = nil }
        } message: { Text("Saved conversations remain in their original workspace.") }
    }

    private var privacyDialogs: some View {
        conversationDialogs
        .confirmationDialog("Export memory and conversations?", isPresented: $confirmExport, titleVisibility: .visible) {
            Button("Export unencrypted .kelvin") { exportArchive() }
        } message: { Text("The archive is not encrypted and excludes Vault credentials. Save it privately.") }
        .confirmationDialog("Delete this memory?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete memory", role: .destructive) { deleteSelectedMemory() }
        } message: { Text("This removes the record from the current local workspace.") }
        .confirmationDialog("Remove this provider credential?", isPresented: $confirmRemoveKey, titleVisibility: .visible) {
            Button("Remove key", role: .destructive) { let selected = vaultProvider, origin = endpoint; operation = true; key = ""; Task { await state.removeKey(selected, endpoint: selected == .local ? origin : nil); operation = false } }
        }
    }

    private var cloudDialogs: some View {
        privacyDialogs
        .confirmationDialog("Permanently delete this cloud account?",isPresented:$confirmAccountDelete) {
            Button("Delete account and revoke its sessions",role:.destructive) { let origin = cloudOrigin; operation = true; Task { await state.disconnectCloud(origin:origin,delete:true); operation = false } }
        } message: { Text("This does not delete the local memory or iCloud backups.") }
        .confirmationDialog("Upload this workspace to your private iCloud?", isPresented:$confirmCloudBackup) {
            Button("Upload memory and conversations") { operation = true; Task { await state.backupMemory(); operation = false } }
        } message: { Text("This sends a copy of the selected workspace to iCloud. It is not continuous sync.") }
        .confirmationDialog("Delete the identified iCloud backup?", isPresented:$confirmCloudDelete) {
            Button("Delete backup",role:.destructive) { let code = backupCode; operation = true; Task { await state.deleteBackup(code); operation = false } }
        }
    }

    private var fileDialogs: some View {
        cloudDialogs
        .fileExporter(isPresented: $exporting, document: doc, contentType: .kelvinMemory, defaultFilename: "memory.kelvin") { result in
            doc = ArchiveDocument(data: Data()); if case .failure(let error) = result { state.status = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importerContentTypes, onCompletion: handleImportedFile)
        .confirmationDialog("Remove downloaded model weights?",isPresented:$confirmLocalRemove) { Button("Remove model",role:.destructive) { operation = true; Task { await state.removeLocalModel(); operation = false } } }
    }

    private var importerContentTypes: [UTType] {
        if importingText { return [.plainText, .commaSeparatedText, .json, .pdf] }
        if importingLocalModel { return [.data] }
        return [.kelvinMemory, .json, .data]
    }

    private func handleImportedFile(_ result: Result<URL, Error>) {
        if importingText {
            importingText = false
            do {
                let url = try result.get()
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let text = try readDocument(url)
                pendingText = "\n\n--- Imported document: \(url.lastPathComponent) ---\n\(text)"
                confirmText = true
            } catch { state.status = "Unable to import document: \(error.localizedDescription)" }
        } else if importingLocalModel {
            importingLocalModel = false
            do {
                let url = try result.get()
                let checksum = localSHA256
                localSHA256 = ""; operation = true
                Task { await state.installLocalModel(url, sha256: checksum); operation = false }
            } catch { state.status = error.localizedDescription }
        } else { importArchive(result) }
    }

    private func header(regular: Bool) -> some View {
        HStack(spacing: 10) {
            if !regular { KelvinIconButton(symbol: "line.3.horizontal.decrease", label: "Open navigation") { setDrawer(true) } }
            else { KelvinPresence(animated: false).frame(width: 34) }
            Spacer(minLength: 0)
            if page == .home { KelvinWordmark(width: 88) }
            else if page == .chat {
                VStack(spacing: 2) {
                    Text(currentChat.map(displayTitle) ?? "Conversation").font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(workspaceName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }.accessibilityAddTraits(.isHeader)
            }
            else { Text(page.rawValue).font(.headline).lineLimit(2).accessibilityAddTraits(.isHeader) }
            Spacer(minLength: 0)
            KelvinIconButton(symbol: "square.and.pencil", label: "New conversation", action: newConversation).disabled(!canChangeContext)
        }.padding(.horizontal, 12).padding(.vertical, 3)
    }
    private var activeRequestBar: some View {
        Button { setPage(.activity) } label: { HStack { ProgressView(); Text("\(state.activeCount) active requests").font(.footnote.weight(.medium)); Spacer(); Image(systemName: "chevron.right").font(.caption) } }.buttonStyle(.plain)
            .padding(.horizontal, 20).padding(.vertical, 8).background(KelvinDesign.surface)
    }
    private var statusBar: some View {
        HStack(alignment: .top) {
            Text(state.status).font(.footnote).textSelection(.enabled)
            Spacer(minLength: 4)
            KelvinIconButton(symbol: "xmark", label: "Dismiss status") { state.status = "" }
        }.padding(.leading, 20).background(KelvinDesign.surface)
    }
    @ViewBuilder private var pageBody: some View {
        switch page {
        case .home: home
        case .discover: discoverView
        case .browser: KelvinBrowserPage().id(state.workspace)
        case .infrastructure: infrastructureView
        case .chat: conversationView
        case .conversations: conversationsView
        case .activity: activityView
        case .workspaces: workspacesView
        case .connections: servicesView
        case .memory: memoryView
        case .vault: vaultView
        case .personal: personalView
        }
    }

    private func sidebar(permanent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { KelvinWordmark(); Spacer(); if !permanent { KelvinIconButton(symbol: "xmark", label: "Close navigation", action: closeDrawer) } }
                .padding(.horizontal, 12).padding(.bottom, 10)
            Button { pendingWorkspace = nil; closeDrawer(); showWorkspacePicker = true } label: {
                HStack { Image(systemName: "square.stack"); VStack(alignment: .leading) { Text(workspaceName).font(.headline).lineLimit(2); Text("Current workspace").font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "chevron.up.chevron.down").font(.caption) }
                    .padding(12).frame(minHeight: 52).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(.plain).disabled(operation).padding(.horizontal, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    Button(action: newConversation) { navLabel("New conversation", icon: "square.and.pencil") }.buttonStyle(.plain).disabled(!canChangeContext)
                    groupLabel("YOUR KELVIN")
                    ForEach([KelvinPage.workspaces, .activity, .vault, .connections, .memory, .discover]) { navRow($0) }
                    Divider().padding(.vertical, 8)
                    TextField("Search conversations", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal, 10)
                    groupLabel("PINNED")
                    ForEach(visibleChats.filter { $0.pinned == true && $0.archived != true }) { c in sidebarChat(c) }
                    groupLabel("CONVERSATIONS")
                    ForEach(visibleChats.filter { $0.pinned != true && $0.archived != true }) { c in sidebarChat(c) }
                    if visibleChats.isEmpty { Text("No conversations").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12) }
                    navRow(.conversations)
                }.padding(.top, 10)
            }.scrollDismissesKeyboard(.interactively)
            Divider(); navRow(.personal).padding(.top, 5)
        }.padding(.vertical, 12).padding(.horizontal, 6).background(KelvinDesign.background)
    }
    private func sidebarChat(_ c: Conversation) -> some View {
        Button { openConversation(c) } label: {
            HStack(spacing: 2) { navLabel(displayTitle(c), icon: c.pinned == true ? "pin" : "bubble.left"); if state.runningIDs.contains(c.id) { ProgressView().controlSize(.small).padding(.trailing, 8) } }
                .background(state.conversation == c.id ? KelvinDesign.surface : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).disabled(!canChangeContext).contextMenu { chatActions(c) }
    }
    private var selectedTab: KelvinTab {
        switch page { case .home, .chat, .conversations: return .chat; case .activity: return .tasks; case .vault: return .vault; case .connections, .infrastructure, .browser: return .services; default: return .profile }
    }
    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(KelvinTab.allCases, id: \.self) { tab in
                Button {
                    switch tab { case .chat: setPage(state.conversation == nil ? .home : .chat); case .tasks: setPage(.activity); case .vault: setPage(.vault); case .services: setPage(.connections); case .profile: setPage(.personal) }
                } label: {
                    VStack(spacing: 4) { Image(systemName: tab.icon).font(.system(size: 21, weight: selectedTab == tab ? .semibold : .regular)); Text(tab.rawValue).font(.caption2).lineLimit(1).minimumScaleFactor(0.75) }
                        .foregroundStyle(selectedTab == tab ? Color.primary : Color.secondary).frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
            }
        }.padding(.horizontal, 8).padding(.vertical, 5).background(.regularMaterial).overlay(alignment: .top) { Divider() }
    }
    private func groupLabel(_ label: String) -> some View { Text(label).font(.caption2.weight(.medium)).tracking(1).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 15).padding(.bottom, 4) }
    private func navLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 12) { Image(systemName: icon).frame(width: 23); Text(title).font(.subheadline).lineLimit(2); Spacer(minLength: 0) }
            .padding(.horizontal, 12).padding(.vertical, 9).frame(minHeight: 44).contentShape(Rectangle())
    }
    private func navRow(_ target: KelvinPage) -> some View {
        Button { setPage(target) } label: { navLabel(target.rawValue, icon: target.icon).background(page == target ? KelvinDesign.surface : Color.clear, in: RoundedRectangle(cornerRadius: 12)) }.buttonStyle(.plain).disabled(operation)
    }

    private var home: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
            ScrollView {
                VStack(spacing: 14) {
                    KelvinPresence(expression: expression).frame(maxWidth: composerFocused ? 92 : 205)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: composerFocused)
                    Text(greeting).font(.system(.largeTitle, design: .default, weight: .medium)).tracking(-0.9).multilineTextAlignment(.center)
                    Text(effectiveBasic ? "Let’s get to know each other." : "What shall we do today?").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if effectiveBasic {
                        Label("Kelvin Basic · on this device", systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
                        if state.discoveryQuestion != nil { Button("Get to know me") { setPage(.discover) }.buttonStyle(.bordered) }
                        Button("Connect more intelligence") { setPage(.connections) }.font(.subheadline)
                    }
                    if state.workspace == nil { Text("Local workspace unavailable. Review the status above.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    
                }.padding(24).frame(maxWidth: .infinity).frame(minHeight: geo.size.height)
            }.scrollDismissesKeyboard(.interactively)
            }
            composer
        }
    }
    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        return hour < 12 ? "Good morning." : hour < 18 ? "Good afternoon." : "Good evening."
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if exceedsBudget {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Message and history exceed the input limit", systemImage: "exclamationmark.circle").font(.caption.weight(.medium))
                    Text("Shorten the message or start a new conversation. Saved history is unchanged.").font(.caption2).foregroundStyle(.secondary)
                }.padding(.horizontal, 8).padding(.top, 5).accessibilityElement(children: .combine)
            } else if !effectiveBasic && !validModel && ready {
                Button { setPage(.connections) } label: {
                    Label("Choose a model or use Kelvin Basic", systemImage: "link").font(.caption.weight(.medium))
                }.buttonStyle(.plain).padding(.horizontal, 8).frame(minHeight: 44)
            }
            TextField("Message Kelvin…", text: $prompt, axis: .vertical)
                .font(.body).lineLimit(1...5).focused($composerFocused).padding(.horizontal, 8).padding(.top, 7)
                .disabled(!ready || state.busy)
            if dynamicTypeSize.isAccessibilitySize { contextButton.padding(.horizontal, 6) }
            HStack(spacing: 4) {
                KelvinIconButton(symbol: "plus", label: "Import text or PDF document") { importWorkspace = state.workspace; importConversation = state.conversation; importingText = true; importing = true }.disabled(!ready || state.busy)
                if !dynamicTypeSize.isAccessibilitySize { contextButton }
                Spacer(minLength: 0)
                if state.busy {
                    KelvinIconButton(symbol: "stop.fill", label: "Stop request", prominent: true) { state.stop() }.disabled(state.status == "Cancellation requested")
                } else if inputBytes > 0 {
                    KelvinIconButton(symbol: "waveform", label: "Voice options") { composerFocused = false; showVoiceInfo = true }
                    KelvinIconButton(symbol: "arrow.up", label: effectiveBasic ? "Send locally" : "Send to selected provider", prominent: true, action: send).disabled(!canSend).opacity(canSend ? 1 : 0.4)
                } else {
                    KelvinIconButton(symbol: "waveform", label: "Voice options", prominent: true) { composerFocused = false; showVoiceInfo = true }
                }
            }
        }.padding(9).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius))
            .padding(.horizontal, 12).padding(.vertical, 8)
    }
    private var contextButton: some View {
        Button { setPage(.connections) } label: {
            HStack(spacing: 4) { Text(effectiveBasic ? "Kelvin Basic" : providerTitle(provider)).lineLimit(1); Image(systemName: "chevron.down").font(.caption2) }
                .font(.caption).foregroundStyle(.secondary).frame(minHeight: 44)
        }.buttonStyle(.plain).disabled(!canChangeContext).accessibilityLabel("Intelligence, current: \(effectiveBasic ? "Kelvin Basic" : providerTitle(provider))")
    }
    private var workspacePicker: some View {
        NavigationStack {
            List {
                Section("Independent workspaces") {
                    ForEach(state.workspaces) { w in
                        Button { requestWorkspace(w.id) } label: {
                            HStack { Image(systemName: "square.stack"); Text(w.name); Spacer(); if w.id == state.workspace { Image(systemName: "checkmark") } }
                        }.buttonStyle(.plain).disabled(!canChangeContext || w.id == state.workspace)
                    }
                }
                Section { Button("Manage workspaces") { showWorkspacePicker = false; setPage(.workspaces) } }
            }.navigationTitle("Switch workspace").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { showWorkspacePicker = false } } }
        }.presentationDetents([.medium, .large]).preferredColorScheme(KelvinAppearance(rawValue: appearance)?.scheme)
    }
    private var conversationView: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if currentChat?.messages.isEmpty == true && !state.busy {
                            VStack(spacing: 12) { KelvinPresence().frame(width: 125); Text("New conversation").font(.title2.weight(.medium)); Text("Start with a message.").font(.subheadline).foregroundStyle(.secondary) }.frame(maxWidth: .infinity).padding(.vertical, 35)
                        }
                        ForEach(currentChat?.messages ?? []) { message in
                            KelvinMessageView(message: message).id(message.id).contextMenu {
                                Button("Branch from here", systemImage: "arrow.triangle.branch") { if let c = currentChat { Task { await state.branchChat(c, through: message); setPage(.chat) } } }
                            }
                        }
                        if state.busy {
                            if !state.currentStream.isEmpty { Text(state.currentStream).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                            HStack(spacing: 12) { KelvinPresence(expression: .thinking).frame(width: 38); Text(state.status).font(.subheadline).foregroundStyle(.secondary); Spacer(); ProgressView() }
                        } else if !state.status.isEmpty {
                            Text(state.status).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if state.canRetry {
                            Button("Retry saved request") { state.retry(config:ModelConfig(provider:provider,model:modelID,endpoint:provider == .local ? endpoint : nil),policy:routing,basic:effectiveBasic) }.disabled(!ready || state.activeCount >= 3 || (!effectiveBasic && (routing.mode == .manual ? !validModel : (try? routing.candidates(primary:ModelConfig(provider:provider,model:modelID,endpoint:provider == .local ? endpoint : nil))) == nil)))
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }.frame(maxWidth: 720).padding(20).frame(maxWidth: .infinity)
                }.scrollDismissesKeyboard(.interactively)
                    .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                    .onChange(of: currentChat?.messages.count) { _, _ in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                    .onChange(of: state.busy) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                    .onChange(of: state.currentStream) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
            composer
        }
    }
    private var conversationsView: some View {
        List {
            Section {
                TextField("Search conversations", text: $search)
                Toggle("Archived", isOn: $showArchived)
                Button(action: newConversation) { Label("New conversation", systemImage: "square.and.pencil") }.disabled(!canChangeContext)
            }
            Section("History · \(workspaceName)") {
                ForEach(visibleChats) { c in
                    Button { openConversation(c) } label: {
                        VStack(alignment: .leading, spacing: 5) { Text(displayTitle(c)).font(.body).lineLimit(2); Text("\(c.messages.count) messages").font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).disabled(!canChangeContext && !(state.busy && c.id == state.conversation)).contextMenu { chatActions(c) }
                }
                if visibleChats.isEmpty { Text("No matching conversations").foregroundStyle(.secondary) }
            }
        }.listStyle(.insetGrouped)
    }
    @ViewBuilder private func chatActions(_ c: Conversation) -> some View {
        Button("Rename", systemImage: "pencil") { renamingChat = c; renameText = displayTitle(c); showRename = true }
        Button(c.pinned == true ? "Unpin" : "Pin", systemImage: "pin") { Task { await state.updateChat(c, pinned: c.pinned != true) } }
        Button(c.archived == true ? "Unarchive" : "Archive", systemImage: "archivebox") { Task { await state.updateChat(c, archived: c.archived != true) } }
        Button("Delete", systemImage: "trash", role: .destructive) { deletingChat = c; showChatDelete = true }.disabled(state.runningIDs.contains(c.id))
    }
    private var discoverView: some View {
        List {
            Section("Personal discovery") {
                if let q = state.discoveryQuestion {
                    Text(q.text)
                    TextField("Your answer", text: $discoveryAnswer, axis: .vertical)
                    Button("Save answer") { let text = discoveryAnswer; Task { await state.answerDiscovery(text); discoveryAnswer = "" } }.disabled(discoveryAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Skip") { state.skipDiscovery(); discoveryAnswer = "" }
                } else { Text("No further questions in the current discovery sequence.") }
            }
            learningSettings
            Section("Personal context") { Button("Review memory") { setPage(.memory) } }
        }.listStyle(.insetGrouped)
    }
    private var infrastructureView: some View {
        List {
            Section("My iPhone") { LabeledContent("Local model", value: state.localModelInstalled ? "Imported" : "Not installed"); Button("Configure local intelligence") { setPage(.connections) } }
            Section("My computer / VPS") { Button("Configure OpenClaw or local endpoint") { setPage(.connections) }; Text("Remote task execution requires a supported, authorized Gateway connection.").font(.footnote).foregroundStyle(.secondary) }
        }.listStyle(.insetGrouped)
    }
    private var workspacesView: some View {
        List {
            Section("Independent contexts") {
                ForEach(state.workspaces) { w in
                    Button { requestWorkspace(w.id) } label: { HStack { Image(systemName: "square.stack"); Text(w.name); Spacer(); if state.workspace == w.id { Image(systemName: "checkmark") } } }.buttonStyle(.plain).disabled(!canChangeContext)
                }
            }
            Section("Create workspace") {
                TextField("Workspace name", text: $name)
                Button("Create workspace", action: createWorkspace).disabled(!canChangeContext || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Section { Text("Conversations, memory and credentials are scoped to a workspace. Switching clears the current unsent composer draft and secret field.").font(.footnote).foregroundStyle(.secondary) }
        }.listStyle(.insetGrouped)
    }
    private var activityView: some View {
        List {
            Section("Model requests · \(state.activeCount) active across workspaces") {
                ForEach(state.conversations.filter { state.runningIDs.contains($0.id) }) { c in
                    VStack(alignment: .leading) { Button(displayTitle(c)) { openConversation(c) }; Text(state.requestStatus[c.id] ?? "Running").font(.caption); Button("Stop request", role: .destructive) { state.stop(c.id) } }
                }
                if !state.conversations.contains(where: { state.runningIDs.contains($0.id) }) { Text("No active requests in this workspace") }
            }
            Section("Saved request state") {
                ForEach(state.checkpoints.filter { !state.runningIDs.contains($0.conversationID) }, id: \.id) { request in
                    if let c = state.conversations.first(where: { $0.id == request.conversationID }) { Button { openConversation(c) } label: { VStack(alignment: .leading) { Text(displayTitle(c)); Text(request.phase.rawValue).font(.caption).foregroundStyle(.secondary) } } }
                }
            }
            LocalTaskSections(state:state).id(state.workspace)
            Section("OpenClaw tasks") {
                ForEach(state.remoteRuns) { run in
                    VStack(alignment:.leading,spacing:8) {
                        Text(run.prompt).lineLimit(3); Text(run.phase.rawValue).font(.caption).foregroundStyle(.secondary)
                        if let reply = run.reply { Text(reply).textSelection(.enabled) }
                        if run.phase == .uncertain { Text("Delivery or termination is not confirmed. Check the remote host before starting again.").font(.caption).foregroundStyle(.secondary) }
                        if [.running,.uncertain].contains(run.phase), run.runID != nil { Button("Request stop",role:.destructive) { Task { await state.stopRemote(run) } } }
                    }
                }
                Button("New OpenClaw task") { setPage(.connections) }
            }
        }.listStyle(.insetGrouped)
    }
    private func providerTitle(_ value: Provider) -> String {
        switch value { case .openAI: return "ChatGPT"; case .anthropic: return "Claude"; case .gemini: return "Gemini"; case .local: return "Personal computer (llama.cpp)"; case .onDevice: return "On-device (llama.cpp)" }
    }
    private func persistRouting() { if let w = state.workspace, let data = try? JSONEncoder().encode(routing) { UserDefaults.standard.set(data, forKey: "kelvin.routing.\(w.uuidString)") } }
    private func clearSetup() { setupProvider = nil; setupKey = ""; setupModels = []; setupModel = ""; setupNotice = "" }
    private func chooseBasic() { basicMode = true; if let w = state.workspace { UserDefaults.standard.set(true, forKey: "kelvin.basic.\(w.uuidString)") }; newConversation() }
    private func chooseExternal() { basicMode = false; if let w = state.workspace { UserDefaults.standard.set(false, forKey: "kelvin.basic.\(w.uuidString)") }; rememberConfig(); newConversation() }
    private var servicesView: some View {
        Group {
            if showAdvanced { VStack(spacing: 0) { Button("Back to services") { showAdvanced = false }.frame(maxWidth: .infinity, alignment: .leading).padding(); connectionsView } }
            else { ScrollView { VStack(alignment: .leading, spacing: 18) {
                Text("Your intelligence.").font(.largeTitle.weight(.medium))
                Text("Connect the services you already use. Kelvin Basic is always available.").foregroundStyle(.secondary)
                Button(action: chooseBasic) { HStack { KelvinPresence(animated: false).frame(width: 52); VStack(alignment: .leading) { Text("Kelvin Basic").font(.headline); Text("Local · no account needed").font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: basicMode ? "checkmark.circle.fill" : "chevron.right") }.padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20)) }.buttonStyle(.plain)
                Text("Models").font(.title3.weight(.semibold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 12)], spacing: 12) { ForEach([Provider.openAI, .anthropic, .gemini], id: \.self) { p in
                    Button { clearSetup(); setupProvider = p } label: { VStack(alignment: .leading, spacing: 10) { Image(systemName: p == .openAI ? "circle.hexagongrid" : p == .anthropic ? "asterisk" : "sparkles").font(.title); Text(providerTitle(p)).font(.headline); Label("Connect", systemImage: "plus").font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading).padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20)) }.buttonStyle(.plain).disabled(!ready)
                } }
                Text("Apps & devices").font(.title3.weight(.semibold))
                Button { setPage(.browser) } label: { navLabel("Browser", icon: "globe") }.buttonStyle(.plain)
                Button { setPage(.infrastructure) } label: { navLabel("My devices", icon: "desktopcomputer") }.buttonStyle(.plain)
                Button { showAdvanced = true } label: { navLabel("Advanced connections & routing", icon: "slider.horizontal.3") }.buttonStyle(.plain)
                Text("Telegram and other OpenClaw providers require a supported account connection. Not available in this build.").font(.footnote).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 620).frame(maxWidth: .infinity) } }
        }
    }
    private var providerSetup: some View {
        NavigationStack { ScrollView { VStack(spacing: 18) {
            KelvinPresence(expression: setupBusy ? .thinking : .idle).frame(width: 110)
            if let p = setupProvider {
                Text("Connect \(providerTitle(p))").font(.title2.weight(.medium))
                Text("I’ll help you connect your existing access. Your subscription may not include developer access.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button { let url = p == .openAI ? "https://platform.openai.com/api-keys" : p == .anthropic ? "https://console.anthropic.com/settings/keys" : "https://aistudio.google.com/apikey"; if let target = URL(string: url) { openURL(target) } } label: { Label("Open official setup", systemImage: "arrow.up.right.square").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(Color.primary)
                SecureField("Access key (or use saved access)", text: $setupKey).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder).disabled(setupBusy)
                Button("Find available models") { let secret = setupKey; setupBusy = true; setupNotice = ""; setupModels = []; setupModel = ""; Task { defer { setupBusy = false }; do { setupModels = try await state.availableModels(p, enteredKey: secret); setupModel = setupModels.first ?? ""; setupNotice = setupModels.isEmpty ? "No compatible text models found." : "Choose a model below." } catch { setupNotice = "Unable to load models. Check your access or try advanced setup." } } }.buttonStyle(.bordered).disabled(setupBusy)
                if !setupModels.isEmpty { Picker("Model", selection: $setupModel) { ForEach(setupModels, id: \.self) { Text($0).tag($0) } }.pickerStyle(.menu) }
                if setupBusy { ProgressView() }
                if !setupNotice.isEmpty { Text(setupNotice).font(.footnote).foregroundStyle(.secondary) }
                KelvinPrimaryButton(title: "Save access & use model") { let secret = setupKey, chosen = setupModel; setupBusy = true; Task { defer { setupBusy = false }; if !secret.isEmpty { guard await state.saveKey(secret, provider:p) else { setupNotice = "Access was not saved. Try again."; return } } else { guard (try? await state.availableModels(p, enteredKey: ""))?.contains(chosen) == true else { setupNotice = "Saved access unavailable. Enter your access key again."; return } }; provider = p; model = chosen; endpoint = ""; routing.mode = .manual; persistRouting(); clearSetup(); chooseExternal() } }.disabled(setupBusy || setupModel.isEmpty)
                Label("Access is stored in your device’s Keychain. It is not included in chat prompts. Automatic account sign-in is not available yet.", systemImage: "lock.shield").font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(24).frame(maxWidth: 520).frame(maxWidth: .infinity) }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { clearSetup() }.disabled(setupBusy) } } }
    }
    private var connectionsView: some View {
        List {
            Section("Intelligence freedom") {
                Picker("Provider", selection: Binding(get: { provider }, set: { newValue in if newValue != provider { provider = newValue; model = newValue == .onDevice ? "kelvin-local" : "" } })) { ForEach(Provider.allCases, id: \.self) { Text(providerTitle($0)).tag($0) } }.disabled(!canChangeContext)
                if provider == .local { TextField("Trusted HTTPS runtime origin", text: $endpoint).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!canChangeContext) }
                if provider != .onDevice { TextField("Exact provider model ID", text: $model).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!canChangeContext) }
                if !modelID.isEmpty && !validModel { Text("Enter a valid exact provider model ID.").font(.footnote).foregroundStyle(.secondary) }
                if provider != .onDevice { Button { vaultProvider = provider; setPage(.vault) } label: { Label("Manage API key", systemImage: "lock.shield") }.disabled(!canChangeContext) }
            }
            Section("On-device model · Qwen3 ChatML") {
                LabeledContent("Imported weights",value:state.localModelInstalled ? "Present" : "Not installed")
                TextField("Trusted GGUF SHA-256",text:$localSHA256).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Import compatible GGUF") { importingLocalModel = true; importing = true }.disabled(!canChangeContext || state.activeCount > 0 || localSHA256.range(of:"^[A-Fa-f0-9]{64}$",options:.regularExpression) == nil)
                if state.localModelInstalled { Button("Remove local model",role:.destructive) { confirmLocalRemove = true }.disabled(!canChangeContext || state.activeCount > 0) }
                Text("Use a trusted Qwen3 ChatML GGUF that fits this device. Weights are checked against the SHA-256 you provide. The runtime is experimental until device benchmarks pass.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Intelligence routing") {
                Button("Use selected model in new chat") { chooseExternal() }.disabled(!validModel || !ready)
                Picker("Mode", selection: $routing.mode) { ForEach(IntelligenceMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.disabled(!canChangeContext)
                Button("Authorize selected model for automatic routing") {
                    routing.approved.removeAll { $0.provider == provider }
                    routing.approved.append(ModelConfig(provider: provider, model: modelID, endpoint: provider == .local ? endpoint : nil))
                    persistRouting()
                }.disabled(!validModel || !canChangeContext)
                ForEach(routing.approved, id: \.provider) { config in
                    HStack { Text(providerTitle(config.provider)); Spacer(); Button("Revoke", role: .destructive) { routing.approved.removeAll { $0.provider == config.provider }; persistRouting() }.disabled(!canChangeContext) }
                }
                Text("Adaptive sends recent messages and explicitly shared memory only to models authorized above. Private uses only authorized on-device or personal-computer inference. A remote endpoint must be your own trusted runtime; it is not on-device.").font(.footnote).foregroundStyle(.secondary)
            }.onChange(of: routing.mode) { _, _ in persistRouting() }
            Section("Cloudflare account") {
                TextField("https://your-backend",text:$cloudOrigin).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Provisioned session token",text:$cloudToken)
                Button("Connect account") { let origin = cloudOrigin, token = cloudToken; cloudToken = ""; operation = true; Task { await state.connectCloud(origin:origin,token:token); operation = false } }.disabled(!canChangeContext || (try? AccountClient.origin(cloudOrigin)) == nil || cloudToken.isEmpty)
                Button("Verify account") { let origin = cloudOrigin; operation = true; Task { await state.checkCloud(origin:origin); operation = false } }.disabled(!canChangeContext || (try? AccountClient.origin(cloudOrigin)) == nil)
                Button("Revoke cloud session") { let origin = cloudOrigin; operation = true; Task { await state.disconnectCloud(origin:origin,delete:false); operation = false } }.disabled(!canChangeContext || (try? AccountClient.origin(cloudOrigin)) == nil)
                Button("Delete cloud account",role:.destructive) { confirmAccountDelete = true }.disabled(!canChangeContext || (try? AccountClient.origin(cloudOrigin)) == nil)
                Text("A provisioned token is required. No memory is uploaded to this backend.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("OpenClaw · read-only connection test") {
                TextField("wss://your-gateway", text:$gatewayOrigin).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Bootstrap token", text:$gatewayToken)
                Button("Verify Gateway connection") { let origin = gatewayOrigin, token = gatewayToken; gatewayToken = ""; operation = true; Task { await state.probeGateway(origin:origin,token:token); operation = false } }.disabled(!canChangeContext || (try? GatewayContract.endpoint(gatewayOrigin)) == nil || gatewayToken.isEmpty)
                Text("Requires a trusted WSS endpoint and approved device pairing. This test does not grant agent execution or change the Gateway.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("OpenClaw · dedicated agent") {
                Text("Use a dedicated Gateway with sandbox required and workspace-scoped credentials. Never use the existing unrestricted personal agent. Only this prompt will be sent; remote tools follow the host policy.").font(.footnote).foregroundStyle(.secondary)
                Toggle("I configured an isolated, restricted Gateway",isOn:$dedicatedGateway)
                TextField("Task for OpenClaw",text:$remotePrompt,axis:.vertical).lineLimit(2...5)
                Button("Review and run") { confirmRemoteRun = true }.disabled(!canChangeContext || !dedicatedGateway || gatewayToken.isEmpty || remotePrompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || (try? GatewayContract.endpoint(gatewayOrigin)) == nil)
                    .confirmationDialog("Send this task to the configured Gateway?",isPresented:$confirmRemoteRun,titleVisibility:.visible) {
                        Button("Authorize and send") { guard dedicatedGateway, canChangeContext else { return }; let origin = gatewayOrigin, token = gatewayToken, prompt = remotePrompt; gatewayToken = ""; remotePrompt = ""; operation = true; Task { await state.startRemote(origin:origin,token:token,prompt:prompt); operation = false } }
                        Button("Cancel",role:.cancel) {}
                    } message: { Text("The session credential will be stored on this device for Stop. Remote tools can have side effects under the host's permissions. No automatic resend on connection loss.") }
                Button("Remove local agent credential",role:.destructive) { let origin = gatewayOrigin; Task { await state.revokeAgentCredential(origin:origin) } }.disabled((try? GatewayContract.endpoint(gatewayOrigin)) == nil)
            }
            Section("Data sharing") {
                Text("When you send a message, the selected provider receives recent conversation messages and relevant memories you explicitly allowed to be shared. Provider API credentials are used for authentication. Do not include secrets in messages or memory.").font(.footnote).foregroundStyle(.secondary)
                Text("Valid model selection is saved per workspace when leaving Connections. Connection health is not verified until a real request succeeds. Use /memory followed by a search term, or /help, without any model.").font(.footnote).foregroundStyle(.secondary)
            }
        }.listStyle(.insetGrouped)
    }
    private var vaultView: some View {
        List {
            Section {
                HStack(spacing: 14) { Image(systemName: "lock.shield").font(.largeTitle); VStack(alignment: .leading, spacing: 5) { Text("Your private Vault").font(.headline); Text("Stored locally using Keychain").font(.caption).foregroundStyle(.secondary) } }
            }
            Section("\(workspaceName) · \(providerTitle(vaultProvider))") {
                Picker("Provider", selection: $vaultProvider) { ForEach(Provider.allCases.filter{$0 != .onDevice}, id: \.self) { Text(providerTitle($0)).tag($0) } }.disabled(!canChangeContext)
                if vaultProvider == .local { TextField("Trusted HTTPS runtime origin", text: $endpoint).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!canChangeContext) }
                SecureField("API key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!canChangeContext)
                Button("Save key on device") { let secret = key, selected = vaultProvider, origin = endpoint; key = ""; operation = true; Task { await state.saveKey(secret, provider: selected, endpoint: selected == .local ? origin : nil); operation = false } }.disabled(!ready || !canChangeContext || state.activeCount > 0 || key.isEmpty || (vaultProvider == .local && !endpoint.hasPrefix("https://")))
                Button("Remove key", role: .destructive) { confirmRemoveKey = true }.disabled(!ready || !canChangeContext || state.activeCount > 0)
            }
            if let workspace = state.workspace { VaultItemSections(state:state,workspace:workspace).id(workspace) }
            Section { Text("Provider keys are never revealed here. Credential changes require device authentication. Personal secrets stay in Keychain and are excluded from memory exports.").font(.footnote).foregroundStyle(.secondary) }
        }.listStyle(.insetGrouped)
    }
    private var memoryView: some View {
        List {
            learningSettings
            Section {
                TextField("Search memory", text: $memorySearch)
                Button { clearMemoryDraft(); editor = true } label: { Label("Add memory", systemImage: "plus") }.disabled(!ready || !canChangeContext)
            }
            memoryRecordSections
            memoryDiscoverySection
            memoryGraphSection
            if state.memories.isEmpty { Section { Text("No memories yet.").foregroundStyle(.secondary) } }
            memoryBackupSection
            Section("Data ownership") {
                Button("Export memory and conversations") { confirmExport = true }.disabled(!ready || !canChangeContext)
                Button("Import archive") { importingLocalModel = false; importing = true }.disabled(!canChangeContext)
                Text("Import creates a separate workspace. Imported memories default to local-only sharing.").font(.footnote).foregroundStyle(.secondary)
            }
        }.listStyle(.insetGrouped)
    }
    @ViewBuilder private var memoryRecordSections: some View {
        ForEach(MemoryCategory.allCases, id: \.self) { category in
            let records = state.memories.filter { $0.category == category && (memorySearch.isEmpty || $0.text.localizedCaseInsensitiveContains(memorySearch)) }
            if !records.isEmpty {
                Section(category.rawValue.capitalized) {
                    ForEach(records) { record in
                        Button { editing = record; memoryDraft = record.text; share = record.shareWithModels; editor = true } label: {
                            memoryRecordLabel(record)
                        }.buttonStyle(.plain).disabled(!canChangeContext)
                            .swipeActions(allowsFullSwipe: false) { Button(role: .destructive) { deleting = record; confirmDelete = true } label: { Label("Delete", systemImage: "trash") }.disabled(!canChangeContext) }
                            .contextMenu { Button("Delete memory", role: .destructive) { deleting = record; confirmDelete = true }.disabled(!canChangeContext) }
                    }
                }
            }
        }
    }
    @ViewBuilder private var memoryDiscoverySection: some View {
        if let question = state.discoveryQuestion {
            Section("Discovery · local") {
                Text(question.text)
                TextField("Your answer", text: $discoveryAnswer, axis: .vertical)
                Button("Remember answer") { let answer = discoveryAnswer; discoveryAnswer = ""; operation = true; Task { await state.answerDiscovery(answer); operation = false } }.disabled(!canChangeContext || discoveryAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Skip") { discoveryAnswer = ""; state.skipDiscovery() }.disabled(!canChangeContext)
                Text("Answers stay local unless you later enable model sharing.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private var memoryGraphSection: some View {
        if state.memories.count > 1 {
            Section("Context graph") {
                Picker("From", selection: $linkFrom) { Text("Select memory").tag(nil as UUID?); ForEach(state.memories) { r in Text(String(r.text.prefix(60))).tag(Optional(r.id)) } }
                Picker("To", selection: $linkTo) { Text("Select memory").tag(nil as UUID?); ForEach(state.memories) { r in Text(String(r.text.prefix(60))).tag(Optional(r.id)) } }
                TextField("Relationship", text: $linkRelation)
                Button("Link memories") { guard let from = linkFrom, let to = linkTo else { return }; let relation = linkRelation; operation = true; Task { await state.addLink(from:from,to:to,relation:relation); linkRelation = ""; operation = false } }.disabled(!canChangeContext || linkFrom == nil || linkTo == nil || linkFrom == linkTo || linkRelation.isEmpty)
                ForEach(state.links) { link in VStack(alignment:.leading) { Text(link.relation); Text("\(state.memories.first{$0.id == link.from}?.text.prefix(30) ?? "") → \(state.memories.first{$0.id == link.to}?.text.prefix(30) ?? "")").font(.caption); Button("Unlink",role:.destructive) { operation = true; Task { await state.removeLink(link.id); operation = false } }.disabled(!canChangeContext) } }
            }
        }
    }
    @ViewBuilder private var memoryBackupSection: some View {
        Section("Optional iCloud backup") {
            Button("Back up current workspace") { confirmCloudBackup = true }.disabled(!ready || !canChangeContext || state.busy)
            TextField("Backup ID",text:$backupCode).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Restore as separate workspace") { let code = backupCode; operation = true; Task { await state.restoreBackup(code); restoreConfig(); operation = false } }.disabled(!canChangeContext || UUID(uuidString:backupCode) == nil)
            Button("Delete cloud backup", role:.destructive) { confirmCloudDelete = true }.disabled(!canChangeContext || UUID(uuidString:backupCode) == nil)
            Text("Uses your private iCloud database only on request. Keep the backup ID. No Vault entries are included. Existing local workspaces are never overwritten.").font(.footnote).foregroundStyle(.secondary)
        }
    }
    private var learningSettings: some View {
        Section("Continuous learning") {
            Toggle("Learn from my messages", isOn: $learningEnabled)
                .disabled(!canChangeContext || !ready)
            Text("Kelvin extracts supported personal facts on this device. Review candidates before they affect responses. Sharing with models is a separate permission.")
                .font(.footnote).foregroundStyle(.secondary)
            LabeledContent("Awaiting review", value: String(state.memories.filter { !$0.confirmed }.count))
            LabeledContent("Confirmed memories", value: String(state.memories.filter { $0.confirmed }.count))
        }
    }
    private func memoryRecordLabel(_ record: MemoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(record.text).lineLimit(4)
            if !record.confirmed {
                Label("Candidate · review to confirm", systemImage: "checkmark.bubble").font(.caption).foregroundStyle(.secondary)
            } else {
                Label(record.shareWithModels ? "Provider sharing allowed" : "Local only", systemImage: record.shareWithModels ? "arrow.up.right" : "lock").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var memoryEditor: some View {
        NavigationStack {
            Form {
                Section("Memory") { TextField("What should Kelvin remember?", text: $memoryDraft, axis: .vertical).lineLimit(4...12) }
                Section("Privacy") { Toggle("Allow relevant memory to be sent to models", isOn: $share); Text(share ? "The selected provider may receive this memory when relevant." : "This memory stays local unless you explicitly allow sharing.").font(.footnote).foregroundStyle(.secondary) }
                if let record = editing {
                    if !record.confirmed, let previousID = record.learningBaseID, let previous = state.memories.first(where: { $0.id == previousID }) {
                        Section("Review correction") { Text("Current confirmed value").font(.caption).foregroundStyle(.secondary); Text(previous.text); Text("Confirming replaces the current value and preserves its revision history.").font(.footnote).foregroundStyle(.secondary) }
                    }
                    Section("Details") { LabeledContent("Category", value: record.category.rawValue); LabeledContent("Source", value: record.learningKey == nil ? record.source : "Learned from your message"); LabeledContent("Confirmed", value: record.confirmed ? "Yes" : "No"); Text(record.updatedAt, style: .date) }
                    if !record.revisions.isEmpty { Section("Revision history") { ForEach(Array(record.revisions.enumerated()), id: \.offset) { entry in VStack(alignment: .leading) { Text(entry.element.text); Text(entry.element.date, style: .date).font(.caption).foregroundStyle(.secondary) } } } }
                } else { Section("Category") { Picker("Memory category", selection: $memoryCategory) { ForEach(MemoryCategory.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } } } }
            }.navigationTitle(editing == nil ? "Add memory" : "Edit memory").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editor = false } }; ToolbarItem(placement: .confirmationAction) { Button(editing?.confirmed == false ? "Confirm" : "Save", action: saveMemory).disabled(!ready || !canChangeContext || memoryDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) } }
        }.preferredColorScheme(KelvinAppearance(rawValue: appearance)?.scheme)
    }
    private func clearMemoryDraft() { editing = nil; memoryDraft = ""; memoryCategory = .preferences; share = false }
    private func saveMemory() {
        guard canChangeContext, ready else { return }
        let text = memoryDraft, allowed = share, record = editing, category = memoryCategory
        guard record == nil || record?.workspaceID == state.workspace else { return }
        operation = true; state.status = ""; editor = false
        Task { if let record { await state.editMemory(record, text: text, share: allowed) } else { await state.addMemory(text, category: category, share: allowed) }; operation = false }
    }
    private func deleteSelectedMemory() {
        guard canChangeContext, let record = deleting, record.workspaceID == state.workspace else { return }
        deleting = nil; operation = true; state.status = ""
        Task { await state.deleteMemory(record.id); operation = false }
    }
    private func exportArchive() {
        guard canChangeContext, ready else { return }; operation = true
        Task { if let data = await state.exportMemory() { doc = ArchiveDocument(data: data); exporting = true }; operation = false }
    }
    private func importArchive(_ result: Result<URL, Error>) {
        guard canChangeContext else { return }
        do {
            let url = try result.get(), access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 50_000_000 else { throw KelvinError.invalidInput }
            let data = try Data(contentsOf: url), old = state.workspace
            rememberConfig(); operation = true; state.status = ""
            Task { await state.importMemory(data); if state.workspace != old { restoreConfig(); state.conversation = nil }; operation = false }
        } catch { state.status = error.localizedDescription }
    }
    private var personalView: some View {
        List {
            Section { HStack(spacing: 14) { KelvinPresence(animated: false).frame(width: 64); VStack(alignment: .leading) { KelvinWordmark(); Text("Personal Intelligence").font(.caption).foregroundStyle(.secondary) } } }
            Section("Appearance") { Picker("Theme", selection: $appearance) { ForEach(KelvinAppearance.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }; Text("System Reduce Motion is respected automatically.").font(.footnote).foregroundStyle(.secondary) }
            Section("Your control") { Button("Get to know me") { setPage(.discover) }; Button("Workspaces") { setPage(.workspaces) }; Button("Memory") { setPage(.memory) }; Button("Vault") { setPage(.vault) }; Button("Connections") { setPage(.connections) }; Button("About Kelvin") { introStep = 0; showIntro = true } }
        }.listStyle(.insetGrouped)
    }
    private var introduction: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        KelvinWordmark().frame(maxWidth: .infinity)
                        KelvinPresence(expression: introStep == 0 ? .idle : introStep == 3 ? .confirmation : .idle).frame(maxWidth: 160).frame(maxWidth: .infinity)
                        switch introStep {
                        case 0:
                            Text("Nice to meet you.").font(.largeTitle.weight(.medium)).tracking(-0.8)
                            Text("I’m Kelvin, your personal intelligence. Start with a conversation and build your own personal context over time.").foregroundStyle(.secondary)
                        case 1:
                            Text("Your intelligence. Your choice.").font(.largeTitle.weight(.medium)).tracking(-0.8)
                            introRow("Choose your model", "OpenAI, Anthropic or Gemini. Connect the provider you want to use.", "link")
                            introRow("Use this device", "This version runs the app on iPhone or iPad and sends requests to the selected provider. Remote computing nodes are not connected.", "iphone")
                        case 2:
                            Text("Your memory belongs to you.").font(.largeTitle.weight(.medium)).tracking(-0.8)
                            introRow("Memory sovereignty", "Review, edit, delete and export your local memory.", "books.vertical")
                            introRow("Privacy and credentials", "Provider keys are stored in Keychain and used for authentication. Sent messages and relevant memories you explicitly allow are shared with the selected provider. Do not include secrets in messages.", "lock.shield")
                        default:
                            Text("Let’s get started.").font(.largeTitle.weight(.medium)).tracking(-0.8)
                            introRow("Start with Kelvin Basic", "Get to know Kelvin without an external account. Connect a more capable model whenever you want.", "sparkles")
                            introRow("Start at your own pace", "Skip setup now and return to Connections whenever you are ready. No microphone or other permissions are requested here.", "hand.raised")
                        }
                    }.padding(24).frame(maxWidth: 540).frame(maxWidth: .infinity)
                }
                VStack(spacing: 12) {
                    HStack(spacing: 6) {
                        ForEach(0..<4) { step in Capsule().fill(step == introStep ? Color.primary : Color.secondary.opacity(0.25)).frame(width: step == introStep ? 22 : 7, height: 5) }
                    }.accessibilityLabel("Step \(introStep + 1) of 4")
                    KelvinPrimaryButton(title: introStep == 3 ? "Meet Kelvin" : "Continue") {
                        if introStep == 3 { introductionSeen = true; showIntro = false; setPage(.home) }
                        else { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { introStep += 1 } }
                    }
                    HStack {
                        if introStep > 0 { Button("Back") { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { introStep -= 1 } }.frame(minHeight: 44) }
                        Spacer()
                        Button("Skip for now") { introductionSeen = true; showIntro = false }.frame(minHeight: 44)
                    }.font(.subheadline)
                }.padding(.horizontal, 24).padding(.bottom, 12).frame(maxWidth: 540)
            }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { introductionSeen = true; showIntro = false } } }
        }.preferredColorScheme(KelvinAppearance(rawValue: appearance)?.scheme)
    }
    private func introRow(_ title: String, _ detail: String, _ symbol: String) -> some View {
        HStack(alignment: .top, spacing: 12) { Image(systemName: symbol).frame(width: 26); VStack(alignment: .leading, spacing: 5) { Text(title).font(.headline); Text(detail).font(.subheadline).foregroundStyle(.secondary) } }
    }
}
