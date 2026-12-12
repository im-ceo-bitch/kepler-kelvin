import SwiftUI
import UIKit
import NativeComposerKit
import KelvinRichResponses
import UniformTypeIdentifiers
import ImageIO
import QuickLook
import Photos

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
            if busy || account.isRestoring {
                VStack(spacing: 10) { ProgressView().controlSize(.large); Text("Connecting ChatGPT").font(.headline); Text("Checking your account and available models…").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }.frame(maxWidth: .infinity).padding(.vertical, 18)
                if busy { Button("Cancel", role: .cancel) { stop() }.kelvinGlass() }
            }
            if !diagnostic.isEmpty {
                DisclosureGroup("Connection diagnostics") {
                    Text(diagnostic).font(.caption.monospaced()).textSelection(.enabled)
                    Button("Copy diagnostics") { UIPasteboard.general.string = diagnostic }.font(.caption).kelvinGlass()
                }.font(.subheadline)
            }
            Text("Go, Plus, Pro, Business and Enterprise may offer broader access. Free accounts may be harder to connect. Availability depends on eligibility and account settings; a paid plan does not guarantee connection. Your local files stay on this device.").font(.caption).foregroundStyle(.secondary)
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
                    try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel")); try Task.checkCancellation()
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
    @State private var cardTitle = ""
    @State private var documents: [VaultDocumentSummary] = []
    @State private var preview: VaultDocument?
    @State private var savingFiles = false
    @State private var visibleCount = 40
    @State private var attachments: [ComposerAttachment] = []
    @State private var composerModel = 0
    @State private var selected: String?
    @State private var showConnection = false
    @State private var showLocalSearch = false
    @State private var localQuery = ""
    @State private var localCredentials: [VaultItemSummary] = []
    @State private var pendingLocalPreview: VaultDocumentSummary?
    @State private var pending: String?
    @State private var privateIntent: VaultIntent?
    @StateObject private var secure = SecureVaultFlow()
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var live = KelvinLiveReply()
    @State private var speech = KelvinAnswerSpeech()
    @State private var notice = ""
    init(state: AppState, focused: Binding<Bool>, keyboardVisibilityChanged: @escaping (Bool) -> Void = { _ in }, openStorage: @escaping (KelvinVaultCategory) -> Void) { self.state = state; self._focused = focused; self.keyboardVisibilityChanged = keyboardVisibilityChanged; self.openStorage = openStorage }
    private var verified: String? { state.passOfflineMode ? nil : account.status().confirmedModel }
    private var matchingLocalCredentials: [VaultItemSummary] {
        localCredentials.filter { item in localQuery.isEmpty || LocalVaultIntelligence.score(localQuery, [item.title, item.serviceName ?? "", item.projectName ?? "", item.purpose ?? "", item.kind.rawValue] + item.fields.map(\.label)) > 0 }
    }
    private var dnsUnavailable: Bool { notice.contains("DNS_LOOKUP_FAILED") }
    private var canCompose: Bool { state.workspace != nil && selected != nil && selected == verified && !showConnection && job == nil && pending == nil && state.activeCount == 0 }
    private var config: ComposerConfiguration {
        var c = ComposerConfiguration()
        c.localize = { KelvinLanguage.text($0, locale: locale) }
        c.placeholder = KelvinLanguage.text("Add to Vault…", locale: locale)
        c.accent = KelvinDesign.accent(accentName)
        c.useLiquidGlass = true; c.useStableChatDock = true; c.attachmentTitle = KelvinLanguage.text("Attachments", locale: locale); c.sendForeground = KelvinDesign.accentLabel(accentName)
        c.lightSurface = KelvinDesign.surface; c.darkSurface = KelvinDesign.surface
        c.inlineAttachmentMenu = true; c.showCamera = secure.fields.isEmpty; c.builtInCamera = true; c.compactCamera = true; c.showPhotos = secure.fields.isEmpty; c.showFiles = secure.fields.isEmpty; c.showPlugins = false; c.showPassword = attachments.isEmpty; c.passwordTitle = KelvinLanguage.text("Password", locale: locale); c.hasProtectedAttachment = !secure.fields.isEmpty
        c.cameraTitle = KelvinLanguage.text("Camera", locale: locale); c.photoTitle = KelvinLanguage.text("Photos", locale: locale); c.fileTitle = KelvinLanguage.text("Files", locale: locale)
        c.importLimits = ComposerImportLimits(maxCount: 10, maxItemBytes: VaultDocument.maximumBytes, maxTotalBytes: 100 * 1024 * 1024)
        c.showMicrophone = false; c.showModel = false
        c.privateInput = true; c.clearOnSend = false; c.inputLocked = savingFiles || job != nil || pending != nil || state.busy || state.workspace == nil
        c.sendTitle = KelvinLanguage.text("Send", locale: locale); c.stopTitle = KelvinLanguage.text("Stop", locale: locale); c.closeTitle = KelvinLanguage.text("Close", locale: locale)
        return c
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "lock.shield.fill").font(.system(size: 34, weight: .medium))
                Text("Private intelligence.").font(.title.weight(.semibold))
                Text("Passwords, access keys and file contents are protected in your Vault. External AI does not receive protected values or file contents.")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.78))
                Text("Only the message you explicitly approve is sent to ChatGPT. Vault metadata and previous Vault messages stay out of model requests.")
                    .font(.caption).foregroundStyle(.white.opacity(0.72))
                if state.vaultCloudEnabled { Text("Encrypted Vault sync is enabled. It is separate from ChatGPT.").font(.caption).foregroundStyle(.white.opacity(0.72)) }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.white)
                .background(Color.black, in: RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous))
                .accessibilityIdentifier("kelvin.pass.welcome")
            VStack(alignment: .leading, spacing: 12) {
                Image("PassChatGPTMark").resizable().scaledToFit().frame(width: 36, height: 36)
                Text(LocalizedStringKey(verified == nil ? "Connect your intelligence" : "ChatGPT connected")).font(.title3.weight(.semibold))
                if let model = verified {
                    Label(model.hasPrefix("openai/") ? String(model.dropFirst(7)) : model, systemImage: "checkmark.circle.fill")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("Connect ChatGPT for reviewed messages. You can save files and notes without AI.").font(.subheadline).foregroundStyle(.secondary)
                }
                KelvinPrimaryButton(title: verified != nil || account.connected ? "Connection settings" : "Continue with ChatGPT") {
                    focused = false; showConnection = true
                }.disabled(state.workspace == nil || state.busy || job != nil || pending != nil || savingFiles)
                Text("Vault works without AI.").font(.caption).foregroundStyle(.secondary)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous))
                .accessibilityIdentifier("kelvin.pass.connection")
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
            if let w = state.workspace, let ids = turn.vaultDocumentIDs {
                ForEach(ids, id: \.self) { id in
                    if let document = documents.first(where: { $0.id == id }) {
                        KelvinPassDocumentCard(state: state, workspace: w, document: document) { open(document, workspace: w) }
                    } else { Text("File unavailable").font(.caption).foregroundStyle(.secondary) }
                }
            }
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
    private enum TimelineEntry: Identifiable {
        case message(Message), document(VaultDocumentSummary)
        var id: String { switch self { case .message(let m): return "message-" + m.id.uuidString; case .document(let d): return "document-" + d.id.uuidString } }
        var date: Date { switch self { case .message(let m): return m.date; case .document(let d): return d.createdAt } }
    }
    private var timeline: [TimelineEntry] {
        (state.vaultMessages.map(TimelineEntry.message) + documents.map(TimelineEntry.document)).sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
    }
    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if timeline.isEmpty { welcome }
                    if timeline.count > visibleCount {
                        Button("Load older items") {
                            let anchor = timeline.suffix(visibleCount).first?.id
                            visibleCount += 40
                            if let anchor { DispatchQueue.main.async { proxy.scrollTo(anchor, anchor: .top) } }
                        }.frame(maxWidth: .infinity).font(.caption)
                    }
                    ForEach(Array(timeline.suffix(visibleCount))) { entry in
                        switch entry {
                        case .message(let turn): messageRow(turn).id(entry.id)
                        case .document(let document):
                            if let w = state.workspace {
                                KelvinPassDocumentCard(state: state, workspace: w, document: document) { open(document, workspace: w) }.id(entry.id)
                            }
                        }
                    }
                    if savingFiles { HStack { ProgressView(); Text("Saving privately…").font(.subheadline).foregroundStyle(.secondary) } }
                    if job != nil { KelvinLiveReplyRow(live: live) }
                    if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary) }
                    Color.clear.frame(height: 1).id("vault-chat-bottom")
                }.padding(.horizontal, KelvinDesign.pageInset).padding(.top, 18).padding(.bottom, 24)
                    .frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .center)
            }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
                .onChange(of: timeline.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("vault-chat-bottom", anchor: .bottom) }
                }
        }
    }
    private func canSubmit(_ submission: ComposerSubmission) -> Bool {
        let hasText = !submission.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return state.workspace != nil && state.vaultAuthorized && !state.busy && job == nil && !savingFiles && pending == nil && !showConnection && (hasText || !submission.attachments.isEmpty || !secure.fields.isEmpty) && submission.text.utf8.count <= 2500 && cardTitle.utf8.count <= 1000
    }
    private var composer: some View {
        VStack(spacing: 4) {
            SecureVaultAttachmentChip(flow: secure)
            if !attachments.isEmpty {
                TextField("Title (optional)", text: $cardTitle)
                    .textInputAutocapitalization(.sentences).privacySensitive().padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 16)).padding(.horizontal, 20).disabled(savingFiles)
            }
            if verified == nil { Text("Offline · stored on device").font(.caption).foregroundStyle(.secondary).padding(.horizontal) }
            NativeComposer(text: $draft, attachments: $attachments, model: $composerModel, focused: $focused,
                           models: ["ChatGPT"], configuration: config, isGenerating: job != nil,
                           onSend: { submission in
                               if !submission.attachments.isEmpty { saveAttachments(submission) }
                               else { review(submission.text) }
                           },
                           onPassword: { focused = false; secure.capture = true },
                           onStop: { stop() }, canSubmit: { submission in canSubmit(submission) })
                .padding(.vertical, 6)
        }.background(KelvinDesign.dashboardBackground)
    }
    private func reloadDocuments() async {
        guard let w = state.workspace else { documents = []; return }
        do { let result = try await state.loadPassDocuments(workspace: w); if !Task.isCancelled, state.workspace == w { documents = result } }
        catch is CancellationError {} catch { if state.workspace == w { notice = "Unable to load private files." } }
    }
    private func open(_ document: VaultDocumentSummary, workspace w: UUID) {
        focused = false
        Task { @MainActor in
            do { let value = try await state.loadPassDocument(document.id, workspace: w); if scenePhase == .active, state.workspace == w { preview = value } }
            catch { notice = "Unable to open private file." }
        }
    }
    private func saveAttachments(_ submission: ComposerSubmission) {
        guard let w = state.workspace, !savingFiles, secure.fields.isEmpty else { return }
        let heading = cardTitle, caption = submission.text
        savingFiles = true; focused = false; notice = ""
        Task { @MainActor in
            defer { savingFiles = false }
            do {
                let values = try submission.attachments.map { attachment -> VaultDocument in
                    let source = CGImageSourceCreateWithData(attachment.data as CFData, nil)
                    let imageType = source.flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) }
                    let ext = (attachment.name as NSString).pathExtension
                    let type = imageType ?? UTType(filenameExtension: ext) ?? .data
                    var name = attachment.name
                    if ext.isEmpty, let suffix = type.preferredFilenameExtension { name += "." + suffix }
                    return try VaultDocument(workspace: w, title: name, mediaType: type.preferredMIMEType ?? "application/octet-stream", bytes: attachment.data, cardTitle: heading, caption: caption)
                }
                try await state.savePassDocuments(values, workspace: w)
                if state.workspace == w { attachments = []; draft = ""; cardTitle = ""; await reloadDocuments() }
                // Save completes before optional local categorization; failures never delete the file.
                if state.documentIntelligenceEnabled {
                    do { try await state.organizePassDocuments(Set(values.map(\.id)), workspace: w); await reloadDocuments() }
                    catch { notice = KelvinLanguage.text("Files saved locally. Local organization unavailable.") }
                }
            } catch { notice = KelvinLanguage.text("Could not save files. Check available storage and the 50 MB per-file limit.") }
        }
    }
    var body: some View {
        NativeComposerHost(focused: focused, keyboardVisibilityChanged: keyboardVisibilityChanged) {
            transcript
        } composer: {
            composer
        } bottomBar: { EmptyView() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { focused = false; localQuery = ""; showLocalSearch = true } label: { Label("Search Vault", systemImage: "magnifyingglass") }
                    if account.status().confirmedModel != nil {
                        Button { state.setPassOfflineMode(!state.passOfflineMode) } label: { Label(LocalizedStringKey(state.passOfflineMode ? "Use ChatGPT" : "Use offline mode"), systemImage: state.passOfflineMode ? "sparkles" : "wifi.slash") }
                    }
                    if state.documentIntelligenceEnabled {
                        Button { organizeExisting() } label: { Label("Organize files on device", systemImage: "sparkles") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }.disabled(state.workspace == nil || state.busy || job != nil || savingFiles)
            }
            ToolbarItem(placement: .principal) {
                KelvinChatHeader(title: "Kelvin Pass", connected: verified != nil) { focused = false; showConnection = true }
                    .disabled(state.busy || job != nil || pending != nil)
            }
        }
        .sheet(isPresented: $showLocalSearch, onDismiss: {
            localCredentials = []; if let document = pendingLocalPreview, let w = state.workspace { pendingLocalPreview = nil; open(document, workspace: w) }
        }) {
            NavigationStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(matchingLocalCredentials) { item in
                            SecureVaultNativeCard(state: state, item: item)
                        }
                        if let w = state.workspace {
                            ForEach(documents.filter { $0.matches(localQuery) }) { document in
                                KelvinPassDocumentCard(state: state, workspace: w, document: document) { pendingLocalPreview = document; showLocalSearch = false }
                            }
                        }
                    }.padding(16)
                }.searchable(text: $localQuery, prompt: Text("Search on device"))
                    .task { if let w = state.workspace { localCredentials = (try? await state.listVaultItems(workspace: w)) ?? [] } }
                    .navigationTitle("Search Vault").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showLocalSearch = false } } }
            }.privacySensitive()
        }
        .sheet(isPresented: $showConnection) {
            NavigationStack {
                ScrollView {
                    KelvinDirectSIWCCard(workspace: state.workspace, selectedModel: selected.map { "direct/" + $0 }, enabled: state.workspace != nil && job == nil && pending == nil && state.activeCount == 0, select: { model in
                        state.setPassOfflineMode(false); selected = model; showConnection = false; notice = ""
                    }, autoSelect: true).padding(KelvinDesign.pageInset)
                }.navigationTitle("ChatGPT").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showConnection = false } } }
            }.presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        .background(KelvinDesign.dashboardBackground.ignoresSafeArea())
        .toolbarBackground(KelvinDesign.dashboardBackground, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task { selected = verified; await reloadDocuments() }
        .onChange(of: state.vaultDocumentGeneration) { _, _ in Task { await reloadDocuments() } }
        .fullScreenCover(item: $preview) { document in KelvinPassDocumentViewer(document: document) }
        .onChange(of: verified) { _, model in selected = model }
        .onChange(of: locale.identifier) { _, _ in speech.stop() }
        .onDisappear { focused = false; keyboardVisibilityChanged(false) }
        .onChange(of: attachments.count) { _, count in if count == 0 && !savingFiles { cardTitle = "" } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { stop(); pending = nil; pendingLocalPreview = nil; localCredentials = []; showLocalSearch = false; draft = ""; cardTitle = ""; preview = nil; documents = []; notice = ""; attachments = []; focused = false; secure.reset() } else if phase == .active { Task { await reloadDocuments() } }
        }
        .onChange(of: state.workspace) { _, _ in secure.reset(); draft = ""; cardTitle = ""; attachments = []; preview = nil; documents = []; visibleCount = 40; Task { await reloadDocuments() } }
        .sheet(isPresented: $secure.capture) { SecureVaultCapture(flow: secure) }
        .sheet(item: $privateIntent) { intent in if let w = state.workspace { VaultIntentSheet(state: state, workspace: w, intent: intent) } }
        .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            NavigationStack {
                Form {
                    Section { Text("Only the reviewed text below will be sent to OpenAI. Do not include passwords, recovery phrases, personal information or access tokens. Vault items and previous messages are not shared automatically.").font(.subheadline) }
                    Section("Text to send") { Text(pending ?? "").textSelection(.enabled).privacySensitive() }
                    Section { Button("Search Vault on device") { if let text = pending { pending = nil; searchLocally(text) } }; Button("Save as private note") { if let text = pending { pending = nil; saveOfflineNote(text) } } }
                }.navigationTitle("Review message").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pending = nil } }
                    ToolbarItem(placement: .confirmationAction) { Button("Send") { if let text = pending { pending = nil; send(text) } } }
                }
            }
        }
    }
    private func organizeExisting() {
        guard job == nil, let w = state.workspace else { return }
        job = Task { @MainActor in
            defer { job = nil }
            do { try await state.organizePassDocuments(workspace: w); await reloadDocuments(); notice = KelvinLanguage.text("File organization complete.") }
            catch { if !Task.isCancelled { notice = KelvinLanguage.text("Local organization unavailable. Your files remain saved.") } }
        }
    }
    private func review(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!text.isEmpty || !secure.fields.isEmpty), text.utf8.count <= 2500 else { return }
        if !secure.fields.isEmpty { saveProtected(text); return }
        // Local actions are resolved before any network review; no provider sees the query.
        switch LocalVaultIntelligence.route(text) {
        case .search: searchLocally(text); return
        case .correct: focused = false; privateIntent = .browse; return
        case .capture: secure.capture = true; return
        case .note: privateIntent = .saveNote; return
        case .document: privateIntent = .saveDocument; return
        case .chat: break
        }
        if verified == nil { saveOfflineNote(text); return }
        guard canCompose else { notice = KelvinLanguage.text("Check the ChatGPT connection first."); return }
        focused = false; pending = text
    }
    private func searchLocally(_ text: String) {
        guard job == nil, let w = state.workspace else { return }
        focused = false; notice = ""
        job = Task { @MainActor in
            defer { job = nil }
            do { try await state.searchPassVault(text, workspace: w, model: nil); draft = "" }
            catch { if !Task.isCancelled { notice = KelvinLanguage.text("Local search failed.") } }
        }
    }
    private func stop() { generation = UUID(); live.reset(); speech.stop(); job?.cancel(); job = nil }
    private func saveOfflineNote(_ text: String) {
        guard let w = state.workspace, !text.isEmpty, job == nil else { return }
        focused = false; notice = ""
        job = Task { @MainActor in
            defer { job = nil }
            do {
                var metadata = VaultCardMetadata(); metadata.title = KelvinLanguage.text("Secure note"); metadata.kind = VaultItem.Kind.secureNote.rawValue
                _ = try await state.saveVaultCard(workspace: w, metadata: metadata, fields: [.init(label: "Secure note", value: text)], description: "", privateChat: true)
                draft = ""
            } catch { notice = "Unable to save note." }
        }
    }
    private func saveProtected(_ text: String) {
        guard job == nil, let w = state.workspace else { return }
        let id = UUID(); generation = id; notice = ""; focused = false; live.begin(id)
        job = Task { @MainActor in
            defer { if generation == id { job = nil; live.reset() } }
            do {
                var fields = secure.fields
                let metadata = try await state.classifyVaultCard(description: text, hint: secure.hint, labels: fields.map(\.label), stagedValues: fields.map(\.value), workspace: w, model: nil, privateChat: true)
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
        guard job == nil, let w = state.workspace, let model = selected, model == verified else { notice = KelvinLanguage.text("Check the ChatGPT connection first."); return }
        let id = UUID(); generation = id; notice = ""; draft = ""; live.begin(id); speech.stop()
        job = Task { @MainActor in
            defer { if generation == id { job = nil; live.reset() } }
            do {
                let capture = PassResponseCapture()
                let answer = try await state.vaultChatReply(text, model: model, workspace: w, requestID: id, onEvent: { event in capture.receive(event); Task { @MainActor in live.receive(event, id: id) } })
                try Task.checkCancellation(); try await state.appendPrivateChat(text, answer: answer, workspace: w, info: capture.snapshot())
            } catch is CancellationError { }
            catch { if generation == id && !Task.isCancelled { notice = KelvinLanguage.text("Request blocked or failed. Check your text and connection."); draft = text } }
        }
    }
}

// Local-only attachment cards. Neither file bytes nor metadata enter model history.
@MainActor private struct KelvinPassDocumentCard: View {
    @ObservedObject var state: AppState
    let workspace: UUID
    let document: VaultDocumentSummary
    let open: () -> Void
    @State private var thumbnail: UIImage?
    private var isImage: Bool { document.mediaType.hasPrefix("image/") }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title = document.cardTitle, !title.isEmpty { Text(title).font(.title3.weight(.semibold)) }
            Button(action: open) {
                if isImage {
                    Group {
                        if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFit().frame(maxWidth: .infinity) }
                        else { VStack(spacing: 10) { Image(systemName: "photo").font(.largeTitle); Text(document.title).font(.headline) }.frame(maxWidth: .infinity, minHeight: 130) }
                    }.clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                } else {
                    HStack(spacing: 14) {
                        Image(systemName: document.title.lowercased().hasSuffix(".zip") ? "doc.zipper" : "doc.fill").font(.system(size: 30, weight: .regular)).frame(width: 54, height: 62).background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: 13))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(document.title).font(.system(size: 18, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                            KelvinLocalizedByteCount(bytes: Int64(document.byteCount)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4); Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.buttonStyle(.plain).accessibilityLabel(Text(document.title))
            if let caption = document.caption, !caption.isEmpty { Text(caption).font(.body).fixedSize(horizontal: false, vertical: true) }
            Text(KelvinLanguage.text(document.resolvedCategory.rawValue.capitalized)).font(.caption).foregroundStyle(.secondary)
            HStack { Label("Stored on this device", systemImage: "checkmark.shield"); Spacer(); KelvinLocalizedDate(date: document.createdAt) }.font(.caption2).foregroundStyle(.secondary)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous)).privacySensitive()
        .task(id: document.id) {
            guard isImage, thumbnail == nil else { return }
            if let record = try? await state.loadPassDocument(document.id, workspace: workspace), !Task.isCancelled {
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600, kCGImageSourceShouldCacheImmediately: true]
                if let source = CGImageSourceCreateWithData(record.bytes as CFData, nil), let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { thumbnail = UIImage(cgImage: cg) }
            }
        }
        .onDisappear { thumbnail = nil }
        .contextMenu {
            Menu("Category") {
                ForEach(VaultDocumentCategory.allCases, id: \.self) { category in
                    Button(KelvinLanguage.text(category.rawValue.capitalized)) { Task { do { try await state.setPassDocumentCategory(document.id, workspace: workspace, category: category) } catch { state.status = KelvinLanguage.text("Unable to update category.") } } }
                }
            }
        }
    }
}

// Decrypted copies are created only while viewing/exporting. The encrypted original is untouched.
@MainActor struct KelvinPassDocumentViewer: View {
    let document: VaultDocument
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var copyURL: URL?
    @State private var export = false
    @State private var sharing = false
    @State private var notice = ""
    @State private var zoom: CGFloat = 1
    @State private var previousZoom: CGFloat = 1
    @State private var preparing = true
    private var image: UIImage? { document.mediaType.hasPrefix("image/") ? UIImage(data: document.bytes) : nil }
    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    GeometryReader { geo in
                        ScrollView([.horizontal, .vertical], showsIndicators: false) {
                            Image(uiImage: image).resizable().scaledToFit().frame(width: geo.size.width * zoom, height: geo.size.height * zoom).frame(minWidth: geo.size.width, minHeight: geo.size.height)
                                .gesture(MagnifyGesture().onChanged { value in zoom = min(4, max(1, previousZoom * value.magnification)) }.onEnded { _ in previousZoom = zoom })
                                .onTapGesture(count: 2) { withAnimation(.easeInOut(duration: 0.2)) { zoom = zoom == 1 ? 2 : 1; previousZoom = zoom } }
                        }.background(.black)
                    }
                } else if let url = copyURL, QLPreviewController.canPreview(url as NSURL) {
                    KelvinPassQuickLook(url: url)
                } else if preparing {
                    ProgressView()
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: document.title.lowercased().hasSuffix(".zip") ? "doc.zipper" : "doc.fill").font(.system(size: 70, weight: .light)).foregroundStyle(.secondary)
                        Text(document.title).font(.headline).multilineTextAlignment(.center)
                        KelvinLocalizedByteCount(bytes: Int64(document.bytes.count)).font(.subheadline).foregroundStyle(.secondary)
                        Text("Preview unavailable. You can save or share the original file.").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.padding(24)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).privacySensitive()
                .navigationTitle(document.title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close") }
                    ToolbarItem(placement: .topBarTrailing) {
                        if image != nil { Button { saveImage() } label: { Image(systemName: "square.and.arrow.down") }.accessibilityLabel("Save image") }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { prepareExport(share: false) } label: { Label("Save to Files", systemImage: "square.and.arrow.down") }
                            Button { prepareExport(share: true) } label: { Label("Share a copy", systemImage: "square.and.arrow.up") }
                        } label: { Image(systemName: "ellipsis") }.accessibilityLabel("File actions")
                    }
                }
                .toolbarBackground(image != nil ? Color.black : KelvinDesign.background, for: .navigationBar)
                .toolbarColorScheme(image != nil ? .dark : nil, for: .navigationBar)
                .background(image != nil ? Color.black : KelvinDesign.background)
        }
        .task {
            if image == nil && copyURL == nil { do { copyURL = try makeCopy() } catch { notice = "Unable to prepare file preview." } }
            preparing = false
        }
        .overlay { if phase != .active { KelvinDesign.background.ignoresSafeArea() } }
        .sheet(isPresented: $export) { if let url = copyURL { KelvinPassExportPicker(url: url) } }
        .sheet(isPresented: $sharing) { if let url = copyURL { KelvinPassShareSheet(url: url) } }
        .alert("Kelvin Pass", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) { Button("OK") { notice = "" } } message: { Text(notice) }
        .onChange(of: phase) { _, value in if value == .background { cleanup(); dismiss() } }
        .onDisappear { cleanup() }
    }
    private func prepareExport(share: Bool) {
        do {
            if copyURL == nil { copyURL = try makeCopy() }
            if share { sharing = true } else { export = true }
        } catch { notice = "Unable to prepare file preview." }
    }
    private func makeCopy() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KelvinPassPreview", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        let filename = (document.title as NSString).lastPathComponent
        guard !filename.isEmpty, filename != ".", filename != "..", filename == document.title else { throw KelvinError.invalidInput }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(filename, isDirectory: false)
        do { try document.bytes.write(to: url, options: [.atomic, .completeFileProtection]); return url }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
    }
    private func cleanup() { if let copyURL { try? FileManager.default.removeItem(at: copyURL.deletingLastPathComponent()) }; copyURL = nil }
    private func saveImage() {
        Task { @MainActor in
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { notice = "Allow Photos access to save a copy."; return }
            do {
                let data = document.bytes
                try await PHPhotoLibrary.shared().performChanges { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }
                notice = "Image saved."
            } catch { notice = "Unable to save image." }
        }
    }
}
@MainActor private struct KelvinPassQuickLook: UIViewControllerRepresentable {
    let url: URL
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
    func makeCoordinator() -> Coordinator { Coordinator(url) }
    func makeUIViewController(context: Context) -> QLPreviewController { let controller = QLPreviewController(); controller.dataSource = context.coordinator; return controller }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}
@MainActor private struct KelvinPassExportPicker: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController { UIDocumentPickerViewController(forExporting: [url], asCopy: true) }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
@MainActor private struct KelvinPassShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
