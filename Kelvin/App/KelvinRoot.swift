import SpyderCore
import SwiftUI
import ChatGPTUI
import UniformTypeIdentifiers
import PDFKit
import UIKit

private enum KelvinTab: String, CaseIterable {
    case chat = "Kelvin", tasks = "Tasks", vault = "Vault", services = "Services", profile = "You"
    var icon: String { switch self { case .chat: return "waveform"; case .tasks: return "checklist"; case .vault: return "lock.shield"; case .services: return "square.grid.2x2"; case .profile: return "person.crop.circle" } }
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

enum KelvinHostSection: String, Identifiable {
    case providers = "Models & providers", connections = "Connections & devices", vault = "Vault", vaultAccess = "Saved access", memory = "Manage memory", tasks = "Task tools", account = "Account & privacy", browser = "Browser", projects = "Workspaces", activity = "Activity", conversations = "Manage chats", personality = "Personalization"
    var id: String { rawValue }
}

@MainActor struct KelvinServicePanel: View {
    @StateObject private var state: AppState
    private let integrationControls = true
    private let section: KelvinHostSection
    private let embeddedTab: Bool
    private let startPage: KelvinPage
    private let openChatSettings: (() -> Void)?
    @Environment(\.dismiss) private var closePanel
    init(sharedState: AppState, section: KelvinHostSection, embeddedTab: Bool = false, openChatSettings: (() -> Void)? = nil) {
        _state = StateObject(wrappedValue: sharedState)
        self.section = section
        self.embeddedTab = embeddedTab
        self.openChatSettings = openChatSettings
        let initial: KelvinPage
        switch section { case .providers, .connections: initial = .connections; case .vault, .vaultAccess: initial = .vault; case .memory: initial = .memory; case .tasks, .activity: initial = .activity; case .account, .personality: initial = .personal; case .browser: initial = .browser; case .projects: initial = .workspaces; case .conversations: initial = .conversations }
        self.startPage = initial
        _page = State(initialValue: initial)
        _showAdvanced = State(initialValue: section == .connections)
    }
    @AppStorage("kelvin.understanding.learningEnabled") private var learningEnabled = false
    @AppStorage("kelvin.understanding.semanticEnabled") private var semanticEnabled = false
    @AppStorage("kelvin.ui.appearance") private var appearance = KelvinAppearance.system.rawValue
    @AppStorage("kelvin.ui.accent") private var accentName = "Black"
    @AppStorage("kelvin.ui.voiceIntroductionSeen.v1") private var introductionSeen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var page: KelvinPage = .home
    @State private var basicMode = true
    @State private var showAdvanced = false
    @State private var chatGPTStatus = KelvinChatGPTStatus.initial
    @State private var chatGPTChoice = ""
    @State private var subscriptionModel: String?
    @State private var chatGPTJob: Task<Void,Never>?
    @State private var chatGPTGeneration = UUID()
    @State private var chatGPTConfirmDisconnect = false
    @State private var chatGPTConfirmConnect = false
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
    @State private var configWorkspace: UUID?
    @State private var launchRevealing = true
    @State private var launchCollapsed = false
    @State private var launchStarted = Date()
    @State private var operation = false
    @State private var firstVoice = false
    @State private var showTextHome = false
    @State private var taskTools = false
    @State private var showCredentialManager = false
    @State private var showTelegram = false
    @State private var telegramToken = ""
    @State private var telegramBusy = false
    @State private var vaultIntent: VaultIntent?
    @State private var remoteDetail: RemoteRun?
    @State private var showRemoteComposer = false
    @State private var confirmRemoteComposer = false
    @State private var showPersonality = false
    @State private var showAbout = false
    @State private var showSpyderIdentity = false
    @State private var setupManual = false
    @State private var googleProject = ""
    @State private var googleServiceAccount = ""
    @State private var showGoogleSetup = false
    @State private var confirmGoogleCreate = false
    @State private var confirmRouterConnect = false
    @State private var showVoiceInfo = false
    @State private var showLive = false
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
    @State private var linkFrom: UUID?
    @State private var linkTo: UUID?
    @State private var linkRelation = ""
    @State private var macOrigin = ""
    @State private var macToken = ""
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
        (provider == .onDevice ? state.localModelInstalled && modelID == "kelvin-local" : provider.validModelID(modelID)) && (provider != .gemini || !modelID.contains(":")) && (provider != .local || endpoint.hasPrefix("https://"))
    }
    private var inputBytes: Int { LearningCommand.recognizes(prompt) ? prompt.utf8.count : prompt.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count }
    private var historyBytes: Int {
        guard page == .chat, state.conversation != nil else { return 0 }
        return (currentChat?.messages.suffix(11) ?? []).reduce(0) { $0 + $1.text.utf8.count }
    }
    private var exceedsBudget: Bool { inputBytes > (subscriptionModel == nil ? 24_000 : 4000) }
    private var effectiveBasic: Bool { (basicMode && subscriptionModel == nil) || currentChat?.localOnly == true }
    private var canSend: Bool { ready && !state.busy && state.activeCount < 3 && (effectiveBasic || subscriptionModel != nil || AppState.isMacCommand(prompt) || VaultIntent.detect(prompt) != nil || LocalIntelligence.isLocalCommand(prompt) || (routing.mode == .manual ? validModel : (try? routing.candidates(primary: ModelConfig(provider: provider, model: modelID, endpoint: provider == .local ? endpoint : nil))) != nil)) && inputBytes > 0 && !exceedsBudget }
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
        if integrationControls { state.conversation = nil; return }
        saveDraft(); state.conversation = nil; homeDraft = ""; prompt = ""; chatOutcome = .idle; state.status = ""
        showTextHome = false; setPage(.home) // Create the stored conversation only when its first message is sent.
    }
    private func openConversation(_ c: Conversation) {
        guard (canChangeContext || (state.busy && c.id == state.conversation)), c.workspaceID == state.workspace else { return }
        if state.conversation != c.id { saveDraft(); prompt = chatDrafts[c.id] ?? "" }
        state.conversation = c.id; chatOutcome = .idle; setPage(.chat)
    }
    private func saveDraft() { if let id = state.conversation { chatDrafts[id] = prompt } else { homeDraft = prompt } }
    private func rememberConfig() {
        if let w = state.workspace, configWorkspace == w {
            let config = ModelConfig(provider: provider, model: model, endpoint: provider == .local ? endpoint : nil)
            configs[w] = config
            if validModel, let data = try? JSONEncoder().encode(config) { UserDefaults.standard.set(data, forKey:"kelvin.config.\(w.uuidString)") }
        }
    }
    private func restoreConfig() {
        configWorkspace = state.workspace
        subscriptionModel = state.workspace.flatMap { UserDefaults.standard.string(forKey: "kelvin.chatgpt.model.\($0.uuidString)") }.flatMap { $0.range(of:"^(direct/)?openai/[A-Za-z0-9][A-Za-z0-9._-]{0,127}$",options:.regularExpression) != nil ? $0 : nil }; chatGPTGeneration = UUID(); chatGPTJob?.cancel(); chatGPTJob = nil; chatGPTStatus = .initial; chatGPTChoice = ""
        let config = state.workspace.flatMap { id in configs[id] ?? UserDefaults.standard.data(forKey:"kelvin.config.\(id.uuidString)").flatMap { try? JSONDecoder().decode(ModelConfig.self,from:$0) } }
        basicMode = config == nil || (state.workspace.map { UserDefaults.standard.bool(forKey: "kelvin.basic.\($0.uuidString)") } ?? true); chatDrafts = [:]; homeDraft = ""
        provider = config?.provider ?? .gemini; model = config?.model ?? ""; endpoint = config?.endpoint ?? ""
        routing = state.workspace.flatMap { UserDefaults.standard.data(forKey: "kelvin.routing.\($0.uuidString)") }.flatMap { try? JSONDecoder().decode(RoutingPolicy.self, from: $0) } ?? RoutingPolicy()
        vaultProvider = provider == .onDevice ? .gemini : provider; key = ""; prompt = ""; search = ""; memorySearch = ""; linkFrom = nil; linkTo = nil; linkRelation = ""; macOrigin = ""; macToken = ""; gatewayOrigin = ""; gatewayToken = ""; remotePrompt = ""; dedicatedGateway = false; cloudOrigin = ""; cloudToken = ""; backupCode = ""; chatOutcome = .idle
    }
    private func changeWorkspace(_ id: UUID) {
        guard canChangeContext else { return }
        if id == state.workspace { return }
        rememberConfig(); operation = true; state.status = ""
        Task { await state.select(id); restoreConfig(); state.conversation = nil; operation = false; if !integrationControls { setPage(.home) } }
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
            if state.workspace != old { name = ""; restoreConfig(); state.conversation = nil; if !integrationControls { setPage(.home) } }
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
        let text = LearningCommand.recognizes(prompt) ? prompt : prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if let intent = VaultIntent.detect(text) { prompt = ""; homeDraft = ""; if let id = state.conversation { chatDrafts[id] = nil }; composerFocused = false; vaultIntent = intent; return }
        let config = ModelConfig(provider: provider, model: modelID, endpoint: provider == .local ? endpoint : nil)
        let needsConversation = page == .home || state.conversation == nil
        let useBasic = effectiveBasic
        let selectedSubscription = subscriptionModel
        guard !exceedsBudget else { state.status = "The message and recent history exceed the provider input limit."; return }
        operation = true; state.status = ""; chatOutcome = .idle; composerFocused = false
        Task {
            if needsConversation { state.conversation = nil; await state.newChat() }
            if state.conversation != nil {
                if state.send(text, config: config, policy: routing, basic: useBasic, subscriptionModel: selectedSubscription) { prompt = ""; homeDraft = ""; if let id = state.conversation { chatDrafts[id] = nil }; setPage(.chat) }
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
        TabView(selection: Binding(get: { selectedTab }, set: { tab in
            guard tab != selectedTab else { return }
            switch tab { case .chat: setPage(state.conversation == nil ? .home : .chat); case .tasks: setPage(.activity); case .vault: setPage(.vault); case .services: setPage(.connections); case .profile: setPage(.personal) }
        })) {
            ForEach(KelvinTab.allCases, id: \.self) { tab in
                NavigationStack {
                    VStack(spacing: 0) {
                        if !started { ProgressView("Opening Kelvin…").frame(maxHeight: .infinity) }
                        else if selectedTab == tab {
                            if state.activeCount + state.remoteActiveCount > 0 && page != .activity { activeRequestBar }
                            if !state.status.isEmpty && !state.busy && page != .chat && state.status != "Completed" { statusBar }
                            pageBody.frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else { Color.clear }
                    }
                    .background(KelvinDesign.background)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        if !regular { ToolbarItem(placement: .topBarLeading) { Button { setDrawer(true) } label: { Image(systemName: "line.3.horizontal") }.accessibilityLabel("Open chats") } }
                        ToolbarItem(placement: .principal) {
                            if tab == .chat { KelvinWordmark(width: 82) }
                            else { Text(LocalizedStringKey(tab.rawValue)).font(.headline) }
                        }
                        if tab == .chat { ToolbarItem(placement: .topBarTrailing) { Button { showLive = true } label: { Image(systemName: "waveform.circle") }.accessibilityLabel("Kelvin Live").disabled(!ready) } }
                        if tab == .chat { ToolbarItem(placement: .topBarTrailing) { Button(action: newConversation) { Image(systemName: "square.and.pencil") }.accessibilityLabel("New chat").disabled(!canChangeContext) } }
                    }
                }.tabItem { Label(LocalizedStringKey(tab.rawValue), systemImage: tab.icon) }.tag(tab)
            }
        }.tint(KelvinDesign.accent(accentName))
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
        if !integrationControls && !introductionSeen && state.workspace != nil { firstVoice = true; showVoiceInfo = true }
    }

    private var embeddedContent: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !started { ProgressView() } else {
                    if section == .tasks { List { LocalTaskSections(state: state).id(state.workspace) } }
                    else if section == .personality { KelvinPersonalityView(state: state) }
                    else if section == .vaultAccess { credentialManager }
                    else {
                        switch page {
                        case .connections: servicesView
                        case .vault: vaultView
                        case .memory: memoryView
                        case .activity: activityView
                        case .workspaces: workspacesView
                        case .personal: personalView
                        case .browser: KelvinBrowserPage()
                        case .infrastructure: infrastructureView
                        case .conversations: conversationsView
                        default: Text("Return to the Kelvin chat to continue.").foregroundStyle(.secondary)
                        }
                    }
                }
                if !state.status.isEmpty { Text(LocalizedStringKey(state.status)).font(.caption).foregroundStyle(.secondary).padding(8) }
            }.navigationTitle(LocalizedStringKey(embeddedTab && page != startPage ? page.rawValue : section.rawValue)).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if !embeddedTab { ToolbarItem(placement: .confirmationAction) { Button("Done") { rememberConfig(); closePanel() } } }
                    else if page != startPage { ToolbarItem(placement: .topBarLeading) { Button { setPage(startPage) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Back") } }
                }
                .onDisappear { if embeddedTab && page == .connections { rememberConfig() } }
        }
    }
    private var lifecycleView: some View {
        embeddedContent
        .preferredColorScheme(KelvinAppearance(rawValue: appearance)?.scheme)
        .task(id: state.workspace) {
            if !started || configWorkspace != state.workspace { restoreConfig(); started = state.workspace != nil }
        }
        // The upstream chat owns launch and navigation; no legacy launch screen is shown.
        .onChange(of: state.workspace) { _, _ in showLive = false }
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
        .onChange(of: scenePhase) { _, phase in if phase == .background { key = ""; setupKey = ""; setupModels = []; setupModel = ""; telegramToken = ""; state.pauseTelegram() } }
         .sheet(isPresented: $showAbout) { NavigationStack { VStack(spacing: 20) { KelvinPresence().frame(width: 130); KelvinWordmark(); Text("Private Personal Intelligence").foregroundStyle(.secondary); Text("Your intelligence. Your accounts. Your control.").multilineTextAlignment(.center) }.padding(32).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { showAbout = false } } } } }
        .sheet(isPresented: $showPersonality) { KelvinPersonalityView(state: state) }
        .sheet(isPresented: $taskTools) { NavigationStack { List { LocalTaskSections(state: state).id(state.workspace) }.navigationTitle("Task tools").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { taskTools = false } } } } }
        .sheet(isPresented: $showCredentialManager) { NavigationStack { credentialManager.navigationTitle("Saved access").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showCredentialManager = false } } } } }
        .sheet(isPresented: $showTelegram) { telegramSheet }
        .sheet(item: $vaultIntent) { intent in if let w = state.workspace { VaultIntentSheet(state: state, workspace: w, intent: intent) } }
        .sheet(item: $remoteDetail) { run in remoteMonitor(run) }
        .sheet(isPresented:$showRemoteComposer,onDismiss:{ gatewayToken = ""; remotePrompt = ""; dedicatedGateway = false }) { remoteComposer }
        .sheet(isPresented: $editor, onDismiss: clearMemoryDraft) { memoryEditor }
        .fullScreenCover(isPresented: $showLive) {
            NavigationStack {
                liveSurface
                    .navigationTitle("Kelvin Live")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { showLive = false } } }
            }.tint(KelvinDesign.accent(accentName))
        }
        .fullScreenCover(isPresented: $showVoiceInfo, onDismiss: { if firstVoice { introductionSeen = true }; firstVoice = false; setPage(.home) }) { KelvinVoiceView(state: state, config: ModelConfig(provider: provider, model: modelID, endpoint: provider == .local ? endpoint : nil), routing: routing, basic: firstVoice || effectiveBasic, firstMeeting: firstVoice) }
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


    private var activeRequestBar: some View {
        Button { setPage(.activity) } label: { HStack { ProgressView(); Text("Kelvin is working · \(state.activeCount + state.remoteActiveCount)").font(.footnote.weight(.medium)); Spacer(); Image(systemName: "chevron.right").font(.caption) } }.buttonStyle(.plain)
            .padding(.horizontal, 20).padding(.vertical, 8).background(KelvinDesign.surface)
    }
    private var statusBar: some View {
        HStack(alignment: .top) {
            Text(LocalizedStringKey(state.status)).font(.footnote).textSelection(.enabled)
            Spacer(minLength: 4)
            KelvinIconButton(symbol: "xmark", label: "Dismiss status") { state.status = "" }
        }.padding(.leading, 20).background(KelvinDesign.surface)
    }
    @ViewBuilder private var pageBody: some View {
        switch page {
        case .home: home
        case .discover: personalView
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
                    ForEach([KelvinPage.workspaces, .activity, .vault, .connections, .memory]) { navRow($0) }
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

    private func groupLabel(_ label: String) -> some View { Text(label).font(.caption2.weight(.medium)).tracking(1).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 15).padding(.bottom, 4) }
    private func navLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 12) { Image(systemName: icon).frame(width: 23); Text(LocalizedStringKey(title)).font(.subheadline).lineLimit(2); Spacer(minLength: 0) }
            .padding(.horizontal, 12).padding(.vertical, 9).frame(minHeight: 44).contentShape(Rectangle())
    }
    private func navRow(_ target: KelvinPage) -> some View {
        Button { setPage(target) } label: { navLabel(target.rawValue, icon: target.icon).background(page == target ? KelvinDesign.surface : Color.clear, in: RoundedRectangle(cornerRadius: 12)) }.buttonStyle(.plain).disabled(operation)
    }

    private var home: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 16) {
                    KelvinPresence(expression: expression).frame(width: 205)
                    Text("I’m here.").font(.system(.largeTitle, weight: .semibold)).tracking(-1.4)
                    Text("What shall we do today?").foregroundStyle(.secondary)
                    HStack(spacing: 20) {
                        KelvinIconButton(symbol: "keyboard", label: "Write a message") { showTextHome.toggle(); composerFocused = showTextHome }
                        KelvinIconButton(symbol: "waveform", label: "Talk to Kelvin", prominent: true) { showVoiceInfo = true }.disabled(subscriptionModel != nil)
                        KelvinIconButton(symbol: "paperclip", label: "Attach a document") { importWorkspace = state.workspace; importConversation = state.conversation; importingText = true; importing = true; showTextHome = true }
                    }.padding(.top, 14)
                    Button { showLive = true } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "waveform.circle.fill").font(.title2)
                            VStack(alignment: .leading, spacing: 3) { Text("Kelvin Live").font(.headline); Text("Голос и зрение в реальном времени").font(.caption).foregroundStyle(.secondary) }
                            Spacer(); Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        }.kelvinCard()
                    }.buttonStyle(.plain).disabled(!ready)
                    Label(LocalizedStringKey(effectiveBasic ? "Kelvin Basic · on this device" : subscriptionModel != nil ? (subscriptionModel?.hasPrefix("direct/") == true ? "ChatGPT · direct on iPhone" : "ChatGPT · subscription on Mac") : "Your connected intelligence"), systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
                    if subscriptionModel != nil { Text("Text only · no automatic provider fallback").font(.footnote).foregroundStyle(.secondary) }
                    if effectiveBasic { Button("Explore more intelligence") { setPage(.connections) }.font(.footnote).kelvinGlass() }
                }.padding(28).frame(maxWidth: .infinity).padding(.top, 40)
            }.scrollDismissesKeyboard(.interactively)
            if showTextHome || !prompt.isEmpty { composer }
        }
    }

    private var liveSurface: some View {
            let origin = state.savedRemoteOrigin
            let workspace = state.workspace
            return KelvinLiveAcceptance(taskSubmit: !origin.isEmpty && state.hasRemoteAccess(origin:origin) ? { prompt in
                guard state.workspace == workspace, state.savedRemoteOrigin == origin, state.hasRemoteAccess(origin:origin),
                      let id = await state.startRemote(origin:origin,token:"",prompt:prompt) else { return "Task not confirmed. Check Activity." }
                // Observe only the journal entry returned by this submission. Never resend.
                for _ in 0..<600 {
                    guard !Task.isCancelled,state.workspace == workspace else { return "Tracking stopped; the task may still be running." }
                    if let job=state.remoteRuns.first(where:{$0.id==id}) {
                        switch job.phase {
                        case .replyReceived: return "OpenClaw reply received. Review external effects in Activity."
                        case .aborted: return "OpenClaw reported an aborted task."
                        case .failed: return "OpenClaw task failed. Check Activity."
                        case .uncertain: return "OpenClaw outcome uncertain. Do not retry automatically."
                        default: break
                        }
                    }
                    do { try await Task.sleep(for:.seconds(1)) } catch { return "Tracking stopped; check Activity." }
                }
                return "Task status pending. Check Activity; do not retry automatically."
            } : nil, memoryChoices:state.liveMemoryChoices(workspace),validateMemory:{ text in
                await state.authorizeLiveMemory(text,workspace:workspace)
            },saveMemory:{ text in
                await state.saveLiveMemory(text,workspace:workspace)
            }, productMode: true)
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
            } else if subscriptionModel == nil && !effectiveBasic && !validModel && ready {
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
                    KelvinIconButton(symbol: "waveform", label: "Voice options") { composerFocused = false; showVoiceInfo = true }.disabled(subscriptionModel != nil)
                    KelvinIconButton(symbol: "arrow.up", label: (effectiveBasic || AppState.isMacCommand(prompt) || LearningCommand.recognizes(prompt)) ? "Send locally" : "Send to selected provider", prominent: true, action: send).disabled(!canSend).opacity(canSend ? 1 : 0.4)
                } else {
                    KelvinIconButton(symbol: "waveform", label: "Voice options", prominent: true) { composerFocused = false; showVoiceInfo = true }.disabled(subscriptionModel != nil)
                }
            }
        }.padding(9).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius))
            .padding(.horizontal, 12).padding(.vertical, 8)
    }
    private var contextButton: some View {
        Button { setPage(.connections) } label: {
            HStack(spacing: 4) { Text(effectiveBasic ? "Kelvin Basic" : subscriptionModel != nil ? "ChatGPT" : providerTitle(provider)).lineLimit(1); Image(systemName: "chevron.down").font(.caption2) }
                .font(.caption).foregroundStyle(.secondary).frame(minHeight: 44)
        }.buttonStyle(.plain).disabled(!canChangeContext).accessibilityLabel("Intelligence, current: \(effectiveBasic ? "Kelvin Basic" : subscriptionModel != nil ? "ChatGPT subscription" : providerTitle(provider))")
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
                            HStack(spacing: 12) { KelvinPresence(expression: .thinking).frame(width: 38); Text(LocalizedStringKey(state.status)).font(.subheadline).foregroundStyle(.secondary); Spacer(); ProgressView() }
                        } else if !state.status.isEmpty {
                            Text(LocalizedStringKey(state.status)).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if state.canRetry {
                            Button("Retry saved request") { state.retry(config:ModelConfig(provider:provider,model:modelID,endpoint:provider == .local ? endpoint : nil),policy:routing,basic:effectiveBasic) }.disabled(!ready || state.activeCount >= 3 || subscriptionModel != nil || (!effectiveBasic && (routing.mode == .manual ? !validModel : (try? routing.candidates(primary:ModelConfig(provider:provider,model:modelID,endpoint:provider == .local ? endpoint : nil))) == nil)))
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
        Button(LocalizedStringKey(c.pinned == true ? "Unpin" : "Pin"), systemImage: "pin") { Task { await state.updateChat(c, pinned: c.pinned != true) } }
        Button(LocalizedStringKey(c.archived == true ? "Unarchive" : "Archive"), systemImage: "archivebox") { Task { await state.updateChat(c, archived: c.archived != true) } }
        Button("Delete", systemImage: "trash", role: .destructive) { deletingChat = c; showChatDelete = true }.disabled(state.runningIDs.contains(c.id))
    }
    private var infrastructureView: some View {
        List {
            Section("My iPhone") { LabeledContent("Local model") { Text(LocalizedStringKey(state.localModelInstalled ? "Imported" : "Not installed")) }; Button("Configure local intelligence") { setPage(.connections) } }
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
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                KelvinPageTitle(title: "Your work", subtitle: "Everything Kelvin is doing for you.")
                KelvinPrimaryButton(title:"Give Kelvin a task on my computer") { gatewayOrigin = state.savedRemoteOrigin; gatewayToken = ""; remotePrompt = ""; dedicatedGateway = false; showRemoteComposer = true }
                VStack(alignment: .leading, spacing: 14) {
                    HStack { Image(systemName: "waveform.path").foregroundStyle(KelvinDesign.signal); Text("In progress").font(.headline); Spacer(); Text("\(state.activeCount + state.remoteActiveCount)").font(.title2.weight(.semibold)) }
                    ForEach(state.conversations.filter { state.runningIDs.contains($0.id) }) { c in
                        HStack { Button { openConversation(c) } label: { VStack(alignment: .leading) { Text(displayTitle(c)).font(.subheadline.weight(.medium)); Text("Working").font(.caption).foregroundStyle(.secondary) } }.buttonStyle(.plain); Spacer(); KelvinIconButton(symbol: "stop.fill", label: "Stop") { state.stop(c.id) } }
                    }
                    ForEach(state.remoteRuns.filter { [.prepared,.submitting,.running,.stopping,.uncertain].contains($0.phase) }) { run in
                        KelvinRow(title: run.prompt, subtitle: run.phase == .uncertain ? "Host confirmation needed" : run.phase.rawValue.capitalized, symbol: "desktopcomputer") { remoteDetail = run }
                    }
                    if state.activeCount == 0 && !state.remoteRuns.contains(where: { [.prepared,.submitting,.running,.stopping,.uncertain].contains($0.phase) }) { Text("Nothing running right now.").font(.subheadline).foregroundStyle(.secondary) }
                }.kelvinCard()
                KelvinRow(title: "Needs your attention", subtitle: "\(state.localTasks.filter { $0.phase == .awaitingApproval }.count) awaiting approval", symbol: "hand.raised") { taskTools = true }
                KelvinRow(title: "Task tools", subtitle: "Prepare and manage local work", symbol: "checklist") { taskTools = true }
                Text("Recent work").font(.title3.weight(.semibold))
                if state.checkpoints.isEmpty && state.localTasks.isEmpty && state.remoteRuns.isEmpty { Text("Completed work will appear here.").foregroundStyle(.secondary) }
                ForEach(state.checkpoints.filter { !state.runningIDs.contains($0.conversationID) }, id: \.id) { request in
                    if let c = state.conversations.first(where: { $0.id == request.conversationID }) { KelvinRow(title: displayTitle(c), subtitle: request.phase.rawValue.capitalized, symbol: request.phase == .completed ? "checkmark.circle" : "clock") { openConversation(c) } }
                }
                ForEach(state.localTasks) { task in KelvinRow(title: task.skill.title, subtitle: task.phase.rawValue, symbol: "doc.text") { taskTools = true } }
                ForEach(state.remoteRuns.filter { ![.prepared,.submitting,.running,.stopping,.uncertain].contains($0.phase) }) { run in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(run.prompt).font(.headline)
                        Text(LocalizedStringKey(run.phase.rawValue)).font(.caption).foregroundStyle(.secondary)
                        if let reply = run.reply { Text(reply).font(.subheadline).textSelection(.enabled) }
                        remoteOutcomeReview(run)
                    }.kelvinCard()
                }
            }.padding(20).frame(maxWidth: 650).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func remoteOutcomeReview(_ run: RemoteRun) -> some View {
        if run.phase == .replyReceived {
            Text("Reply received — external outcome requires separate verification.").font(.caption).foregroundStyle(.secondary)
            if let review = run.outcomeReview { Text("Your assessment: \(review.rawValue)").font(.caption) }
            Menu("Review actual outcome") {
                Button("I checked: achieved") { Task { await state.reviewRemote(run,outcome:.achieved) } }
                Button("I checked: not achieved") { Task { await state.reviewRemote(run,outcome:.notAchieved) } }
                if run.outcomeReview != nil { Button("Clear assessment") { Task { await state.reviewRemote(run,outcome:nil) } } }
            }
        }
    }

    private var remoteComposer: some View {
        NavigationStack { ScrollView { VStack(alignment:.leading, spacing:18) {
            KelvinPresence().frame(width:100).frame(maxWidth:.infinity)
            KelvinPageTitle(title:"Work on my computer", subtitle:"Tell Kelvin what you need done.")
            TextField("Your task…",text:$remotePrompt,axis:.vertical).lineLimit(3...7).padding(14).background(KelvinDesign.surface,in:RoundedRectangle(cornerRadius:18))
            if !state.hasRemoteAccess(origin:gatewayOrigin) {
                Text("Connect your isolated computer runtime first.").font(.subheadline).foregroundStyle(.secondary)
                TextField("Secure computer address (wss://…)",text:$gatewayOrigin).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                SecureField("Computer access",text:$gatewayToken).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
            } else { Label("Saved computer connection",systemImage:"lock.shield").font(.subheadline); Button("Use a different computer") { gatewayOrigin = ""; gatewayToken = ""; dedicatedGateway = false }.kelvinGlass() }
            Toggle("I authorize this task on my isolated computer",isOn:$dedicatedGateway)
            Text("Only this task is shared. The computer must enforce its own sandbox and approval policy. Vault contents are not attached.").font(.footnote).foregroundStyle(.secondary)
            KelvinPrimaryButton(title:"Review and run") { confirmRemoteComposer = true }.disabled(!dedicatedGateway || remotePrompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || (try? GatewayContract.endpoint(gatewayOrigin)) == nil || (gatewayToken.isEmpty && !state.hasRemoteAccess(origin:gatewayOrigin)))
        }.padding(24) }.navigationTitle("New task").toolbar { ToolbarItem(placement:.cancellationAction) { Button("Close") { showRemoteComposer = false } } } }
        .confirmationDialog("Send this task to your computer?",isPresented:$confirmRemoteComposer,titleVisibility:.visible) {
            Button("Authorize and send") { let origin = gatewayOrigin, token = gatewayToken, task = remotePrompt; gatewayToken = ""; remotePrompt = ""; showRemoteComposer = false; Task { await state.startRemote(origin:origin,token:token,prompt:task) } }; Button("Cancel",role:.cancel) {}
        } message: { Text("External actions may have consequences. Kelvin reports the actual host state and does not automatically resend after connection loss.") }
    }
    private func remoteMonitor(_ original: RemoteRun) -> some View {
        NavigationStack { ScrollView { VStack(alignment: .leading, spacing: 18) {
            if let run = state.remoteRuns.first(where: { $0.id == original.id }) {
                KelvinPresence(expression: run.phase == .running ? .thinking : .idle).frame(width: 90).frame(maxWidth: .infinity)
                KelvinPageTitle(title: "Your computer", subtitle: run.phase.rawValue.capitalized)
                Text(run.prompt).font(.headline)
                if let reply = run.reply ?? state.remotePreviews[run.id] { Text(reply).textSelection(.enabled).kelvinCard() }
                else { Text("Waiting for a verified update from the host.").foregroundStyle(.secondary) }
                if [.running,.uncertain].contains(run.phase), run.runID != nil { Button("Request stop", role: .destructive) { Task { await state.stopRemote(run) } }.kelvinGlass() }
                remoteOutcomeReview(run)
                Text("This is the host’s text activity, not a browser video. A reply is not proof that an external action succeeded.").font(.footnote).foregroundStyle(.secondary)
            } else { Text("Task unavailable in this workspace.") }
        }.padding(24) }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { remoteDetail = nil } } } }
    }
    private func providerTitle(_ value: Provider) -> String {
        value.displayName
    }
    private func persistRouting() { if let w = state.workspace, let data = try? JSONEncoder().encode(routing) { UserDefaults.standard.set(data, forKey: "kelvin.routing.\(w.uuidString)") } }
    private func clearSetup() { setupProvider = nil; setupKey = ""; setupModels = []; setupModel = ""; setupNotice = ""; setupManual = false; showGoogleSetup = false; googleProject = ""; googleServiceAccount = "" }
    private func chooseBasic() { subscriptionModel = nil; if let w = state.workspace { UserDefaults.standard.removeObject(forKey: "kelvin.chatgpt.model.\(w.uuidString)") }; basicMode = true; if let w = state.workspace { UserDefaults.standard.set(true, forKey: "kelvin.basic.\(w.uuidString)") }; newConversation() }
    private func chooseExternal() { subscriptionModel = nil; if let w = state.workspace { UserDefaults.standard.removeObject(forKey: "kelvin.chatgpt.model.\(w.uuidString)") }; basicMode = false; if let w = state.workspace { UserDefaults.standard.set(false, forKey: "kelvin.basic.\(w.uuidString)") }; rememberConfig(); newConversation() }
    private var servicesView: some View {
        Group {
            if showAdvanced { VStack(spacing: 0) { Button("Back to services") { showAdvanced = false }.frame(maxWidth: .infinity, alignment: .leading).padding(); connectionsView } }
            else { ScrollView { VStack(alignment: .leading, spacing: 18) {
                KelvinPageTitle(title: "Connections", subtitle: "Make Kelvin yours.")
                Button(action: chooseBasic) { HStack { KelvinPresence(animated: false).frame(width: 52); VStack(alignment: .leading) { Text("Kelvin Basic").font(.headline); Text("Local · no account needed").font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: basicMode ? "checkmark.circle.fill" : "chevron.right") }.padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20)) }.buttonStyle(.plain)
                if !state.hasConversationalBasic {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Private intelligence").font(.headline)
                        Text("Download a small conversational model. Your conversations stay on this device. About 639 MB; Wi-Fi recommended.").font(.subheadline).foregroundStyle(.secondary)
                        if let progress = state.basicDownloadProgress { ProgressView(value: progress); Button("Cancel download") { state.cancelBasicDownload() }.kelvinGlass() }
                        else { KelvinPrimaryButton(title: "Download private intelligence") { state.downloadBasic() }.disabled(state.activeCount > 0) }
                        if !state.basicDownloadStatus.isEmpty { Text(state.basicDownloadStatus).font(.caption).foregroundStyle(.secondary) }
                    }.kelvinCard()
                }
                Text("AI Models").font(.title3.weight(.semibold))
                KelvinDirectSIWCCard(workspace: state.workspace, selectedModel: subscriptionModel, enabled: ready && state.activeCount == 0 && chatGPTJob == nil, select: { model in
                    guard let w = state.workspace else { return }
                    let route = "direct/" + model
                    subscriptionModel = route
                    UserDefaults.standard.set(route, forKey: "kelvin.chatgpt.model.\(w.uuidString)")
                    newConversation(); showTextHome = true
                })
                DisclosureGroup("ChatGPT via OpenClaw · Mac") { chatGPTCard }
                ForEach(Provider.directCatalog.filter { $0 != .openAI }, id: \.self) { p in
                    Button { clearSetup(); setupProvider = p } label: {
                        HStack(spacing: 12) {
                            Image(systemName: p == .anthropic ? "asterisk" : "sparkles").font(.system(size: 25, weight: .medium)).frame(width: 42, height: 42)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(providerTitle(p)).font(.headline)
                                Text(state.workspace.map { state.hasSavedAccess(p, workspace: $0) } == true ? "Access saved" : "Manage account").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(); Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20))
                    }.buttonStyle(.plain).disabled(!ready)
                }
                Text("Apps & devices").font(.title3.weight(.semibold))
                KelvinRow(title: "Browser", subtitle: "Open and browse websites", symbol: "globe") { setPage(.browser) }
                KelvinRow(title: "My devices", subtitle: "Personal computer and runtime", symbol: "desktopcomputer") { setPage(.infrastructure) }
                Button { showAdvanced = true } label: { navLabel("Advanced connections & routing", icon: "slider.horizontal.3") }.buttonStyle(.plain)
                KelvinRow(title: "Telegram", subtitle: "Talk to Kelvin in your messenger", symbol: "paperplane.fill") { showTelegram = true }
                Text("These connections use official provider endpoints. OpenRouter routes requests through third parties; choose it only if you agree. Runtime-only providers depend on your connected computer.").font(.footnote).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 620).frame(maxWidth: .infinity) } }
        }
    }
    // The subscription route is intentionally separate from the OpenAI Platform API key.
    private var chatGPTCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "circle.hexagongrid.fill").font(.system(size: 30, weight: .medium)).frame(width: 42, height: 42).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("ChatGPT").font(.title3.weight(.semibold))
                    if chatGPTStatus.verified { Label("Connected", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                    else if chatGPTStatus.working { Text("Connecting securely…").font(.caption).foregroundStyle(.secondary) }
                    else if chatGPTStatus.state == "unverified" { Text("Account saved · test required").font(.caption).foregroundStyle(.secondary) }
                    else { Text("Connect your existing account").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if chatGPTStatus.verified { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title2) }
                else { Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary) }
            }
            if chatGPTStatus.verified {
                LabeledContent("Account", value: chatGPTStatus.account ?? "ChatGPT (plan not reported)").font(.subheadline)
                LabeledContent("Authentication", value: "Codex OAuth").font(.subheadline)
                LabeledContent("Billing") { Text("Subscription / quota") }.font(.subheadline)
                LabeledContent("Runtime", value: "OpenClaw · Mac").font(.subheadline)
                if let time = chatGPTStatus.verifiedAt, time.isFinite, time > 0 {
                    LabeledContent("Last verified") { Text(Date(timeIntervalSince1970: time), style: .relative) }.font(.caption)
                }
            }
            if chatGPTStatus.state == "awaiting", let code = chatGPTStatus.deviceCode,
               code.range(of: "^[A-Z0-9]{4,5}-[A-Z0-9]{4,5}$", options: .regularExpression) != nil,
               chatGPTStatus.url == "https://auth.openai.com/codex/device", let url = URL(string: "https://auth.openai.com/codex/device") {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Authorize your device", systemImage: "shield.checkered").font(.headline)
                    Text(code).font(.system(.title2, design: .monospaced).weight(.semibold)).textSelection(.enabled).accessibilityLabel("One-time device code \(code)")
                    Button { openURL(url) } label: { Label("Open official OpenAI sign-in", systemImage: "arrow.up.right.square").frame(maxWidth: .infinity, minHeight: 36) }.kelvinGlass(prominent: true)
                    Text("Use only the code shown here. Return to Kelvin after approving the sign-in. Never share the code with another person.").font(.caption).foregroundStyle(.secondary)
                }.padding(12).background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: 14))
            } else if !chatGPTStatus.verified && chatGPTStatus.state != "unverified" && !chatGPTStatus.working {
                Button { chatGPTConfirmConnect = true } label: {
                    Label("Continue with ChatGPT", systemImage: "circle.hexagongrid").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(KelvinDesign.background).background(Color.primary, in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain).disabled(!ready || state.busy || chatGPTJob != nil)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { ForEach(["Free", "Go", "Plus", "Pro", "Business"], id: \.self) { plan in Text(plan).font(.caption2.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 5).background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: 7)) } }
                    Text("Free · Go · Plus · Pro · Business").font(.caption)
                }
                Text("No API key required. Eligibility and usage depend on your account and model.").font(.caption).foregroundStyle(.secondary)
            }
            if chatGPTStatus.working { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
            if !chatGPTStatus.models.isEmpty && !chatGPTStatus.working {
                Picker("Model", selection: $chatGPTChoice) { Text("Select model").tag(""); ForEach(chatGPTStatus.models, id: \.self) { ref in Text(ref).tag(ref) } }.pickerStyle(.menu)
                Button("Test connection") { chatGPTOperation("test", model: chatGPTChoice) }.kelvinGlass().disabled(chatGPTChoice.isEmpty || chatGPTJob != nil || state.busy)
                if chatGPTStatus.verified && chatGPTChoice == chatGPTStatus.model {
                    KelvinPrimaryButton(title: subscriptionModel == chatGPTChoice ? "Selected for text chat" : "Use in Kelvin chat") {
                        guard let w = state.workspace else { return }; subscriptionModel = chatGPTChoice; UserDefaults.standard.set(chatGPTChoice,forKey:"kelvin.chatgpt.model.\(w.uuidString)"); newConversation(); showTextHome = true
                    }.disabled(!ready || state.busy || chatGPTJob != nil)
                    Text("Only your current text is sent. No Vault, memory, tools, or automatic paid fallback. Voice uses a separate connection.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if chatGPTStatus.state == "error" {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Connection requires attention", systemImage: "exclamationmark.triangle").font(.subheadline.weight(.semibold))
                    Text(chatGPTStatus.explanation).font(.subheadline).foregroundStyle(.secondary)
                    Text("Diagnostic: \(chatGPTStatus.code)").font(.caption.monospaced()).textSelection(.enabled)
                    Button("Copy diagnostics") { UIPasteboard.general.string = "Kelvin ChatGPT: \(chatGPTStatus.code)" }.font(.caption).kelvinGlass()
                }.padding(12).background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: 12))
            } else { Text(chatGPTStatus.explanation).font(.caption).foregroundStyle(.secondary) }
            if chatGPTStatus.working {
                Button("Cancel operation", role: .cancel) { chatGPTOperation("cancel") }.kelvinGlass().disabled(state.busy)
            } else {
                Button("Check account & models") { chatGPTOperation("inspect") }.kelvinGlass().disabled(chatGPTJob != nil || state.busy || !ready)
                if chatGPTStatus.verified || chatGPTStatus.state == "unverified" || !chatGPTStatus.models.isEmpty || chatGPTStatus.state == "error" {
                    Button("Disconnect account", role: .destructive) { chatGPTConfirmDisconnect = true }.font(.subheadline).disabled(chatGPTJob != nil || state.busy || !ready)
                }
            }
            Divider()
            Button("OpenAI Platform API key (separate)") { clearSetup(); setupProvider = .openAI }.font(.caption).foregroundStyle(.secondary).disabled(!ready)
        }.padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20))
            .task(id: state.workspace) { chatGPTOperation("status") }
            .onDisappear { chatGPTGeneration = UUID(); chatGPTJob?.cancel(); chatGPTJob = nil }
            .confirmationDialog("Connect your ChatGPT account?", isPresented: $chatGPTConfirmConnect, titleVisibility: .visible) {
                Button("Continue securely") { chatGPTOperation("start", authenticate: true) }; Button("Cancel", role: .cancel) {}
            } message: { Text("OpenClaw on your paired Mac will start an isolated Codex sign-in. Your password is entered only on OpenAI. Existing providers are not changed.") }
            .confirmationDialog("Disconnect this ChatGPT profile?", isPresented: $chatGPTConfirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { chatGPTOperation("disconnect", authenticate: true) }; Button("Cancel", role: .cancel) {}
            } message: { Text("Remove only the isolated subscription credential on your Mac. This does not sign out of the ChatGPT app or revoke all OpenAI sessions.") }
    }
    private func chatGPTOperation(_ action: String, model: String? = nil, authenticate: Bool = false) {
        guard let w = state.workspace else { return }
        if action != "cancel" && chatGPTJob != nil { return }
        chatGPTJob?.cancel()
        let generation = UUID(); chatGPTGeneration = generation
        chatGPTJob = Task {
            defer { if chatGPTGeneration == generation { chatGPTJob = nil } }
            do {
                if authenticate { try await state.authorizeChatGPTManagement(for:w) }
                var result = try await state.chatGPTRequest(action,model:model,for:w)
                for attempt in 0...550 {
                    guard !Task.isCancelled, chatGPTGeneration == generation, state.workspace == w else { return }
                    chatGPTStatus = result
                    if !result.models.contains(chatGPTChoice) { chatGPTChoice = result.model ?? result.models.first ?? "" }
                    if !result.working || attempt == 550 { break }
                    try await Task.sleep(for:.seconds(2))
                    result = try await state.chatGPTRequest("status",for:w)
                }
            } catch {
                guard !Task.isCancelled, chatGPTGeneration == generation, state.workspace == w else { return }
                let code = (error as? KelvinChatGPTFailure)?.code ?? "OPERATION_NOT_AUTHORIZED"
                chatGPTStatus = .init(state: "error", code: code)
            }
        }
    }

    private var providerSetup: some View {
        NavigationStack { ScrollView { VStack(spacing: 18) {
            KelvinPresence(expression: setupBusy ? .thinking : .idle).frame(width: 110)
            if let p = setupProvider {
                Text("Connect \(providerTitle(p))").font(.title2.weight(.medium))
                Text("I can guide you through connecting your account. Your subscription may not include developer access.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if !setupManual {
                    if p == .openRouter { KelvinPrimaryButton(title: "Sign in to OpenRouter") { confirmRouterConnect = true }.disabled(setupBusy) }
                    if p == .gemini, KelvinAccountAuthorization.googleClientID != nil {
                        KelvinPrimaryButton(title: "Kelvin, help me connect") { showGoogleSetup = true }.disabled(setupBusy)
                    }
                    Button("Connect manually") { setupManual = true }.kelvinGlass().disabled(setupBusy)
                    if p == .openAI || p == .anthropic { Text("For ChatGPT plan access, use the direct ChatGPT connection in Services. Other subscription routes may require a computer runtime.").font(.footnote).foregroundStyle(.secondary) }
                }
                if showGoogleSetup && p == .gemini {
                    Text("Choose an existing Google Cloud project and a dedicated Gemini service account. Kelvin will create one Gemini-only authorization key. No billing or IAM changes.").font(.subheadline).foregroundStyle(.secondary)
                    TextField("Project number", text: $googleProject).keyboardType(.numberPad).textFieldStyle(.roundedBorder).disabled(setupBusy)
                    TextField("Gemini service account", text: $googleServiceAccount).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder).disabled(setupBusy)
                    KelvinPrimaryButton(title: "Continue with Google") { confirmGoogleCreate = true }.disabled(setupBusy || !ProviderAuthorization.validProject(googleProject) || !ProviderAuthorization.validServiceAccount(googleServiceAccount))
                }
                if !setupManual && setupBusy { ProgressView() }
                if !setupManual && !setupNotice.isEmpty { Text(LocalizedStringKey(setupNotice)).font(.footnote).foregroundStyle(.secondary) }
                if setupManual {
                Button { if let target = p.setupURL { openURL(target) } } label: { Label("Open official setup", systemImage: "arrow.up.right.square").frame(maxWidth: .infinity) }.kelvinGlass(prominent: true).tint(KelvinDesign.accent(accentName))
                SecureField("Access key (or use saved access)", text: $setupKey).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder).disabled(setupBusy).onChange(of: setupKey) { _, _ in setupModels = []; setupModel = "" }
                Button("Find available models") { let secret = setupKey; setupBusy = true; setupNotice = ""; setupModels = []; setupModel = ""; Task { defer { setupBusy = false }; do { setupModels = try await state.availableModels(p, enteredKey: secret); setupModel = setupModels.first ?? ""; setupNotice = setupModels.isEmpty ? "No compatible text models found." : "Choose a model below." } catch { setupNotice = "Unable to load models. Check your access or try advanced setup." } } }.kelvinGlass().disabled(setupBusy)
                if !setupModels.isEmpty { Picker("Model", selection: $setupModel) { ForEach(setupModels, id: \.self) { Text($0).tag($0) } }.pickerStyle(.menu) }
                if setupBusy { ProgressView() }
                if !setupNotice.isEmpty { Text(LocalizedStringKey(setupNotice)).font(.footnote).foregroundStyle(.secondary) }
                KelvinPrimaryButton(title: "Save access & use model") { let secret = setupKey, chosen = setupModel; setupBusy = true; Task { defer { setupBusy = false }; if !secret.isEmpty { guard await state.saveKey(secret, provider:p) else { setupNotice = "Access was not saved. Try again."; return } } else { guard (try? await state.availableModels(p, enteredKey: ""))?.contains(chosen) == true else { setupNotice = "Saved access unavailable. Enter your access key again."; return } }; provider = p; model = chosen; endpoint = ""; routing.mode = .manual; persistRouting(); clearSetup(); chooseExternal() } }.disabled(setupBusy || setupModel.isEmpty)
                }
                Label("Access is stored in your device’s Keychain. It is not included in chat prompts. Only the selected provider receives its credential.", systemImage: "lock.shield").font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(24).frame(maxWidth: 520).frame(maxWidth: .infinity) }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { clearSetup() }.disabled(setupBusy) } } }
        .confirmationDialog("Connect OpenRouter?", isPresented: $confirmRouterConnect, titleVisibility: .visible) { Button("Continue to sign in") { Task { await authorizeProvider(.openRouter) } }; Button("Cancel", role: .cancel) {} } message: { Text("OpenRouter will create a credential on your account. Inference uses your credits and may be sent to third-party model providers.") }
        .confirmationDialog("Create Gemini access?", isPresented: $confirmGoogleCreate, titleVisibility: .visible) { Button("Authorize one restricted key") { Task { await authorizeProvider(.gemini) } }; Button("Cancel", role: .cancel) {} } message: { Text("Google requests Cloud Platform access. Kelvin only creates a Gemini-restricted authorization key in your chosen project and discards the temporary access token. Usage may be billed. No permission or billing changes are performed.") }

    }
    private func authorizeProvider(_ p: Provider) async {
        guard let w = state.workspace, setupProvider == p, !setupBusy else { return }
        setupBusy = true; setupNotice = ""; defer { setupBusy = false }
        let auth = KelvinAccountAuthorization()
        do {
            let access: String
            if p == .openRouter { access = try await auth.openRouter() }
            else if p == .gemini {
                let project = googleProject, service = googleServiceAccount
                let token = try await auth.google()
                guard state.workspace == w, setupProvider == p else { throw KelvinError.wrongWorkspace }
                setupNotice = "Creating a Gemini-only authorization key…"
                access = try await ProviderAuthorization().createGeminiAccess(projectNumber: project, serviceAccount: service, accessToken: token)
            } else { return }
            guard state.workspace == w, setupProvider == p else { throw KelvinError.wrongWorkspace }
            let models = try await state.availableModels(p, enteredKey: access)
            guard !models.isEmpty, state.workspace == w, await state.saveKey(access, provider:p) else { throw KelvinError.denied }
            setupManual = true; showGoogleSetup = false; setupModels = models; setupModel = models.first ?? ""; setupNotice = "Access verified and saved in your local Vault. Choose a model."
        } catch { setupNotice = "Connection not completed. If a key was created, review or revoke it in the provider console before trying again." }
    }
    private var connectionsView: some View {
        List {
            Section("Advanced model configuration") {
                Picker("Provider", selection: Binding(get: { provider }, set: { newValue in if newValue != provider { provider = newValue; model = newValue == .onDevice ? "kelvin-local" : "" } })) { ForEach(Provider.allCases, id: \.self) { Text(providerTitle($0)).tag($0) } }.disabled(!canChangeContext)
                if provider == .local { TextField("Trusted HTTPS runtime origin", text: $endpoint).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!canChangeContext) }
                if provider != .onDevice { TextField("Exact provider model ID", text: $model).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!canChangeContext) }
                if !modelID.isEmpty && !validModel { Text("Enter a valid exact provider model ID.").font(.footnote).foregroundStyle(.secondary) }
                if provider != .onDevice { Button { vaultProvider = provider; showCredentialManager = true } label: { Label("Manage API key", systemImage: "lock.shield") }.disabled(!canChangeContext) }
            }
            Section("On-device model · Qwen3 ChatML") {
                LabeledContent("Imported weights") { Text(LocalizedStringKey(state.localModelInstalled ? "Present" : "Not installed")) }
                TextField("Trusted GGUF SHA-256",text:$localSHA256).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Import compatible GGUF") { importingLocalModel = true; importing = true }.disabled(!canChangeContext || state.activeCount > 0 || localSHA256.range(of:"^[A-Fa-f0-9]{64}$",options:.regularExpression) == nil)
                if state.localModelInstalled { Button("Remove local model",role:.destructive) { confirmLocalRemove = true }.disabled(!canChangeContext || state.activeCount > 0) }
                Text("Use a trusted Qwen3 ChatML GGUF that fits this device. Weights are checked against the SHA-256 you provide. The runtime is experimental until device benchmarks pass.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Intelligence routing") {
                Button("Use selected model in new chat") { chooseExternal() }.disabled(!validModel || !ready)
                Picker("Mode", selection: $routing.mode) { ForEach(IntelligenceMode.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) } }.disabled(!canChangeContext)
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
            Section("Kelvin Mac Runtime") {
                if let w=state.workspace { Text("Workspace: "+w.uuidString.lowercased()).font(.footnote).textSelection(.enabled) }
                TextField("https://your-mac.tailnet.ts.net",text:$macOrigin).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Mac pairing token",text:$macToken)
                Button("Save Mac pairing") { let origin=macOrigin,token=macToken;macToken="";operation=true;Task {await state.pairMac(origin:origin,token:token);operation=false} }.disabled(!canChangeContext || macOrigin.isEmpty || macToken.isEmpty)
                Button("Remove Mac pairing",role:.destructive) {operation=true;Task {await state.unpairMac();operation=false}}.disabled(!canChangeContext)
                Text("Private Tailscale HTTPS only. Send /mac /runtime, /mac /status or /mac /job 1 in chat. No AI model is involved. Only locally approved skills are available.").font(.footnote).foregroundStyle(.secondary)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                KelvinPageTitle(title: "Vault", subtitle: "Your private space.")
                if let workspace = state.workspace { VaultItemSections(state: state, workspace: workspace).id(workspace) }
                KelvinRow(title: "Saved model access", subtitle: "Manage connected intelligence", symbol: "key.horizontal") { showCredentialManager = true }
            }.padding(20).frame(maxWidth: 650).frame(maxWidth: .infinity)
        }
    }
    private var credentialManager: some View {
        Form {
            Picker("Service", selection: $vaultProvider) { ForEach(Provider.allCases.filter { $0 != .onDevice }, id: \.self) { Text(providerTitle($0)).tag($0) } }
            if vaultProvider == .local { TextField("Trusted HTTPS runtime origin", text: $endpoint).textInputAutocapitalization(.never).autocorrectionDisabled() }
            SecureField("Access key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Save access on device") { let secret = key, selected = vaultProvider, origin = endpoint; key = ""; operation = true; Task { await state.saveKey(secret, provider: selected, endpoint: selected == .local ? origin : nil); operation = false } }.disabled(!ready || state.activeCount > 0 || key.isEmpty)
            Button("Remove access", role: .destructive) { confirmRemoveKey = true }.disabled(!ready || state.activeCount > 0)
            Text("Stored in Keychain, never included in model prompts.").font(.footnote).foregroundStyle(.secondary)
        }.onDisappear { key = "" }
    }
    private var telegramSheet: some View {
        NavigationStack { ScrollView { VStack(spacing: 20) {
            Image(systemName: "paperplane.fill").font(.system(size: 44)).foregroundStyle(.blue)
            Text("Kelvin in Telegram").font(.title2.weight(.semibold))
            Text("Use your assistant wherever you are.").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                Text("Official Kelvin").font(.headline)
                Text("Link your Kelvin account using a one-time invitation.").font(.subheadline).foregroundStyle(.secondary)
                Button("Connect official Kelvin") { telegramBusy = true; Task { await state.officialTelegram("pair"); telegramBusy = false } }.kelvinGlass(prominent:true).disabled(telegramBusy)
                if let url = state.officialTelegramURL { Button("Open Telegram") { openURL(url) }.kelvinGlass() }
                HStack { Button("Check connection") { telegramBusy = true; Task { await state.officialTelegram("check"); telegramBusy = false } }.kelvinGlass(); Button("Unlink",role:.destructive) { telegramBusy = true; Task { await state.officialTelegram("unlink"); telegramBusy = false } }.kelvinGlass() }.disabled(telegramBusy)
                Text(state.officialTelegramStatus).font(.footnote).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).kelvinCard()
            KelvinPrimaryButton(title: "Open BotFather") { if let url = URL(string: "https://t.me/BotFather") { openURL(url) } }
            VStack(alignment: .leading, spacing: 12) {
                Text("Your personal bot").font(.headline)
                Text("Create a bot in BotFather, then enter its access here. Only your paired private chat can receive replies. No Vault or personal memory is attached.").font(.subheadline).foregroundStyle(.secondary)
                SecureField("Bot access",text:$telegramToken).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                KelvinPrimaryButton(title: "Connect my bot") { let token = telegramToken; telegramToken = ""; telegramBusy = true; Task { await state.connectPersonalTelegram(token); telegramBusy = false } }.disabled(telegramBusy || state.telegramRunning || !TelegramBotClient.validToken(telegramToken))
                if let url = state.telegramPairURL { Button("Open my bot and start") { openURL(url) }.kelvinGlass(prominent:true) }
                if state.telegramPaired || state.telegramPairURL != nil { Button(LocalizedStringKey(state.telegramRunning ? "Pause bot" : state.telegramPaired ? "Start receiving messages" : "Confirm pairing")) { if state.telegramRunning { state.pauseTelegram() } else { state.startTelegram() } }.kelvinGlass(); Button("Disconnect",role:.destructive) { Task { await state.disconnectPersonalTelegram() } }.kelvinGlass() }
                if telegramBusy { ProgressView() }
                Text(state.telegramStatus).font(.footnote).foregroundStyle(.secondary)
                Text("Telegram is an external messaging service. This device replies only while Kelvin is open, not 24/7 in the background. Never share passwords or documents with the bot.").font(.footnote).foregroundStyle(.secondary)
            }.kelvinCard().privacySensitive()
        }.padding(24) }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { telegramToken = ""; showTelegram = false } } } }
    }

    private var memoryView: some View {
        List {
            learningSettings
            Section {
                TextField("Search memory", text: $memorySearch)
                Button { clearMemoryDraft(); editor = true } label: { Label("Add memory", systemImage: "plus") }.disabled(!ready || !canChangeContext)
            }
            memoryRecordSections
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
                .onChange(of:learningEnabled) { _, enabled in if !enabled { state.cancelSemanticLearning() } }
            Toggle("Semantic learning on this device",isOn:$semanticEnabled)
                .disabled(!canChangeContext || !ready || !learningEnabled || !state.localModelInstalled)
                .onChange(of:semanticEnabled) { _, enabled in if !enabled { state.cancelSemanticLearning() } }
            Text("Optional. Requires your installed local model; no cloud fallback. It only classifies literal user statements for review, and skips when the device is busy.").font(.footnote).foregroundStyle(.secondary)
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
                Label(LocalizedStringKey(record.shareWithModels ? "Provider sharing allowed" : "Local only"), systemImage: record.shareWithModels ? "arrow.up.right" : "lock").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var memoryEditor: some View {
        NavigationStack {
            Form {
                Section("Memory") { TextField("What should Kelvin remember?", text: $memoryDraft, axis: .vertical).lineLimit(4...12) }
                Section("Privacy") { Toggle("Allow relevant memory to be sent to models", isOn: $share); Text(LocalizedStringKey(share ? "The selected provider may receive this memory when relevant." : "This memory stays local unless you explicitly allow sharing.")).font(.footnote).foregroundStyle(.secondary) }
                if let record = editing {
                    if !record.confirmed, let previousID = record.learningBaseID, let previous = state.memories.first(where: { $0.id == previousID }) {
                        Section("Review correction") { Text("Current confirmed value").font(.caption).foregroundStyle(.secondary); Text(previous.text); Text("Confirming replaces the current value and preserves its revision history.").font(.footnote).foregroundStyle(.secondary) }
                    }
                    Section("Details") { LabeledContent("Category") { Text(LocalizedStringKey(record.category.rawValue)) }; LabeledContent("Source", value: record.learningKey == nil ? record.source : "Learned from your message"); LabeledContent("Confirmed") { Text(LocalizedStringKey(record.confirmed ? "Yes" : "No")) }; Text(record.updatedAt, style: .date) }
                    if !record.revisions.isEmpty { Section("Revision history") { ForEach(Array(record.revisions.enumerated()), id: \.offset) { entry in VStack(alignment: .leading) { Text(entry.element.text); Text(entry.element.date, style: .date).font(.caption).foregroundStyle(.secondary) } } } }
                } else { Section("Category") { Picker("Memory category", selection: $memoryCategory) { ForEach(MemoryCategory.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) } } } }
            }.navigationTitle(editing == nil ? "Add memory" : "Edit memory").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editor = false } }; ToolbarItem(placement: .confirmationAction) { Button(LocalizedStringKey(editing?.confirmed == false ? "Confirm" : "Save"), action: saveMemory).disabled(!ready || !canChangeContext || memoryDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) } }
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
        ScrollView { VStack(alignment: .leading, spacing: 20) {
            KelvinPageTitle(title: "Your Kelvin", subtitle: "Personal Intelligence")
            HStack(spacing: 16) { KelvinPresence(animated: false).frame(width: 70); VStack(alignment: .leading, spacing: 6) { KelvinWordmark(width: 116); Text(workspaceName).font(.subheadline).foregroundStyle(.secondary) }; Spacer() }.kelvinCard()
            KelvinRow(title: "Spyder ID", subtitle: "Continue with Spyder ID", symbol: "fingerprint") { showSpyderIdentity = true }
                .sheet(isPresented: $showSpyderIdentity) { NavigationStack { SpyderPersonalIdentityView().navigationTitle("Spyder ID").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showSpyderIdentity = false } } } } }
            NavigationLink { PersonalStorageView(role: .kelvin, domain: .vault, vaultExporter: { try await state.exportSpyderVaultEntries() }) } label: { Label("Shared Vault · test", systemImage: "lock.shield") }
            NavigationLink { PersonalStorageView(role: .kelvin, domain: .memory, exporter: { try await state.exportSpyderMemory() }, importer: { data in try await state.importSpyderMemory(data) }, validateReplacement: { previous, next in try PersonalMemoryBundle.validateReplacement(previous: previous, next: next) }) } label: { Label("Spyder Memory Backup · test", systemImage: "externaldrive") }
            KelvinRow(title: "What Kelvin knows", subtitle: "Memory and personal context", symbol: "brain") { setPage(.memory) }
            KelvinRow(title: "Voice & personality", subtitle: "Make Kelvin sound like you want", symbol: "waveform") { showPersonality = true }
            KelvinRow(title: "Workspaces", subtitle: "Keep your worlds separate", symbol: "square.stack") { setPage(.workspaces) }
            VStack(alignment: .leading, spacing: 16) {
                Label("Privacy", systemImage: "shield.lefthalf.filled").font(.headline)
                Toggle("Learn from my messages", isOn: $learningEnabled)
                    .onChange(of:learningEnabled) { _, enabled in if !enabled { state.cancelSemanticLearning() } }
                Text("Review memories before sharing them with a connected model. Vault data stays on this device.").font(.footnote).foregroundStyle(.secondary)
            }.kelvinCard()
            HStack { Label("Appearance", systemImage: "circle.lefthalf.filled"); Spacer(); Picker("Theme", selection: $appearance) { ForEach(KelvinAppearance.allCases, id: \.rawValue) { Text(LocalizedStringKey($0.rawValue)).tag($0.rawValue) } }.labelsHidden() }.kelvinCard()
            if let openChatSettings { KelvinRow(title: "Settings", subtitle: "All app settings", symbol: "gearshape") { openChatSettings() } }
            KelvinNativeIconSettings().kelvinCard()
            KelvinRow(title: "About Kelvin", subtitle: "Private Personal Intelligence", symbol: "info.circle") { showAbout = true }
        }.padding(20).frame(maxWidth: 650).frame(maxWidth: .infinity) }
    }


}
