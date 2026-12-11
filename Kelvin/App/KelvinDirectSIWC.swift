import SwiftUI
import UIKit
import NativeComposerKit
import KelvinRichResponses

struct KelvinDirectSIWCFailure: LocalizedError {
    let error: PassChatGPTError
    var errorDescription: String? { error.diagnostic ?? error.code }
}

@MainActor private final class KelvinSIWCWindowAnchor: ObservableObject {
    weak var view: UIView?
    var window: UIWindow? { view?.window }
}

@MainActor private struct KelvinSIWCWindowReader: UIViewRepresentable {
    let anchor: KelvinSIWCWindowAnchor
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        anchor.view = view
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) { anchor.view = uiView }
}

@MainActor struct KelvinDirectSIWCCard: View {
    let workspace: UUID?
    let selectedModel: String?
    let enabled: Bool
    let select: (String) -> Void
    var autoSelect = false
    @State private var status = PassChatGPTStatus(state: "unknown", code: "NOT_CHECKED", models: [])
    @State private var choice = ""
    @State private var diagnostic = ""
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var confirmDisconnect = false
    @StateObject private var windowAnchor = KelvinSIWCWindowAnchor()
    @ObservedObject private var account = PassSIWCAccount.shared
    private var busy: Bool { job != nil }
    init(workspace: UUID?, selectedModel: String?, enabled: Bool, select: @escaping (String) -> Void, autoSelect: Bool = false) {
        self.workspace = workspace; self.selectedModel = selectedModel; self.enabled = enabled
        self.select = select; self.autoSelect = autoSelect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image("PassChatGPTMark").resizable().scaledToFit().frame(width: 32, height: 32).frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text("ChatGPT").font(.title3.weight(.semibold))
                    if status.verified { Label("Connected", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                    else if busy { Text("Connecting securely…").font(.caption).foregroundStyle(.secondary) }
                    else { Text(LocalizedStringKey(account.connected ? (account.requiresConsent ? "Sign in again" : "Restoring connection…") : "Sign in with your ChatGPT account")).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            if let email = account.email { LabeledContent("Account", value: email).font(.subheadline) }
            if !account.connected {
                Text("Sign in only on the official OpenAI page.").font(.caption).foregroundStyle(.secondary)
                KelvinPrimaryButton(title: "Continue with ChatGPT") { run(.signIn) }.disabled(!enabled || busy)
            } else {
                if !status.models.isEmpty {
                    Text("Model").font(.headline)
                    VStack(spacing: 0) {
                        ForEach(status.models, id: \.self) { model in
                            Button { choice = model; account.selectModel(model); refresh() } label: {
                                HStack(spacing: 12) {
                                    Text(model.hasPrefix("openai/") ? String(model.dropFirst(7)) : model).font(.subheadline).foregroundStyle(.primary)
                                    Spacer()
                                    if choice == model { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                                }.frame(minHeight: 48).padding(.horizontal, 12).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(account.isRestoring).accessibilityAddTraits(choice == model ? .isSelected : [])
                            if model != status.models.last { Divider().padding(.horizontal, 12) }
                        }
                    }.background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: 16)).disabled(busy || !enabled)
                }
                if account.requiresConsent {
                    KelvinPrimaryButton(title: "Sign in again") { run(.signIn) }.disabled(!enabled || busy)
                } else {
                    Button("Refresh models") { Task { await account.restoreConnection(force: true); refresh() } } .kelvinGlass().disabled(!enabled || busy || account.isRestoring)
                }
                if autoSelect, let model = status.confirmedModel, model == choice {
                    KelvinPrimaryButton(title: "Use selected model") { select(model) }.disabled(!enabled || busy)
                }
                DisclosureGroup("Connection settings") {
                    Text("Access and limits depend on your ChatGPT plan and eligibility.").font(.caption).foregroundStyle(.secondary)
                    Button("Sign in again") { run(.signIn) }.font(.subheadline).disabled(!enabled || busy || account.isRestoring)
                    Button("Disconnect direct account", role: .destructive) { confirmDisconnect = true }.font(.subheadline).disabled(!enabled || busy || account.isRestoring)
                }.font(.subheadline)
            }
            if busy { HStack { ProgressView(); Text(LocalizedStringKey(account.connectionStage)).font(.caption.monospaced()) }; Button("Cancel", role: .cancel) { stop() }.kelvinGlass() }
            if !diagnostic.isEmpty {
                DisclosureGroup("Connection diagnostics") {
                    Text(diagnostic).font(.caption.monospaced()).textSelection(.enabled)
                    Button("Copy diagnostics") { UIPasteboard.general.string = diagnostic }.font(.caption).kelvinGlass()
                }.font(.subheadline)
            }
            Text("Vault contents are never sent automatically. ChatGPT access depends on account eligibility.").font(.caption).foregroundStyle(.secondary)
        }.padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20))
            .background(KelvinSIWCWindowReader(anchor: windowAnchor).allowsHitTesting(false))
            .onAppear { refresh() }
            .onChange(of: workspace) { _, _ in stop() }
            .onDisappear { if !account.isBrowserPresenting { stop() } }
            .onChange(of: account.connectionRevision) { _, _ in if !busy { refresh() } }
            .onChange(of: account.connectionStage) { _, _ in if !busy { refresh() } }
            .confirmationDialog("Disconnect direct account?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { run(.signOut) }; Button("Cancel", role: .cancel) {}
            } message: { Text("Remove this device's ChatGPT connection. Your conversations and Vault stay on this device.") }
    }
    private enum Operation { case signIn, verify, signOut }
    private func refresh() {
        status = account.status()
        choice = status.model ?? status.models.first ?? ""
    }
    private func stop() { generation = UUID(); if let job { job.cancel(); account.cancelLogin() }; job = nil; refresh() }
    private func run(_ operation: Operation) {
        guard enabled, workspace != nil, !busy else { return }
        let id = UUID(); generation = id; diagnostic = ""
        job = Task { @MainActor in
            defer { if generation == id { job = nil; refresh(); if autoSelect, diagnostic.isEmpty, let model = status.confirmedModel { select(model) } } }
            do {
                switch operation {
                case .signIn:
                    // Match Spyder Pass: official OpenAI consent is the sign-in gate.
                    // This operation does not unlock or read Kelvin Vault items.
                    try Task.checkCancellation()
                    _ = try await account.signIn(preferredWindow: windowAnchor.window)
                case .verify:
                    _ = try await account.verify(preferred: choice.isEmpty ? nil : choice)
                case .signOut:
                    try await AppleVault.authorizeManagement(); try Task.checkCancellation()
                    try await account.signOut()
                }
            } catch is CancellationError { }
            catch {
                guard generation == id, !Task.isCancelled else { return }
                diagnostic = (error as? PassChatGPTError).map { $0.diagnostic ?? (account.connectionStage + " · " + $0.code) } ?? "OPERATION_NOT_AUTHORIZED"
            }
        }
    }
}

/// Separate Vault conversation surface. Nothing in this chat unlocks or exports the safe.
@MainActor struct KelvinVaultChat: View {
    @ObservedObject var state: AppState
    @Binding var focused: Bool
    let keyboardVisibilityChanged: (Bool) -> Void
    let openStorage: (KelvinVaultCategory) -> Void
    @ObservedObject private var account = PassSIWCAccount.shared
    @AppStorage("kelvin.ui.accent") private var accentName = "Black"
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @State private var draft = ""
    @State private var attachments: [ComposerAttachment] = []
    @State private var composerModel = 0
    @State private var selected: String?
    @State private var showConnection = false
    @State private var pending: String?
    @State private var privateIntent: VaultIntent?
    @StateObject private var secure = SecureVaultFlow()
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var live = KelvinLiveReply()
    @State private var speech = KelvinAnswerSpeech()
    @State private var notice = ""
    init(state: AppState, focused: Binding<Bool>, keyboardVisibilityChanged: @escaping (Bool) -> Void = { _ in }, openStorage: @escaping (KelvinVaultCategory) -> Void) { self.state = state; self._focused = focused; self.keyboardVisibilityChanged = keyboardVisibilityChanged; self.openStorage = openStorage }
    private var verified: String? { account.status().confirmedModel }
    private var dnsUnavailable: Bool { notice.contains("DNS_LOOKUP_FAILED") }
    private var canCompose: Bool { state.workspace != nil && selected != nil && selected == verified && !showConnection && job == nil && pending == nil && state.activeCount == 0 }
    private var config: ComposerConfiguration {
        var c = ComposerConfiguration()
        c.placeholder = KelvinLanguage.text("Message Vault", locale: locale)
        c.accent = KelvinDesign.accent(accentName)
        c.useLiquidGlass = true; c.useStableChatDock = true; c.attachmentTitle = KelvinLanguage.text("Attachments", locale: locale); c.sendForeground = KelvinDesign.accentLabel(accentName)
        c.lightSurface = KelvinDesign.surface; c.darkSurface = KelvinDesign.surface
        c.showCamera = false; c.showPhotos = true; c.photoTitle = KelvinLanguage.text("Protected photo", locale: locale); c.hasProtectedAttachment = !secure.fields.isEmpty; c.showFiles = false; c.showPlugins = false; c.showPassword = true; c.passwordTitle = KelvinLanguage.text("Password", locale: locale)
        c.showMicrophone = false; c.showModel = false
        c.privateInput = true; c.clearOnSend = false; c.inputLocked = job != nil || pending != nil || state.busy || state.workspace == nil
        c.sendTitle = KelvinLanguage.text("Send", locale: locale); c.stopTitle = KelvinLanguage.text("Stop", locale: locale); c.closeTitle = KelvinLanguage.text("Close", locale: locale)
        return c
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "lock.shield").font(.system(size: 34, weight: .medium)).foregroundStyle(KelvinDesign.accent(accentName))
                Text("Your private space.").font(.title.weight(.semibold))
                Text("Manage passwords, access keys and private documents.").font(.subheadline).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(KelvinVaultCategory.allCases, id: \.self) { category in
                    KelvinVaultCategoryTile(category: category) { focused = false; openStorage(category) }
                        .disabled(state.workspace == nil || state.busy || job != nil || !secure.fields.isEmpty)
                }
            }
            if verified == nil {
                Button("Connect ChatGPT") { focused = false; showConnection = true }.kelvinGlass().disabled(state.workspace == nil || state.busy)
            }
        }
    }
    private func messageRow(_ turn: Message) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                if turn.role == .user {
                    Spacer(minLength: 34)
                    Text(turn.text).font(.body).textSelection(.enabled).padding(12)
                        .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20))
                } else {
                    KelvinCompletedAnswer(state: state, message: turn, speech: speech)
                    Spacer(minLength: 16)
                }
            }.privacySensitive()
            SecureVaultMessageCards(state: state, message: turn)
        }
    }
    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 8) {
            if dnsUnavailable {
                Text("ChatGPT is signed in, but the network cannot resolve api.openai.com. Try another network and send again. No new sign-in is needed.").font(.subheadline).foregroundStyle(.secondary)
            }
            Text(notice).font(.caption.monospaced()).textSelection(.enabled)
            Button("Copy diagnostics") { UIPasteboard.general.string = notice }.font(.caption)
        }
    }
    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if state.vaultMessages.isEmpty { welcome }
                    ForEach(state.vaultMessages) { turn in messageRow(turn) }
                    if job != nil { KelvinLiveReplyRow(live: live) }
                    if !notice.isEmpty { diagnostics }
                    Color.clear.frame(height: 1).id("vault-chat-bottom")
                }.padding(.horizontal, KelvinDesign.pageInset).padding(.vertical, 12)
                    .frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .center)
            }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
                .onChange(of: state.vaultMessages.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("vault-chat-bottom", anchor: .bottom) }
                }
        }
    }
    private func canSubmit(_ submission: ComposerSubmission) -> Bool {
        let localIntent = !secure.fields.isEmpty
        let localAllowed = state.workspace != nil && job == nil && localIntent
        let hasContent = !submission.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !secure.fields.isEmpty
        return !state.busy && (canCompose || localAllowed) && submission.attachments.isEmpty && hasContent && submission.text.utf8.count <= 2500
    }
    private var composer: some View {
        VStack(spacing: 4) {
            SecureVaultAttachmentChip(flow: secure)
            if verified == nil { Text("Connect ChatGPT to send messages.").font(.caption).foregroundStyle(.secondary).padding(.horizontal) }
            NativeComposer(text: $draft, attachments: $attachments, model: $composerModel, focused: $focused,
                           models: ["ChatGPT"], configuration: config, isGenerating: job != nil,
                           onSend: { submission in review(submission.text) },
                           onPassword: { focused = false; secure.capture = true },
                           onPhotos: { focused = false; secure.openPhoto = true; secure.capture = true },
                           onStop: { stop() }, canSubmit: { submission in canSubmit(submission) })
                .padding(.vertical, 6)
        }
    }
    var body: some View {
        NativeComposerHost(focused: focused, keyboardVisibilityChanged: keyboardVisibilityChanged) {
            transcript
        } composer: {
            composer
        } bottomBar: { EmptyView() }
        .toolbar {
            ToolbarItem(placement: .principal) {
                KelvinChatHeader(title: "Vault", connected: verified != nil) { focused = false; showConnection = true }
                    .disabled(state.busy || job != nil || pending != nil)
            }
        }
        .sheet(isPresented: $showConnection) {
            NavigationStack {
                ScrollView {
                    KelvinDirectSIWCCard(workspace: state.workspace, selectedModel: selected.map { "direct/" + $0 }, enabled: state.workspace != nil && job == nil && pending == nil && state.activeCount == 0, select: { model in
                        selected = model; showConnection = false; notice = ""
                    }, autoSelect: true).padding(KelvinDesign.pageInset)
                }.navigationTitle("ChatGPT").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showConnection = false } } }
            }.presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        .background(KelvinDesign.dashboardBackground.ignoresSafeArea())
        .task { selected = verified }
        .onChange(of: verified) { _, model in selected = model }
        .onDisappear { focused = false; keyboardVisibilityChanged(false); stop(); pending = nil; draft = ""; attachments = []; secure.reset() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { stop(); pending = nil; draft = ""; notice = ""; attachments = []; focused = false; secure.reset() }
        }
        .onChange(of: state.workspace) { _, _ in secure.reset(); draft = "" }
        .sheet(isPresented: $secure.capture) { SecureVaultCapture(flow: secure) }
        .sheet(item: $privateIntent) { intent in if let w = state.workspace { VaultIntentSheet(state: state, workspace: w, intent: intent) } }
        .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            NavigationStack {
                Form {
                    Section { Text("The reviewed text, safe context of this Vault conversation and relevant credential metadata may be sent to ChatGPT. Protected values never leave the Vault. Do not enter secrets in ordinary chat.").font(.subheadline) }
                    Section("Text to send") { Text(pending ?? "").textSelection(.enabled).privacySensitive() }
                }.navigationTitle("Review message").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pending = nil } }
                    ToolbarItem(placement: .confirmationAction) { Button("Send") { if let text = pending { pending = nil; send(text) } } }
                }
            }
        }
    }
    private func review(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!text.isEmpty || !secure.fields.isEmpty), text.utf8.count <= 2500 else { return }
        if !secure.fields.isEmpty { saveProtected(text); return }
        guard canCompose else { notice = "Check the ChatGPT connection first."; return }
        guard PassCloudPrivacy.permits(text, secrets: []) else { notice = "Protected text blocked. Use the key icon to manage secrets locally."; return }
        focused = false; pending = text
    }
    private func stop() { generation = UUID(); live.reset(); speech.stop(); job?.cancel(); job = nil }
    private func saveProtected(_ text: String) {
        guard job == nil, let w = state.workspace, let model = verified else { notice = "Check the ChatGPT connection first."; return }
        let id = UUID(); generation = id; notice = ""; focused = false; live.begin(id)
        job = Task { @MainActor in
            defer { if generation == id { job = nil; live.reset() } }
            do {
                var fields = secure.fields
                let metadata = try await state.classifyVaultCard(description: text, hint: secure.hint, labels: fields.map(\.label), stagedValues: fields.map(\.value), workspace: w, model: model, privateChat: true)
                try Task.checkCancellation(); guard generation == id else { return }
                if let question = metadata.question, !question.isEmpty {
                    try await state.appendVaultClarification(text, question: question, count: fields.count, stagedValues: fields.map(\.value), workspace: w, privateChat: true)
                    draft = ""; focused = true; return
                }
                guard let labels = metadata.fieldLabels, labels.count == fields.count else { throw KelvinError.invalidResponse }
                for index in fields.indices { fields[index].label = labels[index] }
                _ = try await state.saveVaultCard(workspace: w, metadata: metadata, fields: fields, description: text, privateChat: true)
                secure.clearDraft(); draft = ""
            } catch { if generation == id && !Task.isCancelled { notice = KelvinLanguage.text("Unable to save protected attachment. Retry.") } }
        }
    }
    private func send(_ text: String) {
        guard job == nil, let w = state.workspace, let model = selected, model == verified else { notice = "Check the ChatGPT connection first."; return }
        let id = UUID(); generation = id; notice = ""; draft = ""; live.begin(id); speech.stop()
        job = Task { @MainActor in
            defer { if generation == id { job = nil; live.reset() } }
            do {
                let route = try await state.vaultRoute(text, model: model, privateChat: true)
                try Task.checkCancellation(); guard generation == id else { return }
                switch route.action {
                case .chat:
                    let capture = PassResponseCapture()
                    let answer = try await state.vaultChatReply(text, model: model, workspace: w, requestID: id, onEvent: { event in capture.receive(event); Task { @MainActor in live.receive(event, id: id) } })
                    try Task.checkCancellation(); try await state.appendPrivateChat(text, answer: answer, workspace: w, info: capture.snapshot())
                case .search: _ = try await state.searchVaultCards(text, workspace: w, model: model, privateChat: true)
                case .correct: try await state.correctVaultCard(text, model: model, privateChat: true)
                case .capture: secure.capture = true
                case .note: privateIntent = .saveNote
                case .document: privateIntent = .saveDocument
                }
            } catch is CancellationError { }
            catch { if generation == id && !Task.isCancelled { notice = "Request blocked or failed. Check your text and connection."; draft = text } }
        }
    }
}
