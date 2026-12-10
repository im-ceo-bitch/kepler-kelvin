import SwiftUI
import UIKit
import NativeComposerKit
import KelvinRichResponses
import UniformTypeIdentifiers
import CryptoKit
import PhotosUI
import UserNotifications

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
    @State private var launch = true
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @AppStorage("kelvin.ui.appearance") private var appearance = "System"
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    var body: some View {
        NavigationOverlay(isPresented: $menu) {
            TabView(selection: $page) {
                NavigationStack { KelvinSimpleChat(state: state, focused: $focused, keyboardChanged: { keyboard = $0 }, formaActive: page == .chat && !menu && !launch, openVault: { page = .vault }).navigationTitle("").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .topBarLeading) { menuButton }; ToolbarItem(placement: .topBarTrailing) { Button { focused = false; state.newChat() } label: { Image(systemName: "square.and.pencil") }.accessibilityLabel("New chat").disabled(state.busy) } } }
                    .toolbar(keyboard || focused ? .hidden : .visible, for: .tabBar).tabItem { Label("Kelvin", systemImage: "waveform") }.tag(Page.chat)
                NavigationStack {
                    ScrollView {
                        if let w = state.workspace {
                            VaultItemSections(state: state, workspace: w, onAddCredential: { page = .chat; state.requestSecureComposer() }).id(w).padding(20)
                        } else { ProgressView().padding(20) }
                    }.navigationTitle("Private Vault").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { menuButton } }
                    .privacySensitive()
                }.tabItem { Label("Vault", systemImage: "lock.shield.fill") }.tag(Page.vault)
                NavigationStack { KelvinSimpleSettings(state: state, identity: identity).navigationTitle("You").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .topBarLeading) { menuButton } } }.tabItem { Label("You", systemImage: "person.crop.circle.fill") }.tag(Page.you)
            }.onChange(of: page) { _, _ in focused = false; keyboard = false }
        } menu: {
            VStack(alignment: .leading, spacing: 10) {
                KelvinWordmark().padding(.vertical, 12)
                Button { state.newChat(); page = .chat; menu = false } label: { Label("New chat", systemImage: "square.and.pencil").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle()) }.disabled(state.busy)
                Button { page = .vault; menu = false } label: { Label("Vault", systemImage: "lock.shield").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle()) }
                Button { page = .you; menu = false } label: { Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle()) }
                Divider()
                Text("Conversations").font(.headline)
                ScrollView { LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(state.conversations.reversed()) { chat in
                        Button { state.conversation = chat.id; page = .chat; menu = false } label: { HStack { Text(chat.title).lineLimit(2); Spacer(); if chat.id == state.conversation { Image(systemName: "checkmark").foregroundStyle(KelvinDesign.accent(accent)) } }.padding(.horizontal, 10).frame(minHeight: 48).background(chat.id == state.conversation ? KelvinDesign.surface : Color.clear, in: RoundedRectangle(cornerRadius: 12)).contentShape(Rectangle()) }.disabled(state.busy).contextMenu { Button("Delete", role: .destructive) { Task { await state.deleteChat(chat.id) } }.disabled(state.busy) }
                    }
                } }
            }.padding(20).buttonStyle(.plain)
        } closedControls: { EmptyView() } openControls: { EmptyView() }
        .tint(KelvinDesign.accent(accent)).preferredColorScheme(appearance == "Dark" ? .dark : appearance == "Light" ? .light : nil)
        .overlay { if launch { KelvinLaunchMark().transition(.opacity) } }
        .task { await state.start(); if !reducedMotion { try? await Task.sleep(for: .milliseconds(700)) }; withAnimation(reducedMotion ? nil : .easeOut(duration: 0.22)) { launch = false } }
        .task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(45)); if Task.isCancelled { break }; if scenePhase == .active { await state.syncCloud(); await state.refreshVaultCloud() } } }
        .onChange(of: scenePhase) { _, phase in if phase == .background { state.lockVaultAccess() }; if phase == .active { Task { await state.syncCloud(); await state.refreshVaultCloud() } } }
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
    let formaActive: Bool
    let openVault: () -> Void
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
    @State private var formaSettings = false
    @State private var pending: String?
    @State private var notice = ""
    @State private var recentReply: UUID?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var secretMode = false
    @State private var secretDraft = ""
    @State private var sealedFields: [Data] = []
    @State private var stageKey = SymmetricKey(size: .bits256)
    @State private var photo: PhotosPickerItem?
    @State private var photoPicker = false
    @State private var photoJob: Task<Void, Never>?
    @State private var secureHint = ""
    @State private var handledSecureRequest: UUID?
    private var hasStaged: Bool { !sealedFields.isEmpty }
    @StateObject private var secure = SecureVaultFlow()
    @State private var filePicker = false
    private var model: String? { account.status().confirmedModel }
    private var config: ComposerConfiguration {
        var c = ComposerConfiguration(); c.placeholder = KelvinLanguage.text(secretMode ? "Enter protected value" : hasStaged ? "Describe this password" : "Message Kelvin", locale: locale); c.secureEntry = secretMode; c.privateInput = secretMode; c.inlineAttachmentMenu = true; c.dismissKeyboardOnSend = false; c.accent = KelvinDesign.accent(accent); c.sendForeground = KelvinDesign.accentLabel(accent); c.useLiquidGlass = true; c.showCamera = false; c.showPhotos = true; c.photoTitle = KelvinLanguage.text("Protected photo", locale: locale); c.hasProtectedAttachment = hasStaged; c.useStableChatDock = true; c.showFiles = !hasStaged && !secretMode; c.fileTitle = KelvinLanguage.text("Attach file", locale: locale); c.attachmentTitle = KelvinLanguage.text("Attachments", locale: locale); c.closeTitle = KelvinLanguage.text("Close", locale: locale); c.showPlugins = false; c.showPassword = true; c.passwordTitle = KelvinLanguage.text("Password", locale: locale); c.showMicrophone = false; c.showModel = false; c.clearOnSend = false; c.inputLocked = state.busy || secure.searching || photoJob != nil || state.workspace == nil || state.current?.localOnly == true; c.sendTitle = KelvinLanguage.text("Send", locale: locale); c.stopTitle = KelvinLanguage.text("Stop", locale: locale); return c
    }
    private var headerFormaState: KelvinFormaState {
        if !notice.isEmpty { return .alert }
        if hasStaged && job != nil { return .working }
        if pending != nil || job != nil || state.busy { return .thinking }
        if let last = state.messages.last, recentReply == last.id {
            return KelvinFormaState.answer(tone: last.voiceTone, fresh: true)
        }
        return .idle
    }
    private var formaHeader: some View {
        VStack(spacing: 0) {
            KelvinFormaAvatar(state: headerFormaState, size: 88, active: formaActive && !connection && !formaSettings, interactive: true)
            Button { focused = false; formaSettings = true } label: {
                Text("Kelvin").font(.headline).padding(.horizontal, 18).padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
            }.buttonStyle(.plain).accessibilityLabel("Customize Kelvin")
            Button { focused = false; connection = true } label: {
                HStack(spacing: 4) {
                    if model == nil { Circle().fill(.orange).frame(width: 6, height: 6) }
                    Text("ChatGPT").font(.caption)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }.foregroundStyle(.secondary).padding(.top, 5).padding(.bottom, 8)
            }.buttonStyle(.plain).disabled(state.busy || job != nil)
        }.frame(maxWidth: .infinity).background(.regularMaterial)
    }
    var body: some View {
        NativeComposerHost(focused: focused, keyboardVisibilityChanged: keyboardChanged) {
            VStack(spacing: 0) {
                formaHeader
                ScrollViewReader { proxy in
                ScrollView { LazyVStack(alignment: .leading, spacing: 18) {
                    if state.workspace == nil { Text(LocalizedStringKey(state.cloudStatus)).foregroundStyle(.secondary); Button("Retry sync") { Task { await state.syncCloud() } }.disabled(state.busy) }
                    if state.messages.isEmpty && pending == nil && notice.isEmpty {
                        VStack(spacing: 12) {
                            Text("How can I help?").font(.title.weight(.semibold)).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity).padding(.vertical, 52)
                    }
                    if state.current?.localOnly == true { Text("This archived private conversation is read-only.").foregroundStyle(.secondary) }
                    ForEach(state.messages) { message in
                        if !message.text.isEmpty {
                            if message.role == .user { bubble(message.text) }
                            else {
                                VStack(alignment: .leading, spacing: 8) {
                                    KelvinAnswer(text: message.text)
                                }
                            }
                        }
                        ForEach(message.attachments ?? []) { item in KelvinAttachmentRow(item: item, account: state.session.account.id) }
                    }
                    SecureVaultResults(state: state, flow: secure)
                    if hasStaged && job != nil { HStack(spacing: 8) { Text("Organizing protected card…") }.foregroundStyle(.secondary) }
                    if let pending {
                        bubble(pending)
                        HStack(spacing: 10) {
                            Text("Waiting for ChatGPT…")
                        }.foregroundStyle(.secondary)
                    }
                    if !notice.isEmpty {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(notice).font(.caption).textSelection(.enabled)
                                Button("Copy diagnostics") { UIPasteboard.general.string = notice }
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity) }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
                .onChange(of: state.messages.count) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: secure.results.count) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: pending) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: state.conversation) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                }
            }
        } composer: {
            VStack(spacing: 4) {
                if hasStaged {
                    HStack(spacing: 10) {
                        Image(systemName: "key.horizontal.fill").foregroundStyle(KelvinVaultCategory.passwords.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Protected attachment").font(.subheadline.weight(.semibold))
                            Text("Encrypted · hidden values").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { clearStaging() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44) }.accessibilityLabel("Remove protected attachment").disabled(job != nil)
                    }.padding(.leading, 12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 18)).padding(.horizontal, 20)
                }
                if secretMode {
                    HStack { Label("Protected input", systemImage: "lock.fill"); Spacer(); Button("Cancel") { secretDraft = ""; secretMode = false; refocus() } }.font(.caption).padding(.horizontal, 24)
                }
                NativeComposer(text: secretMode ? $secretDraft : $draft, attachments: $attachments, model: $modelIndex, focused: $focused, models: ["ChatGPT"], configuration: config, isGenerating: job != nil, onSend: { submission in send(submission.text) }, onPassword: { beginSecureInput() }, onPhotos: { focused = false; photoPicker = true }, onStop: { stop() }, onFiles: { focused = false; filePicker = true }, canSubmit: { submission in
                    guard state.workspace != nil, !state.busy, !secure.searching, photoJob == nil, job == nil, state.current?.localOnly != true, submission.attachments.isEmpty else { return false }
                    if secretMode { return !submission.text.isEmpty && submission.text.utf8.count <= 8192 }
                    if hasStaged { return model != nil && (!submission.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !secureHint.isEmpty) && submission.text.utf8.count <= 2500 }
                    return !submission.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && submission.text.utf8.count <= 2500 && (model != nil || VaultIntent.detect(submission.text) != nil)
                }).padding(.vertical, 6)

            }
        } bottomBar: { EmptyView() }
        .sheet(isPresented: $formaSettings) {
            KelvinFormaSettings()
        }
        .sheet(isPresented: $connection) {
            NavigationStack {
                ScrollView {
                    KelvinDirectSIWCCard(workspace: state.workspace, selectedModel: model.map { "direct/" + $0 }, enabled: !state.busy, select: { _ in connection = false }, autoSelect: true).padding(KelvinDesign.pageInset)
                }.navigationTitle("ChatGPT").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { connection = false } } }
            }.presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        .fileImporter(isPresented: $filePicker, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in if case .success(let urls) = result, let url = urls.first, !hasStaged, !secretMode { Task { await state.addAttachment(url) } } }
        .photosPicker(isPresented: $photoPicker, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in if let item { readProtectedPhoto(item) } }
        .onChange(of: state.chatResetGeneration) { _, _ in stop(); draft = ""; attachments = []; notice = ""; recentReply = nil; secure.reset(); clearStaging() }
        .onChange(of: state.secureComposerRequest) { _, _ in handleSecureRequest() }
        .onAppear { handleSecureRequest() }
        .onChange(of: formaActive) { _, active in if active { handleSecureRequest() } }
        .onChange(of: state.busy) { _, busy in if !busy { handleSecureRequest() } }
        .task(id: recentReply) {
            guard let reply = recentReply else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled && recentReply == reply { recentReply = nil }
        }
        .onChange(of: state.workspace) { _, _ in stop(); draft = ""; notice = ""; recentReply = nil; attachments = []; secure.reset(); clearStaging() }
        .onChange(of: state.conversation) { old, new in
            if old != nil || new == nil { secure.reset(); clearStaging(); if job == nil { draft = "" } }
            if job == nil { notice = ""; recentReply = nil }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { if hasStaged || secretMode { stop(); draft = "" }; secure.reset(); clearStaging() } }
        .onDisappear { focused = false; keyboardChanged(false); stop(); secure.reset(); clearStaging() }
    }
    private func bubble(_ text: String) -> some View { HStack { Spacer(minLength: 36); Text(text).textSelection(.enabled).padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20)).contextMenu { Button("Copy message") { UIPasteboard.general.string = text } } } }
    private func stop() { generation = UUID(); job?.cancel(); job = nil; if let pending { draft = pending }; pending = nil }
    private func refocus() {
        focused = true
        DispatchQueue.main.async { focused = true }
    }
    private func handleSecureRequest() {
        guard formaActive, !state.busy, job == nil else { return }
        let request = state.secureComposerRequest
        if request != handledSecureRequest, state.consumeSecureComposerRequest() { beginSecureInput() }
        handledSecureRequest = request
    }
    private func beginSecureInput() {
        guard !state.busy, job == nil else { return }
        secretDraft = ""; secretMode = true; notice = ""; refocus()
    }
    private func clearStaging() {
        photoJob?.cancel(); photoJob = nil; photo = nil; photoPicker = false
        secretDraft = ""; secretMode = false; sealedFields = []; secureHint = ""; stageKey = SymmetricKey(size: .bits256)
    }
    private func appendProtected(_ field: VaultSecretField) throws {
        guard sealedFields.count < 12, !field.value.isEmpty, field.value.utf8.count <= 8192 else { throw KelvinError.invalidInput }
        let box = try AES.GCM.seal(JSONEncoder().encode(field), using: stageKey)
        guard let bytes = box.combined else { throw KelvinError.invalidInput }
        sealedFields.append(bytes)
    }
    private func readProtectedPhoto(_ item: PhotosPickerItem) {
        guard photoJob == nil, job == nil else { return }
        photoJob = Task { @MainActor in
            defer { if !Task.isCancelled { photoJob = nil; photo = nil; refocus() } }
            do {
                guard let bytes = try await item.loadTransferable(type: Data.self), bytes.count <= 25_000_000 else { throw KelvinError.invalidInput }
                let output = try await Task.detached(priority: .userInitiated) { try SecureScreenshot.read(bytes) }.value
                try Task.checkCancellation()
                secureHint = output.hint
                let existing = try sealedFields.map { try JSONDecoder().decode(VaultSecretField.self, from: AES.GCM.open(AES.GCM.SealedBox(combined: $0), using: stageKey)) }
                for field in output.fields where sealedFields.count < 12 && !existing.contains(where: { $0.value == field.value }) { try appendProtected(field) }
                if !hasStaged { notice = KelvinLanguage.text("Enter protected value"); beginSecureInput() }
            } catch { if !Task.isCancelled { notice = KelvinLanguage.text("Screenshot could not be read privately.") } }
        }
    }
    private func saveProtected(_ text: String) {
        guard let model, let workspace = state.workspace, hasStaged else { return }
        let id = UUID(); generation = id; focused = false; notice = ""
        job = Task { @MainActor in
            defer { if generation == id { job = nil } }
            do {
                var fields = try sealedFields.map { try JSONDecoder().decode(VaultSecretField.self, from: AES.GCM.open(AES.GCM.SealedBox(combined: $0), using: stageKey)) }
                let context = (text + " " + secureHint).lowercased()
                if fields.count == 1, fields[0].label == "Password" {
                    let types = [("client secret", "Client Secret"), ("client id", "Client ID"), ("api key", "API Key"), ("api-ключ", "API Key"), ("access token", "Access token"), ("токен", "Access token"), ("private key", "Private key"), ("приватный ключ", "Private key"), ("seed", "Recovery phrase"), ("фраза восстановления", "Recovery phrase")]
                    if let type = types.first(where: { context.contains($0.0) }) { fields[0].label = type.1 }
                }
                let metadata = try await state.classifyVaultCard(description: text, hint: secureHint, labels: fields.map(\.label), stagedValues: fields.map(\.value), workspace: workspace, model: model)
                try Task.checkCancellation(); guard generation == id, state.workspace == workspace else { return }
                let item = try await state.saveVaultCard(workspace: workspace, metadata: metadata, fields: fields)
                guard !Task.isCancelled, generation == id else { return }
                clearStaging(); draft = ""; secure.saved(item)
            } catch { if generation == id && !Task.isCancelled { notice = KelvinLanguage.text("Unable to save protected attachment. Retry.") } }
        }
    }
    private func send(_ input: String) {
        guard job == nil, !state.busy, !secure.searching else { return }
        if secretMode {
            do { try appendProtected(.init(value: input)); secretDraft = ""; secretMode = false; notice = ""; refocus() }
            catch { notice = KelvinLanguage.text("Unable to save protected attachment. Retry.") }
            return
        }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasStaged { saveProtected(text); return }
        guard !text.isEmpty else { return }
        if let intent = VaultIntent.detect(text) {
            draft = ""; focused = false
            if intent == .browse { secure.search(text, state: state, model: model) }
            else if intent == .savePassword || intent == .saveAccess { beginSecureInput() }
            else { openVault() }
            return
        }
        guard let model else { return }
        let id = UUID(); generation = id; draft = ""; focused = false; pending = text; notice = ""; recentReply = nil
        job = Task { @MainActor in
            defer { if generation == id { job = nil; pending = nil } }
            do {
                try await state.reply(text, model: model, useMemory: useMemory, useHistory: useHistory)
                if generation == id, let reply = state.messages.last, reply.role == .assistant { recentReply = reply.id }
            }
            catch is CancellationError { }
            catch { if generation == id { notice = error.localizedDescription; draft = text } }
        }
    }
}

@MainActor private struct KelvinSimpleSettings: View {
    @ObservedObject var state: AppState
    @ObservedObject var identity: KelvinIdentity
    @ObservedObject private var account = PassSIWCAccount.shared
    @State private var spyderAccountSheet = false
    @State private var conflictDialog = false
    @State private var logoutDialog = false
    @State private var deleteAccountDialog = false
    @State private var vaultProtectionChanging = false
    @AppStorage(KelvinLanguage.preferenceKey) private var language = KelvinLanguage.defaultCode
    @AppStorage("kelvin.context.memory") private var useMemory = false
    @AppStorage("kelvin.context.history") private var useHistory = false
    @Environment(\.locale) private var locale
    @State private var query = ""
    private var contextTitle: String? { state.workspaces.first { $0.id == state.workspace }?.name }
    private var personalContext: Workspace? { state.workspaces.first { $0.name.caseInsensitiveCompare("Personal") == .orderedSame } }
    private func matches(_ title: String) -> Bool { query.isEmpty || KelvinLanguage.text(title, locale: locale).localizedCaseInsensitiveContains(query) || title.localizedCaseInsensitiveContains(query) }
    @ViewBuilder private func link<Destination: View>(_ title: String, _ symbol: String, _ color: Color, value: String? = nil, @ViewBuilder destination: () -> Destination) -> some View {
        if matches(title) {
            NavigationLink { destination() } label: { KelvinSettingsRow(title: title, symbol: symbol, value: value, color: color) }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
    }
    var body: some View {
        List {
            if query.isEmpty {
                Section {
                    VStack(spacing: 5) {
                        Image(systemName: "person.crop.circle.fill").font(.system(size: 58)).foregroundStyle(Color.gray)
                        Text("Kelvin ID").font(.title3.weight(.semibold))
                        Text(state.session.account.email ?? state.session.account.provider.capitalized).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity).padding(.vertical, 4)
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if matches("My profile") { KelvinSettingsGroup { link("My profile", "person.crop.circle.fill", .red) { accountPage } } }
            if ["Kelvin Cloud", "Devices", "Privacy"].contains(where: matches) {
                KelvinSettingsGroup {
                    link("Kelvin Cloud", "icloud.fill", .cyan) { cloudPage }
                    link("Devices", "iphone.and.arrow.forward", .orange) { KelvinAccountSessionsPage(token: state.session.token) }
                    link("Privacy", "lock.shield.fill", .gray) { privacyPage }
                }
            }
            if ["Memory", "Contexts", "Connections"].contains(where: matches) {
                KelvinSettingsGroup {
                    link("Memory", "brain", .green) { KelvinMemoryPage(state: state, context: personalContext, personal: true) }
                    link("Contexts", "square.stack.fill", .blue, value: contextTitle) { KelvinContextsPage(state: state) }
                    link("Connections", "link", .purple, value: account.connected ? "ChatGPT" : nil) { connectionPage }
                }
            }
            if ["Notifications and sounds", "Appearance", "Language"].contains(where: matches) {
                KelvinSettingsGroup {
                    link("Notifications and sounds", "bell.fill", .red) { KelvinNotificationsPage() }
                    link("Appearance", "circle.lefthalf.filled", .cyan) { KelvinAppearancePage(state: state) }
                    link("Language", "globe", .purple, value: language == "ru" ? "Русский" : "English") { languagePage }
                }
            }
            if ["Help", "About Kelvin"].contains(where: matches) {
                KelvinSettingsGroup {
                    link("Help", "questionmark.circle.fill", .orange) { helpPage }
                    link("About Kelvin", "info.circle.fill", .cyan) { aboutPage }
                }
            }
        }.kelvinSettingsList().searchable(text: $query, prompt: Text("Search settings"))
    }
    private var accountPage: some View {
        List {
            Section {
                KelvinSettingsHeader(symbol: "person.crop.circle.fill", color: .red, title: "Kelvin ID", detail: state.session.account.email ?? state.session.account.provider.capitalized)
            }
            Section {
                LabeledContent("Account", value: state.session.account.email ?? state.session.account.id).textSelection(.enabled)
                LabeledContent("Sign-in method", value: state.session.account.provider.capitalized)
                Button { spyderAccountSheet = true } label: { KelvinSettingsRow(title: "Spyder ID", symbol: "fingerprint", color: .gray) }
                NavigationLink { KelvinAccountSessionsPage(token: state.session.token) } label: { KelvinSettingsRow(title: "Active sessions", symbol: "iphone.and.arrow.forward", color: .orange) }
                if !identity.error.isEmpty { Text(identity.error).font(.caption).foregroundStyle(.red) }
            }
            Section {
                Button("Sign out", role: .destructive) { logoutDialog = true }.disabled(state.busy || state.vaultCloudBusy || identity.working)
                Button("Delete Kelvin Cloud account", role: .destructive) { deleteAccountDialog = true }.disabled(state.busy || state.vaultCloudBusy || identity.working)
            }
        }.kelvinSettingsList().kelvinSettingsPage("My profile")
        .sheet(isPresented: $spyderAccountSheet) { KelvinSpyderSheet(identity: identity, linking: true) }
        .confirmationDialog("Delete Kelvin Cloud account?", isPresented: $deleteAccountDialog, titleVisibility: .visible) {
            Button("Permanently delete Kelvin account", role: .destructive) { Task { await state.deleteCloudAccount(identity: identity) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Deletes Kelvin cloud chats, memory, encrypted vault, profile and sessions. Local account data on this device is removed where possible. Spyder ID, blockchain records and independent iCloud files are not deleted. Sign in within the last five minutes to proceed.") }
        .confirmationDialog("Sign out?", isPresented: $logoutDialog, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await state.syncCloud(); await identity.logout() } }.disabled(state.busy || state.vaultCloudBusy || identity.working)
            Button("Cancel", role: .cancel) {}
        }
    }
    private var cloudPage: some View {
        List {
            Section { KelvinSettingsHeader(symbol: "icloud.fill", color: .cyan, title: "Kelvin Cloud", detail: state.cloudStatus) }
            Section {
                KelvinSettingsRow(title: "Chat history", symbol: "bubble.left.and.bubble.right.fill", color: .blue)
                KelvinSettingsRow(title: "Memory", symbol: "brain", color: .green)
                KelvinSettingsRow(title: "Contexts", symbol: "square.stack.fill", color: .purple)
                KelvinSettingsRow(title: "Personalization", symbol: "paintpalette.fill", color: .cyan)
                Button("Sync now") { Task { await state.syncCloud() } }.disabled(state.busy)
                if state.cloudConflict { Button("Resolve sync conflict") { conflictDialog = true } }
            } footer: { Text("Chats, memory and preferences sync with Kelvin Cloud. Save attachments to your private iCloud from their chat cards. Files are never stored by Kelvin Cloud.") }
            Section {
                NavigationLink { KelvinVaultCloudSettings(state: state).toolbar(.hidden, for: .tabBar) } label: { KelvinSettingsRow(title: "Encrypted Vault", symbol: "lock.icloud", color: .gray) }
                Text(LocalizedStringKey(state.vaultCloudStatus)).font(.footnote).foregroundStyle(.secondary)
            }
        }.kelvinSettingsList().kelvinSettingsPage("Kelvin Cloud")
        .confirmationDialog("Choose which copy to keep. The other text copy will be replaced.", isPresented: $conflictDialog, titleVisibility: .visible) {
            Button("Keep cloud copy", role: .destructive) { Task { await state.resolveCloud(useRemote: true) } }
            Button("Keep this device's copy", role: .destructive) { Task { await state.resolveCloud(useRemote: false) } }
            Button("Cancel", role: .cancel) {}
        }
    }
    private var privacyPage: some View {
        List {
            Section { KelvinSettingsHeader(symbol: "lock.shield.fill", color: .gray, title: "Your data under your control", detail: "Manage access to personal information.") }
            Section {
                KelvinSettingsToggle(title: "Face ID for Vault", isOn: Binding(get: { state.vaultFaceIDEnabled }, set: { value in
                    vaultProtectionChanging = true
                    Task { @MainActor in
                        defer { vaultProtectionChanging = false }
                        do { try await state.setVaultFaceID(value) } catch { state.status = KelvinLanguage.text("Authentication was not completed.") }
                    }
                })).disabled(vaultProtectionChanging || state.busy)
            } header: { Text("Vault protection") } footer: { Text("Optional device authentication. When enabled, unlock once per active session. Keychain encryption remains enabled.") }
            Section {
                KelvinSettingsToggle(title: "Use approved memory in ChatGPT", isOn: $useMemory).disabled(state.busy)
                KelvinSettingsToggle(title: "Share recent chat history", isOn: $useHistory).disabled(state.busy)
            } header: { Text("Memory and context") } footer: { Text("Memory is synced to Kelvin Cloud. Only approved memory and recent messages are shared with ChatGPT when enabled. Vault secrets are excluded from memory and ChatGPT.") }
            Section {
                NavigationLink { KelvinVaultCloudSettings(state: state).toolbar(.hidden, for: .tabBar) } label: { KelvinSettingsRow(title: "Encrypted Vault", symbol: "lock.icloud", color: .gray) }
                NavigationLink { accountPage } label: { KelvinSettingsRow(title: "Account details", symbol: "person.crop.circle.fill", color: .red) }
            }
        }.kelvinSettingsList().kelvinSettingsPage("Privacy")
        .onChange(of: useMemory) { _, _ in if !state.busy { state.scheduleCloudSync() } }
        .onChange(of: useHistory) { _, _ in if !state.busy { state.scheduleCloudSync() } }
    }
    private var connectionPage: some View {
        List {
            Section("Artificial intelligence") {
                NavigationLink {
                    ScrollView { KelvinDirectSIWCCard(workspace: state.workspace, selectedModel: nil, enabled: !state.busy, select: { _ in }, autoSelect: false).padding(16) }.kelvinSettingsPage("ChatGPT")
                } label: { KelvinSettingsRow(title: "ChatGPT", symbol: "sparkles", value: KelvinLanguage.text(account.connected ? "Account saved · test required" : "Not connected", locale: locale), color: .gray) }
            }
        }.kelvinSettingsList().kelvinSettingsPage("Connections")
    }
    private var languagePage: some View {
        List {
            Section {
                ForEach(["ru", "en"], id: \.self) { code in
                    Button { language = code; state.scheduleCloudSync() } label: {
                        HStack { Text(code == "ru" ? "Русский" : "English").foregroundStyle(.primary); Spacer(); if language == code { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) } }.frame(minHeight: 52).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(state.busy).accessibilityAddTraits(language == code ? .isSelected : [])
                }
            }
        }.kelvinSettingsList().kelvinSettingsPage("Language")
    }
    private var helpPage: some View {
        List {
            Section { KelvinSettingsHeader(symbol: "questionmark.circle.fill", color: .orange, title: "Help", detail: "Manage your Kelvin account and data.") }
            Section {
                NavigationLink { cloudPage } label: { KelvinSettingsRow(title: "Kelvin Cloud", symbol: "icloud.fill", color: .cyan) }
                NavigationLink { privacyPage } label: { KelvinSettingsRow(title: "Privacy", symbol: "lock.shield.fill", color: .gray) }
                NavigationLink { connectionPage } label: { KelvinSettingsRow(title: "Connections", symbol: "link", color: .purple) }
            }
        }.kelvinSettingsList().kelvinSettingsPage("Help")
    }
    private var aboutPage: some View {
        List {
            Section { KelvinSettingsHeader(symbol: "waveform", color: .gray, title: "Kelvin", detail: "Personal intelligence") }
            Section {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")
            }
        }.kelvinSettingsList().kelvinSettingsPage("About Kelvin")
    }
}

// The overview is a projection of real memory records, not a second database or an AI guess.
private extension MemoryCategory {
    var settingsTitle: String {
        switch self {
        case .identity: return "About you"
        case .personality: return "Personality"
        case .preferences: return "Preferences"
        case .routine: return "Routine"
        case .environment: return "Environment"
        case .relationships: return "Relationships"
        case .goals: return "Goals"
        case .business: return "Business"
        case .projects: return "Projects"
        case .decisions: return "Decisions"
        case .episodic: return "Experiences"
        case .conversation: return "Conversation notes"
        case .procedural: return "Procedures"
        case .skills: return "Skills"
        case .automations: return "Automations"
        case .research: return "Research"
        case .task: return "Tasks"
        }
    }
}
@MainActor private struct KelvinContextsPage: View {
    @ObservedObject var state: AppState
    var body: some View {
        List {
            Section {
                KelvinSettingsHeader(symbol: "square.stack.fill", color: .blue, title: "Contexts", detail: "Organize knowledge by personal and work topics.")
            }
            Section {
                ForEach(state.workspaces) { context in
                    NavigationLink { KelvinMemoryPage(state: state, context: context, personal: false) } label: {
                        HStack(spacing: 14) {
                            KelvinSettingsIcon(symbol: context.name.caseInsensitiveCompare("Personal") == .orderedSame ? "person.fill" : "folder.fill", color: context.name.caseInsensitiveCompare("Personal") == .orderedSame ? .blue : .orange)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(context.name).foregroundStyle(.primary)
                                if context.id == state.workspace { Text("Active context").font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                        }.frame(minHeight: 52)
                    }.listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
                NavigationLink { KelvinNewContextPage(state: state) } label: { Label("New context", systemImage: "plus.circle.fill") }.disabled(state.busy)
            }
        }.kelvinSettingsList().kelvinSettingsPage("Contexts")
    }
}
@MainActor private struct KelvinNewContextPage: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saving = false
    var body: some View {
        List {
            Section { TextField("Name", text: $name) }
            Section { Button("Create") {
                saving = true
                Task { @MainActor in
                    defer { saving = false }
                    let before = Set(state.workspaces.map(\.id))
                    await state.addWorkspace(name.trimmingCharacters(in: .whitespacesAndNewlines))
                    if state.workspaces.contains(where: { !before.contains($0.id) }) { dismiss() }
                }
            }.disabled(state.busy || saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 120) }
        }.kelvinSettingsList().kelvinSettingsPage("New context")
    }
}
@MainActor private struct KelvinMemoryPage: View {
    @ObservedObject var state: AppState
    let context: Workspace?
    let personal: Bool
    @AppStorage("kelvin.context.memory") private var useMemory = false
    @State private var records: [MemoryRecord] = []
    @State private var loadedContext: UUID?
    @State private var loading = true
    @State private var notice = ""
    private var visibleRecords: [MemoryRecord] { loadedContext == context?.id ? records : [] }
    var body: some View {
        List {
            Section {
                KelvinSettingsHeader(symbol: personal ? "brain" : "square.stack.fill", color: personal ? .green : .blue, title: personal ? "Kelvin Memory" : "Context overview", detail: personal ? "Read and manage what Kelvin knows about you." : "Review knowledge saved in this context.")
            }
            if let context {
                Section {
                    LabeledContent("Context", value: context.name)
                    if personal { KelvinSettingsToggle(title: "Use approved memory in ChatGPT", isOn: $useMemory).disabled(state.busy) }
                    else if state.workspace != context.id {
                        Button("Use this context") { Task { await state.select(context.id) } }.disabled(state.busy)
                    } else { Label("Active context", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                } footer: { Text("Only approved records in the active context can be shared with ChatGPT when enabled.") }
                if loading { Section { ProgressView().frame(maxWidth: .infinity) } }
                if !notice.isEmpty { Section { Text(notice).foregroundStyle(.secondary); Button("Refresh") { Task { await reload() } } } }
                if !loading && notice.isEmpty {
                    KelvinMemoryOverview(records: visibleRecords, personal: personal)
                    Section {
                        NavigationLink { KelvinMemoryEditor(state: state, context: context, original: nil) } label: { KelvinSettingsRow(title: "Add memory", symbol: "plus", color: .green) }.disabled(state.busy)
                        NavigationLink { KelvinMemoryManagePage(state: state, context: context) } label: { KelvinSettingsRow(title: "Edit overview", symbol: "square.and.pencil", color: .blue) }
                        NavigationLink { KelvinMemoryHistoryPage(state: state, context: context) } label: { KelvinSettingsRow(title: "Memory history", symbol: "clock.fill", color: .orange) }
                        if personal { NavigationLink { KelvinContextsPage(state: state) } label: { KelvinSettingsRow(title: "Contexts", symbol: "square.stack.fill", color: .purple) } }
                    }
                }
            } else { Section { Text("No context available yet.").foregroundStyle(.secondary); NavigationLink { KelvinContextsPage(state: state) } label: { KelvinSettingsRow(title: "Contexts", symbol: "square.stack.fill", color: .purple) } } }
        }.kelvinSettingsList().navigationTitle(personal ? Text("Memory") : Text(context?.name ?? KelvinLanguage.text("Context")))
        .navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
        .task(id: state.memoryRevision.uuidString + (context?.id.uuidString ?? "")) { await reload() }
        .onChange(of: useMemory) { _, _ in if !state.busy { state.scheduleCloudSync() } }
    }
    private func reload() async {
        guard let id = context?.id else { loading = false; records = []; loadedContext = nil; return }
        loading = true; notice = ""
        do {
            let result = try await state.memoryRecords(in: id)
            guard !Task.isCancelled else { return }
            records = result; loadedContext = id; loading = false
        } catch {
            guard !Task.isCancelled else { return }
            records = []; loadedContext = nil; notice = error.localizedDescription; loading = false
        }
    }
}
@MainActor private struct KelvinMemoryOverview: View {
    let records: [MemoryRecord]
    let personal: Bool
    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 16) {
                if records.isEmpty { Text("No memories yet.").foregroundStyle(.secondary) }
                ForEach(MemoryCategory.allCases, id: \.self) { category in
                    let entries = records.filter { $0.category == category }
                    if !entries.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(LocalizedStringKey(category.settingsTitle)).font(.headline)
                            ForEach(entries) { entry in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.text).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                    if !entry.confirmed { Text("Not confirmed").font(.caption).foregroundStyle(.orange) }
                                }
                            }
                        }
                    }
                }
                if let updated = records.map(\.updatedAt).max() {
                    Divider()
                    HStack { Text("Last updated"); Spacer(); Text(updated, style: .date) }.font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 8)
        } header: { Text(LocalizedStringKey(personal ? "What Kelvin knows about you" : "Saved knowledge")) }
        footer: { Text("This overview updates from saved memory. It does not include unsaved conversations or Vault secrets.") }
    }
}
@MainActor private struct KelvinMemoryManagePage: View {
    @ObservedObject var state: AppState
    let context: Workspace
    @State private var records: [MemoryRecord] = []
    @State private var notice = ""
    @State private var loading = true
    var body: some View {
        List {
            Section {
                if loading { ProgressView() }
                if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
                if !loading && notice.isEmpty && records.isEmpty { Text("No memories yet.").foregroundStyle(.secondary) }
                ForEach(records) { record in
                    NavigationLink { KelvinMemoryEditor(state: state, context: context, original: record) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(LocalizedStringKey(record.category.settingsTitle)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(record.text).foregroundStyle(.primary).lineLimit(4)
                            Text(LocalizedStringKey(record.confirmed && record.shareWithModels ? "Approved for ChatGPT" : "Not shared with ChatGPT")).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }.disabled(state.busy)
                }
                NavigationLink { KelvinMemoryEditor(state: state, context: context, original: nil) } label: { Label("Add memory", systemImage: "plus.circle.fill") }.disabled(state.busy)
            } footer: { Text("Edit or delete individual memories. Sharing is controlled for each record.") }
        }.kelvinSettingsList().kelvinSettingsPage("Manage memory")
        .task(id: state.memoryRevision) {
            loading = true; notice = ""
            do { let result = try await state.memoryRecords(in: context.id); guard !Task.isCancelled else { return }; records = result; loading = false }
            catch { if !Task.isCancelled { records = []; notice = error.localizedDescription; loading = false } }
        }
    }
}
@MainActor private struct KelvinMemoryEditor: View {
    @ObservedObject var state: AppState
    let context: Workspace
    let original: MemoryRecord?
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var share: Bool
    @State private var category: MemoryCategory
    @State private var saving = false
    @State private var deleting = false
    @State private var notice = ""
    init(state: AppState, context: Workspace, original: MemoryRecord?) {
        self.state = state; self.context = context; self.original = original
        _draft = State(initialValue: original?.text ?? "")
        _share = State(initialValue: original.map { $0.confirmed && $0.shareWithModels } ?? false)
        _category = State(initialValue: original?.category ?? .preferences)
    }
    var body: some View {
        List {
            Section {
                if original == nil {
                    NavigationLink { KelvinMemoryCategoryPage(selection: $category) } label: { HStack { Text("Category"); Spacer(); Text(LocalizedStringKey(category.settingsTitle)).foregroundStyle(.secondary) } }
                } else { LabeledContent { Text(LocalizedStringKey(category.settingsTitle)) } label: { Text("Category") } }
                TextEditor(text: $draft).frame(minHeight: 180).privacySensitive()
                KelvinSettingsToggle(title: "Allow use in ChatGPT", isOn: $share)
            } footer: { Text("Keep passwords, keys and recovery phrases in the Vault, not memory.") }
            if !notice.isEmpty { Section { Text(notice).foregroundStyle(.red) } }
            if original != nil { Section { Button("Delete", role: .destructive) { deleting = true } } }
        }.kelvinSettingsList().kelvinSettingsPage(original == nil ? "Add memory" : "Edit memory")
        .disabled(saving).navigationBarBackButtonHidden(saving)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(saving || state.busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.utf8.count > 100_000) } }
        .confirmationDialog("Delete memory?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let original else { return }; saving = true
                Task { @MainActor in
                    defer { saving = false }
                    do { try await state.deleteMemory(original, in: context.id); dismiss() }
                    catch { notice = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
    private func save() {
        saving = true; notice = ""
        Task { @MainActor in
            defer { saving = false }
            do { try await state.saveMemory(in: context.id, original: original, category: category, text: draft, share: share); dismiss() }
            catch { notice = error.localizedDescription }
        }
    }
}
private struct KelvinMemoryCategoryPage: View {
    @Binding var selection: MemoryCategory
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List(MemoryCategory.allCases, id: \.self) { category in
            Button { selection = category; dismiss() } label: {
                HStack { Text(LocalizedStringKey(category.settingsTitle)).foregroundStyle(.primary); Spacer(); if selection == category { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) } }.frame(minHeight: 52).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(selection == category ? .isSelected : [])
        }.kelvinSettingsList().kelvinSettingsPage("Category")
    }
}
@MainActor private struct KelvinMemoryHistoryPage: View {
    @ObservedObject var state: AppState
    let context: Workspace
    @State private var records: [MemoryRecord] = []
    @State private var notice = ""
    @State private var loading = true
    var body: some View {
        List {
            if loading { ProgressView() }
            if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
            if !loading && notice.isEmpty && records.allSatisfy({ $0.revisions.isEmpty }) { Text("No previous revisions.").foregroundStyle(.secondary) }
            ForEach(records.filter { !$0.revisions.isEmpty }) { record in
                Section(LocalizedStringKey(record.category.settingsTitle)) {
                    ForEach(record.revisions.indices.reversed(), id: \.self) { index in
                        let revision = record.revisions[index]
                        VStack(alignment: .leading, spacing: 6) {
                            Text(revision.date, style: .date).font(.caption).foregroundStyle(.secondary)
                            Text(revision.text).textSelection(.enabled)
                        }.padding(.vertical, 4)
                    }
                }
            }
        }.kelvinSettingsList().kelvinSettingsPage("Memory history")
        .task(id: state.memoryRevision) {
            loading = true; notice = ""
            do { let result = try await state.memoryRecords(in: context.id); guard !Task.isCancelled else { return }; records = result; loading = false }
            catch { if !Task.isCancelled { records = []; notice = error.localizedDescription; loading = false } }
        }
    }
}
@MainActor private struct KelvinAppearancePage: View {
    @ObservedObject var state: AppState
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @AppStorage("kelvin.ui.appearance") private var appearance = "System"
    var body: some View {
        List {
            Section("Appearance") {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(["Light", "Dark", "System"], id: \.self) { item in
                        Button { appearance = item; state.scheduleCloudSync() } label: {
                            VStack(spacing: 8) {
                                KelvinThemePreview(mode: item, accent: accent).overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(appearance == item ? KelvinDesign.accent(accent) : Color.secondary.opacity(0.2), lineWidth: appearance == item ? 2 : 1) }
                                Text(LocalizedStringKey(item)).font(.caption).foregroundStyle(.primary)
                                Image(systemName: appearance == item ? "checkmark.circle.fill" : "circle").foregroundStyle(appearance == item ? KelvinDesign.accent(accent) : Color.secondary)
                            }.frame(maxWidth: .infinity)
                        }.buttonStyle(.plain).accessibilityAddTraits(appearance == item ? .isSelected : [])
                    }
                }.padding(.vertical, 8)
            }
            Section("Accent color") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 12)], spacing: 16) {
                    ForEach(KelvinDesign.accents, id: \.0) { option in
                        Button { accent = option.0; state.scheduleCloudSync() } label: {
                            VStack(spacing: 6) {
                                Circle().fill(KelvinDesign.accent(option.0)).frame(width: 38, height: 38)
                                    .overlay { if accent == option.0 { Image(systemName: "checkmark").foregroundStyle(KelvinDesign.accentLabel(option.0)) } }
                                Text(LocalizedStringKey(option.0)).font(.caption2).foregroundStyle(.primary).lineLimit(1)
                            }.frame(maxWidth: .infinity, minHeight: 60)
                        }.buttonStyle(.plain).accessibilityAddTraits(accent == option.0 ? .isSelected : [])
                    }
                }.padding(.vertical, 8)
            }
            Section("Preview") {
                HStack { Text("Message Kelvin").foregroundStyle(.secondary); Spacer(); Image(systemName: "arrow.up").font(.headline).foregroundStyle(KelvinDesign.accentLabel(accent)).frame(width: 34, height: 34).background(KelvinDesign.accent(accent), in: Circle()) }
            }
        }.kelvinSettingsList().kelvinSettingsPage("Appearance").disabled(state.busy)
    }
}
private struct KelvinThemePreview: View {
    let mode: String
    let accent: String
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { mode == "Dark" || (mode == "System" && scheme == .dark) }
    var body: some View {
        VStack(spacing: 8) {
            Capsule().fill(dark ? Color.white.opacity(0.25) : Color.black.opacity(0.12)).frame(width: 28, height: 5)
            HStack { Spacer(); RoundedRectangle(cornerRadius: 6).fill(KelvinDesign.accent(accent)).frame(width: 30, height: 14) }
            HStack { RoundedRectangle(cornerRadius: 5).fill(dark ? Color.white.opacity(0.2) : Color.white).frame(width: 42, height: 20); Spacer() }
            Spacer(minLength: 4)
            Capsule().fill(dark ? Color.white.opacity(0.2) : Color.white).frame(height: 12)
        }.padding(8).frame(height: 100).background(dark ? Color(white: 0.12) : Color(white: 0.93), in: RoundedRectangle(cornerRadius: 14)).accessibilityHidden(true)
    }
}
@MainActor private struct KelvinNotificationsPage: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var status = "Checking…"
    @State private var sounds = "Checking…"
    var body: some View {
        List {
            Section { KelvinSettingsHeader(symbol: "bell.fill", color: .red, title: "Notifications and sounds", detail: "Manage system notification permissions.") }
            Section {
                LabeledContent { Text(LocalizedStringKey(status)) } label: { Text("Notifications") }
                LabeledContent { Text(LocalizedStringKey(sounds)) } label: { Text("Sounds") }
                Button("Open iOS Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            } footer: { Text("Reminder delivery is not yet implemented. These are the current iOS permissions.") }
        }.kelvinSettingsList().kelvinSettingsPage("Notifications and sounds")
        .task { await refresh() }.onChange(of: phase) { _, value in if value == .active { Task { await refresh() } } }
    }
    private func refresh() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized: status = "Enabled"
        case .provisional, .ephemeral: status = "Limited"
        case .denied: status = "Disabled"
        case .notDetermined: status = "Not requested"
        @unknown default: status = "Unknown"
        }
        switch settings.soundSetting {
        case .enabled: sounds = "Enabled"
        case .disabled: sounds = "Disabled"
        case .notSupported: sounds = "Not supported"
        @unknown default: sounds = "Unknown"
        }
    }
}

private struct KelvinAccountSessionRow: Decodable, Identifiable {
    let id: String, method: String, issued_at: Int, expires: Int
    let device_key: String?
    let current: Bool
}
private struct KelvinAccountSessionsResponse: Decodable { let sessions: [KelvinAccountSessionRow] }
@MainActor private struct KelvinAccountSessionsPage: View {
    let token: String
    @State private var rows: [KelvinAccountSessionRow] = []
    @State private var loading = false
    @State private var notice = ""
    @State private var selected: String?
    @State private var confirmation = false
    var body: some View {
        List {
            Section {
                ForEach(rows) { row in
                    HStack(alignment: .top, spacing: 12) {
                        KelvinSettingsIcon(symbol: "iphone", color: row.current ? .green : .orange, size: 36)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(row.method.capitalized).font(.body.weight(.medium))
                            if row.current { Text("This session").font(.caption).foregroundStyle(.green) }
                            if row.issued_at > 0 { Text(Date(timeIntervalSince1970: TimeInterval(row.issued_at)), style: .date).font(.caption).foregroundStyle(.secondary) }
                            if !row.current { Button("Sign out this session", role: .destructive) { selected = row.id; confirmation = true }.font(.subheadline).buttonStyle(.borderless) }
                        }
                        Spacer(minLength: 0)
                    }.padding(.vertical, 4)
                }
                if loading { ProgressView() }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                Button("Refresh") { Task { await refresh() } }
            } header: { Text("Kelvin sessions") } footer: { Text("Revoking a Kelvin session ends its cloud access. To revoke a Spyder identity device across the ecosystem, use the trusted Spyder application.") }
        }.disabled(loading).kelvinSettingsList().kelvinSettingsPage("Devices")
        .task { await refresh() }
        .confirmationDialog("End this session?", isPresented: $confirmation, titleVisibility: .visible) {
            Button("Sign out session", role: .destructive) { if let selected { Task { await revoke(selected) } } }
            Button("Cancel", role: .cancel) { selected = nil }
        }
    }
    private func refresh() async {
        guard !loading else { return }; loading = true; notice = ""; defer { loading = false }
        do { let result: KelvinAccountSessionsResponse = try await KelvinCloudAPI.request("sessions", token: token); rows = result.sessions }
        catch { notice = error.localizedDescription }
    }
    private func revoke(_ id: String) async {
        guard !loading else { return }; loading = true; notice = ""
        do {
            let result: KelvinCloudAPI.ResultOK = try await KelvinCloudAPI.post("sessions/revoke", ["id": id], token: token)
            guard result.ok else { throw KelvinError.invalidResponse }; rows.removeAll { $0.id == id }; selected = nil
        } catch { notice = error.localizedDescription }
        loading = false
    }
}
