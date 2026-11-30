import SwiftUI
import UniformTypeIdentifiers

private enum KelvinPage: String, CaseIterable, Identifiable {
    case home = "Home", conversations = "Conversations", chat = "Conversation", activity = "Activity", workspaces = "Workspaces", connections = "Connections", memory = "Memory", vault = "Vault", personal = "Personal"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: return "house"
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
    @AppStorage("kelvin.ui.appearance") private var appearance = KelvinAppearance.system.rawValue
    @AppStorage("kelvin.ui.introductionSeen") private var introductionSeen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var page: KelvinPage = .home
    @State private var drawer = false
    @State private var started = false
    @State private var operation = false
    @State private var showIntro = false
    @State private var provider: Provider = .gemini
    @State private var model = ""
    @State private var key = ""
    @State private var vaultProvider: Provider = .gemini
    @State private var configs: [UUID: ModelConfig] = [:]
    @State private var prompt = ""
    @State private var name = ""
    @State private var search = ""
    @State private var memorySearch = ""
    @State private var memoryDraft = ""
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
    @State private var featureInfo: String?
    @State private var showFeatureInfo = false
    @State private var chatOutcome: FormaExpression = .idle
    @FocusState private var composerFocused: Bool

    private var workspaceName: String { state.workspaces.first { $0.id == state.workspace }?.name ?? "Workspace" }
    private var currentChat: Conversation? { state.conversations.first { $0.id == state.conversation } }
    private var canChangeContext: Bool { started && !state.busy && !operation }
    private var ready: Bool { started && state.workspace != nil && !operation }
    private var modelID: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validModel: Bool {
        modelID.range(of: "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$", options: .regularExpression) != nil && (provider != .gemini || !modelID.contains(":"))
    }
    private var canSend: Bool { ready && !state.busy && validModel && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var expression: FormaExpression { state.busy ? .thinking : chatOutcome }
    private var visibleChats: [Conversation] {
        state.conversations.reversed().filter { c in
            search.isEmpty || displayTitle(c).localizedCaseInsensitiveContains(search) || c.messages.contains { $0.text.localizedCaseInsensitiveContains(search) }
        }
    }
    private func displayTitle(_ chat: Conversation) -> String {
        if chat.title != "Conversation" { return chat.title }
        return chat.messages.first(where: { $0.role == .user }).map { String($0.text.prefix(80)) } ?? "New conversation"
    }
    private func setPage(_ target: KelvinPage) {
        composerFocused = false
        if page == .vault && target != .vault { key = "" }
        if target == .vault && page != .vault { vaultProvider = provider }
        if target == .home && page != .home { prompt = ""; chatOutcome = .idle; if !state.busy { state.conversation = nil } }
        page = target
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { drawer = false }
    }
    private func closeDrawer() { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { drawer = false } }
    private func newConversation() {
        guard canChangeContext else { return }
        state.conversation = nil; prompt = ""; chatOutcome = .idle; state.status = ""
        operation = true
        Task { await state.newChat(); if state.conversation != nil { setPage(.chat) }; operation = false }
    }
    private func openConversation(_ c: Conversation) {
        guard (canChangeContext || (state.busy && c.id == state.conversation)), c.workspaceID == state.workspace else { return }
        if state.conversation != c.id { prompt = "" }
        state.conversation = c.id; chatOutcome = .idle; setPage(.chat)
    }
    private func rememberConfig() {
        if let w = state.workspace { configs[w] = ModelConfig(provider: provider, model: model) }
    }
    private func restoreConfig() {
        let config = state.workspace.flatMap { configs[$0] }
        provider = config?.provider ?? .gemini; model = config?.model ?? ""
        vaultProvider = provider; key = ""; prompt = ""; search = ""; memorySearch = ""; chatOutcome = .idle
    }
    private func changeWorkspace(_ id: UUID) {
        guard canChangeContext else { return }
        if id == state.workspace { setPage(.home); return }
        rememberConfig(); operation = true; state.status = ""
        Task { await state.select(id); restoreConfig(); state.conversation = nil; operation = false; setPage(.home) }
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
    private func send() {
        guard canSend else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = ModelConfig(provider: provider, model: modelID)
        let needsConversation = page == .home || state.conversation == nil
        guard text.utf8.count <= 24_000 else { state.status = "Message exceeds the current provider input limit."; return }
        operation = true; state.status = ""; chatOutcome = .idle; composerFocused = false
        Task {
            if needsConversation { state.conversation = nil; await state.newChat() }
            if state.conversation != nil {
                state.send(text, config: config)
                if state.busy { prompt = ""; setPage(.chat) }
            }
            operation = false
        }
    }
    private func info(_ message: String) { featureInfo = message; showFeatureInfo = true }

    var body: some View {
        GeometryReader { geo in
            let regular = horizontalSizeClass == .regular && geo.size.width >= 700
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    if regular { sidebar(permanent: true).frame(width: 285); Divider() }
                    VStack(spacing: 0) {
                        header(regular: regular)
                        if state.busy && page != .chat { activeRequestBar }
                        if !state.status.isEmpty && !state.busy && page != .chat { statusBar }
                        if !started { Spacer(); ProgressView("Opening Kelvin…"); Spacer() }
                        else { pageBody.frame(maxWidth: .infinity, maxHeight: .infinity) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(KelvinDesign.background)
                }
                .accessibilityHidden(drawer && !regular)
                .disabled(drawer && !regular)
                if drawer && !regular {
                    Color.black.opacity(0.38).ignoresSafeArea().onTapGesture { closeDrawer() }.accessibilityHidden(true)
                    sidebar(permanent: false).frame(width: min(320, geo.size.width * 0.86))
                        .background(KelvinDesign.background).shadow(color: .black.opacity(0.12), radius: 18, x: 8)
                        .transition(.move(edge: .leading))
                }
            }.background(KelvinDesign.background)
        }
        .preferredColorScheme(KelvinAppearance(rawValue: appearance)?.scheme)
        .task {
            guard !started else { return }
            await state.start(); state.conversation = nil; started = true
            if !introductionSeen { showIntro = true }
        }
        .onChange(of: state.busy) { old, new in
            if old && !new {
                chatOutcome = state.status == "Completed" ? .success : state.status.localizedCaseInsensitiveContains("cancel") ? .idle : .error
            }
        }
        .onChange(of: vaultProvider) { _, _ in key = "" }
        .task(id: chatOutcome) {
            if chatOutcome == .success { try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled && chatOutcome == .success { chatOutcome = .idle } }
        }
        .sheet(isPresented: $showIntro, onDismiss: { introductionSeen = true }) { introduction }
        .sheet(isPresented: $editor, onDismiss: clearMemoryDraft) { memoryEditor }
        .confirmationDialog("Export memory and conversations?", isPresented: $confirmExport, titleVisibility: .visible) {
            Button("Export unencrypted JSON") { exportArchive() }
        } message: { Text("The archive is not encrypted and excludes Vault credentials. Save it privately.") }
        .confirmationDialog("Delete this memory?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete memory", role: .destructive) { deleteSelectedMemory() }
        } message: { Text("This removes the record from the current local workspace.") }
        .confirmationDialog("Remove this provider credential?", isPresented: $confirmRemoveKey, titleVisibility: .visible) {
            Button("Remove key", role: .destructive) { state.removeKey(vaultProvider); key = "" }
        }
        .alert("Not available in this build", isPresented: $showFeatureInfo) { Button("OK", role: .cancel) {} } message: { Text(featureInfo ?? "") }
        .fileExporter(isPresented: $exporting, document: doc, contentType: .json, defaultFilename: "memory.kelvin.json") { result in
            doc = ArchiveDocument(data: Data()); if case .failure(let error) = result { state.status = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .data]) { importArchive($0) }
    }

    private func header(regular: Bool) -> some View {
        HStack(spacing: 10) {
            if !regular { KelvinIconButton(symbol: "line.3.horizontal.decrease", label: "Open navigation") { composerFocused = false; withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { drawer = true } } }
            else { KelvinPresence(animated: false).frame(width: 34) }
            Spacer(minLength: 0)
            if page == .home || page == .chat { KelvinWordmark() }
            else { Text(page.rawValue).font(.headline).lineLimit(2).accessibilityAddTraits(.isHeader) }
            Spacer(minLength: 0)
            KelvinIconButton(symbol: "square.and.pencil", label: "New conversation", action: newConversation).disabled(!canChangeContext)
        }.padding(.horizontal, 12).padding(.vertical, 3)
    }
    private var activeRequestBar: some View {
        HStack { ProgressView(); Text(state.status).font(.footnote); Spacer(); Button("Stop", role: .destructive) { state.stop() }.font(.footnote.bold()).disabled(state.status == "Cancellation requested") }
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
        case .chat: conversationView
        case .conversations: conversationsView
        case .activity: activityView
        case .workspaces: workspacesView
        case .connections: connectionsView
        case .memory: memoryView
        case .vault: vaultView
        case .personal: personalView
        }
    }

    private func sidebar(permanent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { KelvinWordmark(); Spacer(); if !permanent { KelvinIconButton(symbol: "xmark", label: "Close navigation", action: closeDrawer) } }
                .padding(.horizontal, 12).padding(.bottom, 10)
            Button { setPage(.workspaces) } label: {
                HStack { Image(systemName: "square.stack"); VStack(alignment: .leading) { Text(workspaceName).font(.headline).lineLimit(2); Text("Current workspace").font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "chevron.up.chevron.down").font(.caption) }
                    .padding(12).frame(minHeight: 52).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(.plain).disabled(operation).padding(.horizontal, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    navRow(.home)
                    Button(action: newConversation) { navLabel("New conversation", icon: "square.and.pencil") }.buttonStyle(.plain).disabled(!canChangeContext)
                    TextField("Search conversations", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal, 10).padding(.vertical, 5)
                    groupLabel("RECENT")
                    ForEach(Array(visibleChats.prefix(7))) { c in
                        Button { openConversation(c) } label: { navLabel(displayTitle(c), icon: "bubble.left") }.buttonStyle(.plain).disabled(!canChangeContext && !(state.busy && c.id == state.conversation))
                    }
                    if visibleChats.isEmpty { Text("No conversations").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12) }
                    navRow(.conversations)
                    groupLabel("INTELLIGENCE")
                    navRow(.activity)
                    groupLabel("YOUR CONTROL")
                    ForEach([KelvinPage.memory, .vault, .connections, .workspaces]) { navRow($0) }
                    Text("Discover, Browser, Infrastructure and Voice require additional engine capabilities.").font(.caption2).foregroundStyle(.secondary).padding(12)
                }.padding(.top, 10)
            }.scrollDismissesKeyboard(.interactively)
            Divider(); navRow(.personal).padding(.top, 5)
        }.padding(.vertical, 12).padding(.horizontal, 6).background(KelvinDesign.background)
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
                    KelvinPresence(expression: expression).frame(maxWidth: 205)
                    Text(greeting).font(.system(.largeTitle, design: .default, weight: .medium)).tracking(-0.9).multilineTextAlignment(.center)
                    Text("What shall we do today?").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if state.workspace == nil { Text("Local workspace unavailable. Review the status above.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    else if !validModel { Button("Connect a model") { setPage(.connections) }.disabled(operation).font(.subheadline.weight(.medium)).padding(.top, 12) }
                    else { Text("\(workspaceName) · \(providerTitle(provider))").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 8) }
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
        VStack(alignment: .leading, spacing: 5) {
            TextField("Message Kelvin…", text: $prompt, axis: .vertical)
                .font(.body).lineLimit(1...5).focused($composerFocused).padding(.horizontal, 8).padding(.top, 9)
                .disabled(!ready || state.busy)
            HStack(spacing: 5) {
                KelvinIconButton(symbol: "plus", label: "Attachments availability") { info("Photo and file attachments are not supported by the current text-only model interface.") }
                Button { setPage(.workspaces) } label: { Label(workspaceName, systemImage: "chevron.down").font(.caption).foregroundStyle(.secondary).lineLimit(1) }.buttonStyle(.plain).disabled(!canChangeContext)
                Spacer(minLength: 0)
                KelvinIconButton(symbol: "waveform", label: "Voice availability") { info("Live voice is not connected to the current engine. You can use the system keyboard’s dictation when available.") }
                if state.busy { KelvinIconButton(symbol: "stop.fill", label: "Stop request", prominent: true) { state.stop() }.disabled(state.status == "Cancellation requested") }
                else { KelvinIconButton(symbol: "arrow.up", label: "Send to selected provider", prominent: true, action: send).disabled(!canSend).opacity(canSend ? 1 : 0.4) }
            }
        }.padding(9).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius))
            .padding(.horizontal, 12).padding(.vertical, 8)
    }
    private var conversationView: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        Text(workspaceName).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        if currentChat?.messages.isEmpty == true && !state.busy {
                            VStack(spacing: 12) { KelvinPresence().frame(width: 125); Text("New conversation").font(.title2.weight(.medium)); Text("Start with a message.").font(.subheadline).foregroundStyle(.secondary) }.frame(maxWidth: .infinity).padding(.vertical, 35)
                        }
                        ForEach(currentChat?.messages ?? []) { message in
                            KelvinMessageView(message: message).id(message.id)
                        }
                        if state.busy {
                            HStack(spacing: 12) { KelvinPresence(expression: .thinking).frame(width: 38); Text(state.status).font(.subheadline).foregroundStyle(.secondary); Spacer(); ProgressView() }
                        } else if !state.status.isEmpty {
                            Text(state.status).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }.frame(maxWidth: 720).padding(20).frame(maxWidth: .infinity)
                }.scrollDismissesKeyboard(.interactively)
                    .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                    .onChange(of: currentChat?.messages.count) { _, _ in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                    .onChange(of: state.busy) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
            composer
        }
    }
    private var conversationsView: some View {
        List {
            Section {
                TextField("Search conversations", text: $search)
                Button(action: newConversation) { Label("New conversation", systemImage: "square.and.pencil") }.disabled(!canChangeContext)
            }
            Section("History · \(workspaceName)") {
                ForEach(visibleChats) { c in
                    Button { openConversation(c) } label: {
                        VStack(alignment: .leading, spacing: 5) { Text(displayTitle(c)).font(.body).lineLimit(2); Text("\(c.messages.count) messages").font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).disabled(!canChangeContext && !(state.busy && c.id == state.conversation))
                }
                if visibleChats.isEmpty { Text("No matching conversations").foregroundStyle(.secondary) }
            }
        }.listStyle(.insetGrouped)
    }
    private var workspacesView: some View {
        List {
            Section("Independent contexts") {
                ForEach(state.workspaces) { w in
                    Button { changeWorkspace(w.id) } label: { HStack { Image(systemName: "square.stack"); Text(w.name); Spacer(); if state.workspace == w.id { Image(systemName: "checkmark") } } }.buttonStyle(.plain).disabled(!canChangeContext)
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
            Section("Current request") {
                HStack { KelvinPresence(expression: expression).frame(width: 48); VStack(alignment: .leading) { Text(state.busy ? "Model request" : "No active request").font(.headline); Text(state.busy ? state.status : chatOutcome == .error ? "Last request failed" : chatOutcome == .success ? "Last request completed" : "Idle").font(.caption).foregroundStyle(.secondary) }; Spacer() }
                if state.busy { Button("Stop request", role: .destructive) { state.stop() }.disabled(state.status == "Cancellation requested") }
            }
            Section { Text("This build can manage the active text-model request. Agent jobs, scheduling, automations and remote node telemetry are not connected.").font(.footnote).foregroundStyle(.secondary) }
        }.listStyle(.insetGrouped)
    }
    private func providerTitle(_ value: Provider) -> String {
        switch value { case .openAI: return "OpenAI"; case .anthropic: return "Anthropic"; case .gemini: return "Gemini" }
    }
    private var connectionsView: some View {
        List {
            Section("Intelligence freedom") {
                Picker("Provider", selection: Binding(get: { provider }, set: { newValue in if newValue != provider { provider = newValue; model = "" } })) { ForEach(Provider.allCases, id: \.self) { Text(providerTitle($0)).tag($0) } }.disabled(!canChangeContext)
                TextField("Exact provider model ID", text: $model).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!canChangeContext)
                if !modelID.isEmpty && !validModel { Text("Enter a valid exact provider model ID.").font(.footnote).foregroundStyle(.secondary) }
                Button { vaultProvider = provider; setPage(.vault) } label: { Label("Manage API key", systemImage: "lock.shield") }.disabled(!canChangeContext)
            }
            Section("Data sharing") {
                Text("When you send a message, the selected provider receives recent conversation messages and relevant memories you explicitly allowed to be shared. Provider API credentials are used for authentication. Do not include secrets in messages or memory.").font(.footnote).foregroundStyle(.secondary)
                Text("Model selection is kept in memory per workspace for this app session. Connection health is not verified until a real request succeeds.").font(.footnote).foregroundStyle(.secondary)
            }
        }.listStyle(.insetGrouped)
    }
    private var vaultView: some View {
        List {
            Section {
                HStack(spacing: 14) { Image(systemName: "lock.shield").font(.largeTitle); VStack(alignment: .leading, spacing: 5) { Text("Your credentials").font(.headline); Text("Stored locally using Keychain").font(.caption).foregroundStyle(.secondary) } }
            }
            Section("\(workspaceName) · \(providerTitle(vaultProvider))") {
                Picker("Provider", selection: $vaultProvider) { ForEach(Provider.allCases, id: \.self) { Text(providerTitle($0)).tag($0) } }.disabled(!canChangeContext)
                SecureField("API key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!canChangeContext)
                Button("Save key on device") { state.saveKey(key, provider: vaultProvider); key = "" }.disabled(!ready || !canChangeContext || key.isEmpty)
                Button("Remove key", role: .destructive) { confirmRemoveKey = true }.disabled(!ready || !canChangeContext)
            }
            Section { Text("Existing keys are never revealed here. Additional password storage, biometric controls and access history are not implemented in the current engine.").font(.footnote).foregroundStyle(.secondary) }
        }.listStyle(.insetGrouped)
    }
    private var memoryView: some View {
        List {
            Section {
                TextField("Search memory", text: $memorySearch)
                Button { clearMemoryDraft(); editor = true } label: { Label("Add memory", systemImage: "plus") }.disabled(!ready || !canChangeContext)
            }
            ForEach(MemoryCategory.allCases, id: \.self) { category in
                let records = state.memories.filter { $0.category == category && (memorySearch.isEmpty || $0.text.localizedCaseInsensitiveContains(memorySearch)) }
                if !records.isEmpty {
                    Section(category.rawValue.capitalized) {
                        ForEach(records) { record in
                            Button { editing = record; memoryDraft = record.text; share = record.shareWithModels; editor = true } label: {
                                VStack(alignment: .leading, spacing: 7) { Text(record.text).lineLimit(4); Label(record.shareWithModels ? "Provider sharing allowed" : "Local only", systemImage: record.shareWithModels ? "arrow.up.right" : "lock").font(.caption).foregroundStyle(.secondary) }
                            }.buttonStyle(.plain).disabled(!canChangeContext)
                                .swipeActions(allowsFullSwipe: false) { Button(role: .destructive) { deleting = record; confirmDelete = true } label: { Label("Delete", systemImage: "trash") }.disabled(!canChangeContext) }
                                .contextMenu { Button("Delete memory", role: .destructive) { deleting = record; confirmDelete = true }.disabled(!canChangeContext) }
                        }
                    }
                }
            }
            if state.memories.isEmpty { Section { Text("No memories yet.").foregroundStyle(.secondary) } }
            Section("Data ownership") {
                Button("Export memory and conversations") { confirmExport = true }.disabled(!ready || !canChangeContext)
                Button("Import archive") { importing = true }.disabled(!canChangeContext)
                Text("Import creates a separate workspace. Imported memories default to local-only sharing.").font(.footnote).foregroundStyle(.secondary)
            }
        }.listStyle(.insetGrouped)
    }
    private var memoryEditor: some View {
        NavigationStack {
            Form {
                Section("Memory") { TextField("What should Kelvin remember?", text: $memoryDraft, axis: .vertical).lineLimit(4...12) }
                Section("Privacy") { Toggle("Allow relevant memory to be sent to models", isOn: $share); Text(share ? "The selected provider may receive this memory when relevant." : "This memory stays local unless you explicitly allow sharing.").font(.footnote).foregroundStyle(.secondary) }
                if let record = editing {
                    Section("Details") { LabeledContent("Category", value: record.category.rawValue); LabeledContent("Source", value: record.source); LabeledContent("Confirmed", value: record.confirmed ? "Yes" : "No"); Text(record.updatedAt, style: .date) }
                    if !record.revisions.isEmpty { Section("Revision history") { ForEach(Array(record.revisions.enumerated()), id: \.offset) { entry in VStack(alignment: .leading) { Text(entry.element.text); Text(entry.element.date, style: .date).font(.caption).foregroundStyle(.secondary) } } } }
                } else { Section { Text("New records use the current engine’s Preferences category.").font(.footnote).foregroundStyle(.secondary) } }
            }.navigationTitle(editing == nil ? "Add memory" : "Edit memory").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editor = false } }; ToolbarItem(placement: .confirmationAction) { Button("Save", action: saveMemory).disabled(!ready || !canChangeContext || memoryDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) } }
        }.preferredColorScheme(KelvinAppearance(rawValue: appearance)?.scheme)
    }
    private func clearMemoryDraft() { editing = nil; memoryDraft = ""; share = false }
    private func saveMemory() {
        guard canChangeContext, ready else { return }
        let text = memoryDraft, allowed = share, record = editing
        guard record == nil || record?.workspaceID == state.workspace else { return }
        operation = true; state.status = ""; editor = false
        Task { if let record { await state.editMemory(record, text: text, share: allowed) } else { await state.addMemory(text, share: allowed) }; operation = false }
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
            Section("Your control") { Button("Memory") { setPage(.memory) }; Button("Vault") { setPage(.vault) }; Button("Connections") { setPage(.connections) }; Button("About Kelvin") { showIntro = true } }
        }.listStyle(.insetGrouped)
    }
    private var introduction: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    KelvinPresence().frame(width: 145).frame(maxWidth: .infinity)
                    KelvinWordmark().frame(maxWidth: .infinity)
                    Text("Your intelligence. Your control.").font(.largeTitle.weight(.medium)).tracking(-0.8)
                    Text("Choose a model and use Kelvin in a local workspace. The current build supports text conversations and personal memory.").foregroundStyle(.secondary)
                    introRow("Intelligence freedom", "Choose OpenAI, Anthropic or Gemini and enter an exact model ID.", "link")
                    introRow("Memory sovereignty", "Review, edit, delete and export your local memory.", "books.vertical")
                    introRow("Privacy", "Credentials are stored locally in Keychain and used for provider authentication. Sent messages and permitted relevant memories go to the chosen provider.", "lock.shield")
                    introRow("Infrastructure", "This build runs on your iPhone or iPad and calls the selected provider directly. Remote nodes are not connected.", "iphone")
                    KelvinPrimaryButton(title: "Choose a model") { introductionSeen = true; showIntro = false; setPage(.connections) }
                    Button("Continue without setup") { introductionSeen = true; showIntro = false }.frame(maxWidth: .infinity, minHeight: 44)
                }.padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { introductionSeen = true; showIntro = false } } }
        }.preferredColorScheme(KelvinAppearance(rawValue: appearance)?.scheme)
    }
    private func introRow(_ title: String, _ detail: String, _ symbol: String) -> some View {
        HStack(alignment: .top, spacing: 12) { Image(systemName: symbol).frame(width: 26); VStack(alignment: .leading, spacing: 5) { Text(title).font(.headline); Text(detail).font(.subheadline).foregroundStyle(.secondary) } }
    }
}
