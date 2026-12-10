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
                    if status.verified { Label("Verified", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                    else if busy { Text("Connecting securely…").font(.caption).foregroundStyle(.secondary) }
                    else { Text(LocalizedStringKey(account.connected ? "Account saved · test required" : "Sign in with your ChatGPT account")).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            LabeledContent("Connection") { Text("Direct · iPhone / iPad") }.font(.subheadline)
            if let email = account.email { LabeledContent("Account", value: email).font(.subheadline) }
            Text("Access and limits depend on your ChatGPT plan and eligibility.").font(.caption).foregroundStyle(.secondary)
            if !account.connected {
                Text("Sign in only on the official OpenAI page.").font(.caption).foregroundStyle(.secondary)
                KelvinPrimaryButton(title: "Continue with ChatGPT") { run(.signIn) }.disabled(!enabled || busy)
            } else {
                if !status.models.isEmpty {
                    Picker("Model", selection: $choice) { ForEach(status.models, id: \.self) { model in Text(String(model.dropFirst(7))).tag(model) } }.pickerStyle(.menu).disabled(busy || !enabled)
                }
                Button("Check connection & models") { run(.verify) }.kelvinGlass().disabled(!enabled || busy)
                if let model = status.confirmedModel, model == choice {
                    KelvinPrimaryButton(title: autoSelect ? "Use in Vault chat" : (selectedModel == "direct/" + model ? "Selected for text chat" : "Use in Kelvin chat")) { select(model) }.disabled(!enabled || busy)
                }
                Button("Sign in again") { run(.signIn) }.font(.subheadline).disabled(!enabled || busy)
                Button("Disconnect direct account", role: .destructive) { confirmDisconnect = true }.font(.subheadline).disabled(!enabled || busy)
            }
            if busy { HStack { ProgressView(); Text(LocalizedStringKey(account.connectionStage)).font(.caption.monospaced()) }; Button("Cancel", role: .cancel) { stop() }.kelvinGlass() }
            if !diagnostic.isEmpty {
                Text(diagnostic).font(.caption.monospaced()).textSelection(.enabled)
                Button("Copy diagnostics") { UIPasteboard.general.string = diagnostic }.font(.caption).kelvinGlass()
            }
            Text("Vault contents are never sent automatically. ChatGPT access depends on account eligibility.").font(.caption).foregroundStyle(.secondary)
        }.padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20))
            .background(KelvinSIWCWindowReader(anchor: windowAnchor).allowsHitTesting(false))
            .onAppear { refresh() }
            .onChange(of: workspace) { _, _ in stop() }
            .onDisappear { if !account.isBrowserPresenting { stop() } }
            .onChange(of: account.connectionStage) { _, _ in if !busy { refresh() } }
            .confirmationDialog("Disconnect direct account?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { run(.signOut) }; Button("Cancel", role: .cancel) {}
            } message: { Text("Remove this device's ChatGPT connection. Your conversations and Vault stay on this device.") }
    }
    private enum Operation { case signIn, verify, signOut }
    private func refresh() {
        status = account.status()
        if !status.models.contains(choice) { choice = status.model ?? status.models.first ?? "" }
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
    @ObservedObject private var account = PassSIWCAccount.shared
    @AppStorage("kelvin.ui.accent") private var accentName = "Black"
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @State private var draft = ""
    @State private var attachments: [ComposerAttachment] = []
    @State private var composerModel = 0
    @State private var selected: String?
    @State private var showConnection = false
    @State private var turns: [Turn] = []
    @State private var pending: String?
    @State private var privateIntent: VaultIntent?
    @StateObject private var secure = SecureVaultFlow()
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice = ""
    init(state: AppState, focused: Binding<Bool>, keyboardVisibilityChanged: @escaping (Bool) -> Void = { _ in }) { self.state = state; self._focused = focused; self.keyboardVisibilityChanged = keyboardVisibilityChanged }
    private struct Turn: Identifiable { let id = UUID(); let text: String; let user: Bool }
    private var verified: String? { account.status().confirmedModel }
    private var dnsUnavailable: Bool { notice.contains("DNS_LOOKUP_FAILED") }
    private var canCompose: Bool { state.workspace != nil && selected != nil && selected == verified && !showConnection && job == nil && pending == nil && state.activeCount == 0 }
    private var config: ComposerConfiguration {
        var c = ComposerConfiguration()
        c.placeholder = KelvinLanguage.text("Message Vault", locale: locale)
        c.accent = KelvinDesign.accent(accentName)
        c.useLiquidGlass = true; c.sendForeground = KelvinDesign.accentLabel(accentName)
        c.lightSurface = KelvinDesign.surface; c.darkSurface = KelvinDesign.surface
        c.showCamera = false; c.showPhotos = true; c.photoTitle = KelvinLanguage.text("Protected photo", locale: locale); c.hasProtectedAttachment = !secure.fields.isEmpty; c.showFiles = false; c.showPlugins = false; c.showPassword = true; c.passwordTitle = KelvinLanguage.text("Password", locale: locale)
        c.showMicrophone = false; c.showModel = false
        c.privateInput = true; c.clearOnSend = false; c.inputLocked = job != nil || pending != nil || state.busy || secure.searching || state.workspace == nil
        c.sendTitle = KelvinLanguage.text("Send", locale: locale); c.stopTitle = KelvinLanguage.text("Stop", locale: locale); c.closeTitle = KelvinLanguage.text("Close", locale: locale)
        return c
    }
    var body: some View {
        NativeComposerHost(focused: focused, keyboardVisibilityChanged: keyboardVisibilityChanged) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if turns.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Image(systemName: "lock.shield").font(.system(size: 38, weight: .light)).padding(.bottom, 8)
                                Text("Your private assistant.").font(.largeTitle.weight(.semibold)).tracking(-1)
                                Text("Chat with ChatGPT. Your passwords, access keys and documents stay in Vault storage.").font(.subheadline).foregroundStyle(.secondary)
                            }.padding(.vertical, 16)
                        }
                        if verified == nil || selected == nil || showConnection {
                            KelvinDirectSIWCCard(workspace: state.workspace, selectedModel: selected.map { "direct/" + $0 }, enabled: state.workspace != nil && job == nil && pending == nil && state.activeCount == 0, select: { model in
                                selected = model; showConnection = false; notice = ""
                            }, autoSelect: true)
                        } else {
                            Button { focused = false; showConnection = true } label: {
                                HStack(spacing: 10) {
                                    Image("PassChatGPTMark").resizable().scaledToFit().frame(width: 24, height: 24)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("ChatGPT").font(.headline)
                                        Text(String((selected ?? "").dropFirst(7))).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: dnsUnavailable ? "exclamationmark.circle.fill" : "checkmark.circle.fill").foregroundStyle(dnsUnavailable ? Color.orange : Color.green)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }.padding(14).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 22))
                            }.buttonStyle(.plain).disabled(job != nil || pending != nil)
                        }
                        ForEach(turns) { turn in
                            HStack(alignment: .top) {
                                if turn.user { Spacer(minLength: 34) }
                                if turn.user { Text(turn.text).font(.body).textSelection(.enabled).padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20)) } else { KelvinAnswer(text: turn.text) }
                                if !turn.user { Spacer(minLength: 16) }
                            }.privacySensitive()
                        }
                        SecureVaultResults(state: state, flow: secure)
                        if job != nil { HStack { ProgressView(); Text("Waiting for ChatGPT…").foregroundStyle(.secondary) }.font(.subheadline) }
                        if !notice.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                if dnsUnavailable {
                                    Text("ChatGPT is signed in, but the network cannot resolve api.openai.com. Try another network and send again. No new sign-in is needed.").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Text(notice).font(.caption.monospaced()).textSelection(.enabled)
                                Button("Copy diagnostics") { UIPasteboard.general.string = notice }.font(.caption)
                            }
                        }
                        Color.clear.frame(height: 1).id("vault-chat-bottom")
                    }.padding(.horizontal, KelvinDesign.pageInset).padding(.vertical, 12).frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .center)
                }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
                .onChange(of: secure.results.count) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("vault-chat-bottom", anchor: .bottom) } }
                .onChange(of: turns.count) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("vault-chat-bottom", anchor: .bottom) } }
            }
        } composer: {
            VStack(spacing: 4) {
            SecureVaultAttachmentChip(flow: secure)
            if verified == nil { Text("Connect ChatGPT to send messages.").font(.caption).foregroundStyle(.secondary).padding(.horizontal) }
            NativeComposer(text: $draft, attachments: $attachments, model: $composerModel, focused: $focused,
                           models: ["ChatGPT"], configuration: config, isGenerating: job != nil,
                           onSend: { submission in review(submission.text) }, onPassword: { focused = false; secure.capture = true }, onPhotos: { focused = false; secure.openPhoto = true; secure.capture = true }, onStop: { stop() },
                           canSubmit: { submission in (!secure.searching && !state.busy && (canCompose || (state.workspace != nil && job == nil && (VaultIntent.detect(submission.text) != nil || !secure.fields.isEmpty)))) && submission.attachments.isEmpty && (!submission.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !secure.fields.isEmpty) && submission.text.utf8.count <= 2500 })
                .padding(.vertical, 6)
            }
        } bottomBar: { EmptyView() }
        .background(KelvinDesign.dashboardBackground.ignoresSafeArea())
        .task { if selected == nil { selected = verified } }
        .onDisappear { focused = false; keyboardVisibilityChanged(false); stop(); pending = nil; draft = ""; attachments = []; secure.reset() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { stop(); pending = nil; draft = ""; turns = []; notice = ""; attachments = []; focused = false; secure.reset() }
        }
        .onChange(of: state.workspace) { _, _ in secure.reset(); turns = []; draft = "" }
        .sheet(isPresented: $secure.capture) { SecureVaultCapture(flow: secure) }
        .sheet(isPresented: $secure.review) { if let w = state.workspace { SecureVaultReview(state: state, flow: secure, workspace: w, model: verified) } }
        .sheet(item: $privateIntent) { intent in if let w = state.workspace { VaultIntentSheet(state: state, workspace: w, intent: intent) } }
        .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            NavigationStack {
                Form {
                    Section { Text("Only the reviewed text below will be sent to OpenAI. Do not include passwords, recovery phrases, personal information or access tokens. Vault items and previous messages are not shared automatically.").font(.subheadline) }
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
        if !secure.fields.isEmpty { draft = ""; focused = false; secure.prepare(text); return }
        if let intent = VaultIntent.detect(text) { draft = ""; focused = false; if intent == .browse { secure.search(text, state: state, model: verified) } else if intent == .savePassword || intent == .saveAccess { secure.capture = true } else { privateIntent = intent }; return }
        guard canCompose else { return }
        guard PassCloudPrivacy.permits(text, secrets: []) && VaultIntent.detect(text) == nil else { notice = "Protected text blocked. Use the key icon to manage secrets locally."; return }
        focused = false; pending = text
    }
    private func stop() { generation = UUID(); job?.cancel(); job = nil }
    private func send(_ text: String) {
        guard job == nil, let w = state.workspace, let model = selected, model == verified else { notice = "Check the ChatGPT connection first."; return }
        let id = UUID(); generation = id; notice = ""
        let outgoing = Turn(text: text, user: true)
        draft = ""; turns.append(outgoing)
        job = Task { @MainActor in
            defer { if generation == id { job = nil } }
            do {
                let answer = try await state.vaultChatReply(text, model: model, workspace: w, requestID: id)
                try Task.checkCancellation(); guard generation == id, state.workspace == w else { return }
                turns.append(Turn(text: answer, user: false))
            } catch is CancellationError { }
            catch {
                guard generation == id, !Task.isCancelled, state.workspace == w else { return }
                notice = (error as? KelvinDirectSIWCFailure)?.errorDescription ?? "Request blocked or failed. Check your text and connection."
                // DNS failed before HTTP: return the unsent message to the composer,
                // rather than duplicating its bubble on an explicit retry.
                if (error as? KelvinDirectSIWCFailure)?.error.code == "DNS_LOOKUP_FAILED" {
                    turns.removeAll { $0.id == outgoing.id }
                }
                // Preserve the user's draft for explicit retry.
                draft = text
            }
        }
    }
}
