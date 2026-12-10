import SwiftUI
import UIKit
import NativeComposerKit
import KelvinRichResponses
import UniformTypeIdentifiers

@MainActor struct KelvinInterfaceHost: View {
    private enum Page: Hashable { case chat, vault, you }
    @StateObject private var state: AppState
    @ObservedObject var identity: KelvinIdentity
    @Environment(\.scenePhase) private var scenePhase
    init(session: KelvinSession, identity: KelvinIdentity) { _state = StateObject(wrappedValue: AppState(session: session)); self.identity = identity }
    @State private var page: Page = .chat
    @State private var menu = false
    @State private var focused = false
    @State private var keyboard = false
    @State private var storage = false
    @State private var launch = true
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @AppStorage("kelvin.ui.appearance") private var appearance = "System"
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    var body: some View {
        NavigationOverlay(isPresented: $menu) {
            TabView(selection: $page) {
                NavigationStack { KelvinSimpleChat(state: state, focused: $focused, keyboardChanged: { keyboard = $0 }).navigationTitle("Kelvin").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .topBarLeading) { menuButton }; ToolbarItem(placement: .topBarTrailing) { Button { focused = false; state.newChat() } label: { Image(systemName: "square.and.pencil") }.disabled(state.busy) } } }
                    .toolbar(keyboard || focused ? .hidden : .visible, for: .tabBar).tabItem { Label("Kelvin", systemImage: "waveform") }.tag(Page.chat)
                NavigationStack {
                    KelvinVaultChat(state: state, focused: $focused, keyboardVisibilityChanged: { keyboard = $0 }).id(state.workspace)
                        .navigationTitle("Vault").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .topBarLeading) { menuButton }; ToolbarItem(placement: .topBarTrailing) { Button { focused = false; storage = true } label: { Image(systemName: "key.horizontal") }.disabled(state.workspace == nil || state.busy) } }
                        .navigationDestination(isPresented: $storage) { ScrollView { if let w = state.workspace { VaultItemSections(state: state, workspace: w).padding(20) } }.navigationTitle("Private Vault").toolbar(.hidden, for: .tabBar).privacySensitive() }
                }.toolbar(keyboard || focused ? .hidden : .visible, for: .tabBar).tabItem { Label("Vault", systemImage: "lock.shield.fill") }.tag(Page.vault)
                NavigationStack { KelvinSimpleSettings(state: state, identity: identity).navigationTitle("You").toolbar { ToolbarItem(placement: .topBarLeading) { menuButton } } }.tabItem { Label("You", systemImage: "person.crop.circle.fill") }.tag(Page.you)
            }.onChange(of: page) { _, _ in focused = false; keyboard = false; storage = false }
        } menu: {
            VStack(alignment: .leading, spacing: 14) {
                KelvinWordmark().padding(.vertical, 12)
                Button { state.newChat(); page = .chat; menu = false } label: { Label("New chat", systemImage: "square.and.pencil") }.disabled(state.busy)
                Button { page = .vault; menu = false } label: { Label("Vault", systemImage: "lock.shield") }
                Button { page = .you; menu = false } label: { Label("Settings", systemImage: "gearshape") }
                Divider()
                Text("Conversations").font(.headline)
                ScrollView { LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(state.conversations.reversed()) { chat in
                        Button { state.conversation = chat.id; page = .chat; menu = false } label: { HStack { Text(chat.title).lineLimit(2); Spacer(); if chat.id == state.conversation { Image(systemName: "checkmark") } } }.disabled(state.busy).contextMenu { Button("Delete", role: .destructive) { Task { await state.deleteChat(chat.id) } }.disabled(state.busy) }
                    }
                } }
            }.padding(20).buttonStyle(.plain)
        } closedControls: { EmptyView() } openControls: { EmptyView() }
        .tint(KelvinDesign.accent(accent)).preferredColorScheme(appearance == "Dark" ? .dark : appearance == "Light" ? .light : nil)
        .overlay { if launch { KelvinLaunchMark().transition(.opacity) } }
        .task { await state.start(); if !reducedMotion { try? await Task.sleep(for: .milliseconds(700)) }; withAnimation(reducedMotion ? nil : .easeOut(duration: 0.22)) { launch = false } }
        .task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(45)); if Task.isCancelled { break }; if scenePhase == .active { await state.syncCloud(); await state.refreshVaultCloud() } } }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await state.syncCloud(); await state.refreshVaultCloud() } } }
        .onChange(of: state.sessionExpired) { _, expired in if expired { identity.expired() } }
        .alert("Kelvin", isPresented: Binding(get: { !state.status.isEmpty }, set: { if !$0 { state.status = "" } })) { Button("OK") { state.status = "" } } message: { Text(state.status) }
    }
    private var menuButton: some View { Button { focused = false; menu = true } label: { Image(systemName: "line.3.horizontal") }.accessibilityLabel("Menu") }
}

struct KelvinAnswer: View {
    let text: String
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @Environment(\.openURL) private var openURL
    var body: some View {
        KelvinRichResponseView(text, theme: theme) { action in
            switch action {
            case .copyCode(let code): UIPasteboard.general.string = code
            case .openLink(let url): if ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil { openURL(url) }
            default: break
            }
        }
    }
    private var theme: KelvinRichResponseTheme { var t = KelvinRichResponseTheme(); t.foreground = KelvinDesign.foreground; t.link = KelvinDesign.accent(accent); t.codeBackground = KelvinDesign.surface; t.rule = KelvinDesign.line; return t }
}

@MainActor private struct KelvinSimpleChat: View {
    @ObservedObject var state: AppState
    @Binding var focused: Bool
    let keyboardChanged: (Bool) -> Void
    @ObservedObject private var account = PassSIWCAccount.shared
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @AppStorage("kelvin.context.memory") private var useMemory = false
    @AppStorage("kelvin.context.history") private var useHistory = false
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ""
    @State private var attachments: [ComposerAttachment] = []
    @State private var modelIndex = 0
    @State private var connection = false
    @State private var pending: String?
    @State private var notice = ""
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var privateIntent: VaultIntent?
    @StateObject private var secure = SecureVaultFlow()
    @State private var filePicker = false
    private var model: String? { account.status().confirmedModel }
    private var config: ComposerConfiguration {
        var c = ComposerConfiguration(); c.placeholder = KelvinLanguage.text("Message Kelvin", locale: locale); c.accent = KelvinDesign.accent(accent); c.sendForeground = KelvinDesign.accentLabel(accent); c.useLiquidGlass = true; c.showCamera = false; c.showPhotos = true; c.photoTitle = KelvinLanguage.text("Protected photo", locale: locale); c.hasProtectedAttachment = !secure.fields.isEmpty; c.showFiles = false; c.showPlugins = false; c.showPassword = true; c.passwordTitle = KelvinLanguage.text("Password", locale: locale); c.showMicrophone = false; c.showModel = false; c.clearOnSend = false; c.inputLocked = state.busy || secure.searching || state.workspace == nil || state.current?.localOnly == true; c.sendTitle = KelvinLanguage.text("Send", locale: locale); c.stopTitle = KelvinLanguage.text("Stop", locale: locale); return c
    }
    var body: some View {
        NativeComposerHost(focused: focused, keyboardVisibilityChanged: keyboardChanged) {
            ScrollViewReader { proxy in
                ScrollView { LazyVStack(alignment: .leading, spacing: 18) {
                    if state.workspace == nil { Text(state.cloudStatus).foregroundStyle(.secondary); Button("Retry sync") { Task { await state.syncCloud() } }.disabled(state.busy) }
                    if state.messages.isEmpty && pending == nil { Text("How can I help?").font(.largeTitle.weight(.semibold)).padding(.vertical, 16) }
                    if model == nil || connection { KelvinDirectSIWCCard(workspace: state.workspace, selectedModel: model.map { "direct/" + $0 }, enabled: !state.busy, select: { _ in connection = false }, autoSelect: true) }
                    else { Button { focused = false; connection = true } label: { HStack { Image("PassChatGPTMark").resizable().scaledToFit().frame(width: 23, height: 23); Text("ChatGPT"); Spacer(); Text(String((model ?? "").dropFirst(7))).font(.caption); Image(systemName: "chevron.right") }.kelvinCard() }.buttonStyle(.plain).disabled(state.busy) }
                    if state.current?.localOnly == true { Text("This archived private conversation is read-only.").foregroundStyle(.secondary) }
                    ForEach(state.messages) { message in
                        if !message.text.isEmpty { if message.role == .user { bubble(message.text) } else { KelvinAnswer(text: message.text) } }
                        ForEach(message.attachments ?? []) { item in KelvinAttachmentRow(item: item, account: state.session.account.id) }
                    }
                    SecureVaultResults(state: state, flow: secure)
                    if let pending { bubble(pending); HStack { ProgressView(); Text("Waiting for ChatGPT…") }.foregroundStyle(.secondary) }
                    if !notice.isEmpty { Text(notice).font(.caption).textSelection(.enabled); Button("Copy diagnostics") { UIPasteboard.general.string = notice } }
                    Color.clear.frame(height: 1).id("end")
                }.padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity) }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
                .onChange(of: state.messages.count) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: secure.results.count) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: pending) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: state.conversation) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
        } composer: {
            VStack(spacing: 4) {
                SecureVaultAttachmentChip(flow: secure)
                NativeComposer(text: $draft, attachments: $attachments, model: $modelIndex, focused: $focused, models: ["ChatGPT"], configuration: config, isGenerating: job != nil, onSend: { submission in send(submission.text) }, onPassword: { focused = false; secure.capture = true }, onPhotos: { focused = false; secure.openPhoto = true; secure.capture = true }, onStop: { stop() }, canSubmit: { submission in
                    state.workspace != nil && !state.busy && !secure.searching && job == nil && state.current?.localOnly != true && (model != nil || VaultIntent.detect(submission.text) != nil || !secure.fields.isEmpty) && submission.attachments.isEmpty && (!submission.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !secure.fields.isEmpty) && submission.text.utf8.count <= 2500
                }).padding(.vertical, 6)
            }
        } bottomBar: { Button { focused = false; filePicker = true } label: { Label("Attach file", systemImage: "paperclip") }.disabled(state.busy || state.workspace == nil || state.current?.localOnly == true || !secure.fields.isEmpty) }
        .fileImporter(isPresented: $filePicker, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in if case .success(let urls) = result, let url = urls.first { Task { await state.addAttachment(url) } } }
        .sheet(isPresented: $secure.capture) { SecureVaultCapture(flow: secure) }
        .sheet(isPresented: $secure.review) { if let w = state.workspace { SecureVaultReview(state: state, flow: secure, workspace: w, model: model) } }
        .sheet(item: $privateIntent) { intent in if let w = state.workspace { VaultIntentSheet(state: state, workspace: w, intent: intent) } }
        .onChange(of: state.workspace) { _, _ in draft = ""; notice = ""; attachments = []; secure.reset() }
        .onChange(of: state.conversation) { old, new in if old != nil || new == nil { secure.reset() } }
        .onChange(of: scenePhase) { _, phase in if phase == .background { secure.reset() } }
        .onDisappear { focused = false; keyboardChanged(false); stop(); secure.reset() }
    }
    private func bubble(_ text: String) -> some View { HStack { Spacer(minLength: 36); Text(text).textSelection(.enabled).padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20)).contextMenu { Button("Copy message") { UIPasteboard.general.string = text } } } }
    private func stop() { generation = UUID(); job?.cancel(); job = nil; if let pending { draft = pending }; pending = nil }
    private func send(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!text.isEmpty || !secure.fields.isEmpty), job == nil, !state.busy, !secure.searching else { return }
        if !secure.fields.isEmpty { focused = false; secure.prepare(text); draft = ""; return }
        if let intent = VaultIntent.detect(text) { focused = false; draft = ""; if intent == .browse { secure.search(text, state: state, model: model) } else if intent == .savePassword || intent == .saveAccess { secure.capture = true } else { privateIntent = intent }; return }
        guard let model else { return }
        let id = UUID(); generation = id; draft = ""; focused = false; pending = text; notice = ""
        job = Task { @MainActor in
            defer { if generation == id { job = nil; pending = nil } }
            do { try await state.reply(text, model: model, useMemory: useMemory, useHistory: useHistory) }
            catch is CancellationError { }
            catch { if generation == id { notice = error.localizedDescription; draft = text } }
        }
    }
}

@MainActor private struct KelvinSimpleSettings: View {
    @ObservedObject var state: AppState
    @ObservedObject var identity: KelvinIdentity
    @State private var spyderAccountSheet = false
    @State private var conflictDialog = false
    @AppStorage(KelvinLanguage.preferenceKey) private var language = KelvinLanguage.defaultCode
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @AppStorage("kelvin.ui.appearance") private var appearance = "System"
    @AppStorage("kelvin.context.memory") private var useMemory = false
    @AppStorage("kelvin.context.history") private var useHistory = false
    @State private var contextName = ""
    @State private var creating = false
    var body: some View {
        Form {
            Section("Kelvin ID") {
                Text(state.session.account.email ?? state.session.account.provider.capitalized)
                Button { spyderAccountSheet = true } label: { Label("Spyder ID", systemImage: "fingerprint") }.sheet(isPresented: $spyderAccountSheet) { KelvinSpyderSheet(identity: identity, linking: true) }
                Text(state.cloudStatus).font(.caption).foregroundStyle(.secondary)
                Button("Sync now") { Task { await state.syncCloud() } }.disabled(state.busy)
                if state.cloudConflict { Button("Resolve sync conflict") { conflictDialog = true } }
                if !identity.error.isEmpty { Text(identity.error).font(.caption).foregroundStyle(.red) }
                Button("Sign out", role: .destructive) { Task { await state.syncCloud(); await identity.logout() } }.disabled(state.busy || state.vaultCloudBusy || identity.working)
            }
            Section("Secure Vault Cloud") { NavigationLink { KelvinVaultCloudSettings(state: state) } label: { Label("Encrypted Vault", systemImage: "lock.icloud") }; Text(LocalizedStringKey(state.vaultCloudStatus)).font(.caption).foregroundStyle(.secondary) }
            Section("Storage") { Text("Chats, memory and preferences sync with Kelvin Cloud. Save attachments to your private iCloud from their chat cards. Files are never stored by Kelvin Cloud.").font(.caption).foregroundStyle(.secondary) }
            Section("Memory and context") {
                NavigationLink { KelvinMemoryPage(state: state) } label: { Label("Memory", systemImage: "brain") }
                Toggle("Use approved memory in ChatGPT", isOn: $useMemory).disabled(state.busy)
                Toggle("Share recent chat history", isOn: $useHistory).disabled(state.busy)
                Text("Memory is synced to Kelvin Cloud. Only approved memory and recent messages are shared with ChatGPT when enabled. Vault secrets are excluded from memory and ChatGPT.").font(.caption).foregroundStyle(.secondary)
                Picker("Context", selection: Binding(get: { state.workspace }, set: { id in if let id { Task { await state.select(id) } } })) { ForEach(state.workspaces) { w in Text(w.name).tag(Optional(w.id)) } }.disabled(state.busy)
                Button("New context") { creating = true }.disabled(state.busy)
            }
            Section("Connection") { NavigationLink { ScrollView { KelvinDirectSIWCCard(workspace: state.workspace, selectedModel: nil, enabled: !state.busy, select: { _ in }, autoSelect: true).padding(20) }.navigationTitle("ChatGPT") } label: { Label("ChatGPT", systemImage: "link") } }
            Section("Settings") {
                Picker("Language", selection: $language) { Text("Русский").tag("ru"); Text("English").tag("en") }
                Picker("Appearance", selection: $appearance) { ForEach(["System", "Light", "Dark"], id: \.self) { Text(LocalizedStringKey($0)).tag($0) } }
                Picker("Accent color", selection: $accent) { ForEach(KelvinDesign.accents, id: \.0) { item in Text(LocalizedStringKey(item.0)).tag(item.0) } }
            }.disabled(state.busy)
        }.onChange(of: language) { _, _ in if !state.busy { state.scheduleCloudSync() } }
        .onChange(of: appearance) { _, _ in if !state.busy { state.scheduleCloudSync() } }
        .onChange(of: accent) { _, _ in if !state.busy { state.scheduleCloudSync() } }
        .onChange(of: useMemory) { _, _ in if !state.busy { state.scheduleCloudSync() } }
        .onChange(of: useHistory) { _, _ in if !state.busy { state.scheduleCloudSync() } }
        .confirmationDialog("Choose which copy to keep. The other text copy will be replaced.", isPresented: $conflictDialog, titleVisibility: .visible) { Button("Keep cloud copy", role: .destructive) { Task { await state.resolveCloud(useRemote: true) } }; Button("Keep this device's copy", role: .destructive) { Task { await state.resolveCloud(useRemote: false) } }; Button("Cancel", role: .cancel) {} }.alert("New context", isPresented: $creating) { TextField("Name", text: $contextName); Button("Cancel", role: .cancel) { contextName = "" }; Button("Create") { let name = contextName; contextName = ""; Task { await state.addWorkspace(name) } } }
    }
}

@MainActor private struct KelvinMemoryPage: View {
    @ObservedObject var state: AppState
    @State private var editing = false
    @State private var id: UUID?
    @State private var draft = ""
    @State private var share = false
    @State private var error = ""
    @State private var saving = false
    @State private var deleting: MemoryRecord?
    var body: some View {
        List {
            if state.memories.isEmpty { Text("No memories yet.").foregroundStyle(.secondary) }
            ForEach(state.memories) { record in
                Button { id = record.id; draft = record.text; share = record.confirmed && record.shareWithModels; error = ""; editing = true } label: { VStack(alignment: .leading, spacing: 5) { Text(record.text).lineLimit(5); Text(record.confirmed && record.shareWithModels ? LocalizedStringKey("Approved for ChatGPT") : LocalizedStringKey("Not shared with ChatGPT")).font(.caption).foregroundStyle(.secondary) } }.buttonStyle(.plain).disabled(state.busy).swipeActions { Button("Delete", role: .destructive) { deleting = record }.disabled(state.busy) }
            }
        }.navigationTitle("Memory").toolbar { ToolbarItem(placement: .topBarTrailing) { Button { id = nil; draft = ""; share = false; error = ""; editing = true } label: { Image(systemName: "plus") }.disabled(state.workspace == nil || state.busy) } }
        .confirmationDialog("Delete memory?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) { Button("Delete", role: .destructive) { if let record = deleting { Task { await state.deleteMemory(record.id) } }; deleting = nil } }
        .sheet(isPresented: $editing) { NavigationStack { Form { Section("Memory") { TextEditor(text: $draft).frame(minHeight: 140); Toggle("Allow use in ChatGPT", isOn: $share) }; if !error.isEmpty { Text(error).foregroundStyle(.red) } }.navigationTitle("Memory").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = false }.disabled(saving) }; ToolbarItem(placement: .confirmationAction) { Button("Save") { saving = true; Task { defer { saving = false }; do { try await state.saveMemory(id: id, text: draft, share: share); editing = false } catch { self.error = error.localizedDescription } } }.disabled(saving || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) } } }.interactiveDismissDisabled(saving) }
    }
}
