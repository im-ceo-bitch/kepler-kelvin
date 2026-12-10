import SwiftUI
import UIKit
import NativeComposerKit
import KelvinRichResponses
import UniformTypeIdentifiers
import CryptoKit
import PhotosUI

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
                NavigationStack { KelvinSimpleChat(state: state, focused: $focused, keyboardChanged: { keyboard = $0 }, formaActive: page == .chat && !menu && !launch, openVault: { page = .vault }).navigationTitle("Kelvin").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .topBarLeading) { menuButton }; ToolbarItem(placement: .topBarTrailing) { Button { focused = false; state.newChat() } label: { Image(systemName: "square.and.pencil") }.accessibilityLabel("New chat").disabled(state.busy) } } }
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
    var body: some View {
        NativeComposerHost(focused: focused, keyboardVisibilityChanged: keyboardChanged) {
            ScrollViewReader { proxy in
                ScrollView { LazyVStack(alignment: .leading, spacing: 18) {
                    if state.workspace == nil { Text(LocalizedStringKey(state.cloudStatus)).foregroundStyle(.secondary); Button("Retry sync") { Task { await state.syncCloud() } }.disabled(state.busy) }
                    if state.messages.isEmpty && pending == nil && notice.isEmpty {
                        VStack(spacing: 12) {
                            KelvinFormaAvatar(state: .idle, size: 128, active: formaActive && !connection, interactive: true)
                            Text("How can I help?").font(.title.weight(.semibold)).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity).padding(.vertical, 52)
                    }
                    if state.current?.localOnly == true { Text("This archived private conversation is read-only.").foregroundStyle(.secondary) }
                    ForEach(state.messages) { message in
                        if !message.text.isEmpty {
                            if message.role == .user { bubble(message.text) }
                            else {
                                VStack(alignment: .leading, spacing: 8) {
                                    // Keep a single live renderer in the transcript; historical rows are plain native text.
                                    if KelvinFormaAvatar.isAvailable && pending == nil && notice.isEmpty && message.id == state.messages.last?.id {
                                        HStack(spacing: 8) {
                                            KelvinFormaAvatar(state: KelvinFormaState.answer(tone: message.voiceTone, fresh: recentReply == message.id), active: formaActive && !connection)
                                            Text("Kelvin").font(.subheadline.weight(.medium))
                                        }
                                    }
                                    KelvinAnswer(text: message.text)
                                }
                            }
                        }
                        ForEach(message.attachments ?? []) { item in KelvinAttachmentRow(item: item, account: state.session.account.id) }
                    }
                    SecureVaultResults(state: state, flow: secure)
                    if hasStaged && job != nil { HStack(spacing: 8) { KelvinFormaAvatar(state: .working, size: 38, active: formaActive); Text("Organizing protected card…") }.foregroundStyle(.secondary) }
                    if let pending {
                        bubble(pending)
                        HStack(spacing: 10) {
                            KelvinFormaAvatar(state: .thinking, size: 38, active: formaActive)
                            Text("Waiting for ChatGPT…")
                        }.foregroundStyle(.secondary)
                    }
                    if !notice.isEmpty {
                        HStack(alignment: .top, spacing: 10) {
                            if KelvinFormaAvatar.isAvailable { KelvinFormaAvatar(state: .alert, size: 38, active: formaActive) }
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
        .toolbar {
            ToolbarItem(placement: .principal) {
                KelvinChatHeader(title: "Kelvin", connected: model != nil) { focused = false; connection = true }
                    .disabled(state.busy || job != nil)
            }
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
    @State private var spyderAccountSheet = false
    @State private var conflictDialog = false
    @State private var logoutDialog = false
    @State private var deleteAccountDialog = false
    @State private var vaultProtectionChanging = false
    @AppStorage(KelvinLanguage.preferenceKey) private var language = KelvinLanguage.defaultCode
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @AppStorage("kelvin.ui.appearance") private var appearance = "System"
    @AppStorage("kelvin.context.memory") private var useMemory = false
    @AppStorage("kelvin.context.history") private var useHistory = false
    @Environment(\.locale) private var locale
    @State private var contextName = ""
    @State private var creating = false
    private var contextTitle: String? { state.workspaces.first { $0.id == state.workspace }?.name }
    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.fill").font(.system(size: 58, weight: .light)).foregroundStyle(KelvinDesign.accent(accent))
                    Text("Kelvin ID").font(.title2.weight(.semibold))
                    Text(state.session.account.email ?? state.session.account.provider.capitalized).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Text(LocalizedStringKey(state.cloudStatus)).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 16)
            }.listRowBackground(Color.clear).listRowSeparator(.hidden)
            Section("Account") {
                NavigationLink { accountPage } label: { KelvinSettingsRow(title: "Account details", symbol: "person.crop.circle") }
                NavigationLink { cloudPage } label: { KelvinSettingsRow(title: "Kelvin Cloud", symbol: "icloud") }
                NavigationLink { privacyPage } label: { KelvinSettingsRow(title: "Privacy", symbol: "lock.shield") }
            }
            Section("Intelligence") {
                NavigationLink { KelvinMemoryPage(state: state).toolbar(.hidden, for: .tabBar) } label: { KelvinSettingsRow(title: "Memory", symbol: "brain") }
                NavigationLink { contextPage } label: { KelvinSettingsRow(title: "Contexts", symbol: "square.stack", value: contextTitle) }
                NavigationLink { connectionPage } label: { KelvinSettingsRow(title: "Connection", symbol: "link", value: "ChatGPT") }
            }
            Section("Personalization") {
                KelvinChoiceField(title: "Language", symbol: "globe", selection: $language, options: [("ru", "Русский"), ("en", "English")])
                KelvinChoiceField(title: "Appearance", symbol: "circle.lefthalf.filled", selection: $appearance, options: [("System", "System"), ("Light", "Light"), ("Dark", "Dark")])
                KelvinAccentField(selection: $accent)
            }.disabled(state.busy)
        }.listStyle(.insetGrouped).scrollIndicators(.hidden)
        .onChange(of: language) { _, _ in if !state.busy { state.scheduleCloudSync() } }
        .onChange(of: appearance) { _, _ in if !state.busy { state.scheduleCloudSync() } }
        .onChange(of: accent) { _, _ in if !state.busy { state.scheduleCloudSync() } }
    }
    private var accountPage: some View {
        List {
            Section("Kelvin ID") {
                Text(state.session.account.email ?? state.session.account.provider.capitalized).textSelection(.enabled)
                Button { spyderAccountSheet = true } label: { Label("Spyder ID", systemImage: "fingerprint") }
                NavigationLink { KelvinAccountSessionsPage(token: state.session.token) } label: { KelvinSettingsRow(title: "Active sessions", symbol: "iphone.and.arrow.forward") }
                if !identity.error.isEmpty { Text(identity.error).font(.caption).foregroundStyle(.red) }
            }
            Section {
                Button("Sign out", role: .destructive) { logoutDialog = true }.disabled(state.busy || state.vaultCloudBusy || identity.working)
                Button("Delete Kelvin Cloud account", role: .destructive) { deleteAccountDialog = true }.disabled(state.busy || state.vaultCloudBusy || identity.working)
                .confirmationDialog("Delete Kelvin Cloud account?", isPresented: $deleteAccountDialog, titleVisibility: .visible) {
                            Button("Permanently delete Kelvin account", role: .destructive) { Task { await state.deleteCloudAccount(identity: identity) } }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text("Deletes Kelvin cloud chats, memory, encrypted vault, profile and sessions. Local account data on this device is removed where possible. Spyder ID, blockchain records and independent iCloud files are not deleted. Sign in within the last five minutes to proceed.") }
            }
        }.listStyle(.insetGrouped).navigationTitle("Account details").navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
        .sheet(isPresented: $spyderAccountSheet) { KelvinSpyderSheet(identity: identity, linking: true) }
        .confirmationDialog("Sign out?", isPresented: $logoutDialog, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await state.syncCloud(); await identity.logout() } }.disabled(state.busy || state.vaultCloudBusy || identity.working)
            Button("Cancel", role: .cancel) {}
        }
    }
    private var cloudPage: some View {
        List {
            Section("Kelvin Cloud") {
                Text(LocalizedStringKey(state.cloudStatus)).foregroundStyle(.secondary)
                Button("Sync now") { Task { await state.syncCloud() } }.disabled(state.busy)
                if state.cloudConflict { Button("Resolve sync conflict") { conflictDialog = true } }
            }
            Section("Secure Vault Cloud") {
                NavigationLink { KelvinVaultCloudSettings(state: state).toolbar(.hidden, for: .tabBar) } label: { KelvinSettingsRow(title: "Encrypted Vault", symbol: "lock.icloud") }
                Text(LocalizedStringKey(state.vaultCloudStatus)).font(.caption).foregroundStyle(.secondary)
            }
            Section("Storage") {
                Text("Chats, memory and preferences sync with Kelvin Cloud. Save attachments to your private iCloud from their chat cards. Files are never stored by Kelvin Cloud.").font(.subheadline).foregroundStyle(.secondary)
            }
        }.listStyle(.insetGrouped).navigationTitle("Kelvin Cloud").navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
        .confirmationDialog("Choose which copy to keep. The other text copy will be replaced.", isPresented: $conflictDialog, titleVisibility: .visible) {
            Button("Keep cloud copy", role: .destructive) { Task { await state.resolveCloud(useRemote: true) } }
            Button("Keep this device's copy", role: .destructive) { Task { await state.resolveCloud(useRemote: false) } }
            Button("Cancel", role: .cancel) {}
        }
    }
    private var privacyPage: some View {
        List {
            Section {
                Toggle("Use approved memory in ChatGPT", isOn: $useMemory).disabled(state.busy)
                Toggle("Share recent chat history", isOn: $useHistory).disabled(state.busy)
            } header: { Text("Memory and context") } footer: {
                Text("Memory is synced to Kelvin Cloud. Only approved memory and recent messages are shared with ChatGPT when enabled. Vault secrets are excluded from memory and ChatGPT.")
            }
            Section {
                Toggle("Face ID for Vault", isOn: Binding(get: { state.vaultFaceIDEnabled }, set: { value in
                    vaultProtectionChanging = true
                    Task { @MainActor in
                        defer { vaultProtectionChanging = false }
                        do { try await state.setVaultFaceID(value) } catch { state.status = KelvinLanguage.text("Authentication was not completed.") }
                    }
                })).disabled(vaultProtectionChanging || state.busy)
            } header: { Text("Vault protection") } footer: { Text("Optional device authentication. When enabled, unlock once per active session. Keychain encryption remains enabled.") }
            Section("Secure Vault Cloud") {
                NavigationLink { KelvinVaultCloudSettings(state: state).toolbar(.hidden, for: .tabBar) } label: { KelvinSettingsRow(title: "Encrypted Vault", symbol: "lock.icloud") }
            }
        }.listStyle(.insetGrouped).navigationTitle("Privacy").navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
        .onChange(of: useMemory) { _, _ in if !state.busy { state.scheduleCloudSync() } }
        .onChange(of: useHistory) { _, _ in if !state.busy { state.scheduleCloudSync() } }
    }
    private var contextPage: some View {
        List {
            Section("Contexts") {
                ForEach(state.workspaces) { workspace in
                    Button { Task { await state.select(workspace.id) } } label: {
                        HStack {
                            Text(workspace.name).foregroundStyle(.primary)
                            Spacer()
                            if workspace.id == state.workspace { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(state.busy).accessibilityAddTraits(workspace.id == state.workspace ? .isSelected : [])
                }
                Button { creating = true } label: { Label("New context", systemImage: "plus") }.disabled(state.busy)
            }
        }.listStyle(.insetGrouped).navigationTitle("Contexts").navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
        .alert("New context", isPresented: $creating) {
            TextField("Name", text: $contextName)
            Button("Cancel", role: .cancel) { contextName = "" }
            Button("Create") { let name = contextName; contextName = ""; Task { await state.addWorkspace(name) } }
        }
    }
    private var connectionPage: some View {
        ScrollView {
            KelvinDirectSIWCCard(workspace: state.workspace, selectedModel: nil, enabled: !state.busy, select: { _ in }, autoSelect: false).padding(KelvinDesign.pageInset)
        }.navigationTitle("ChatGPT").navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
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
                    VStack(alignment: .leading, spacing: 6) {
                        Text(row.method.capitalized).font(.headline)
                        if row.current { Text("This session").font(.caption).foregroundStyle(.secondary) }
                        if let key = row.device_key { Text(String(key.prefix(12)) + "…").font(.caption.monospaced()) }
                        if row.issued_at > 0 { Text(Date(timeIntervalSince1970: TimeInterval(row.issued_at)), style: .date).font(.caption) }
                        if !row.current { Button("Sign out this session", role: .destructive) { selected = row.id; confirmation = true } }
                    }
                }
                if loading { ProgressView() }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                Button("Refresh") { Task { await refresh() } }
            } header: { Text("Kelvin sessions") } footer: { Text("Revoking a Kelvin session ends its cloud access. To revoke a Spyder identity device across the ecosystem, use the trusted Spyder application.") }
        }.disabled(loading).navigationTitle("Active sessions").navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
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
