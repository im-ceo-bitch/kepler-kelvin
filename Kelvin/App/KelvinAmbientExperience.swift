import SwiftUI
import KelvinPassKit
import Combine
import UIKit
import Speech
import NativeComposerKit

// This is intentionally scoped to Kelvin's own scene. It never attempts to draw
// over SpringBoard, change the real notch, or impersonate a system Siri surface.
@MainActor struct KelvinAmbientExperience: View {
    @ObservedObject var state: AppState
    @ObservedObject private var account = PassSIWCAccount.shared
    let initialMode: KelvinQuickMode
    let close: () -> Void
    let continueChat: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale
    @AppStorage("kelvin.ui.accent") private var accentName = "Black"
    @State private var character = KelvinFormaCatalog.presets[0]
    @State private var mode: KelvinQuickMode = .chat
    @State private var authenticated = false
    @State private var presented = false
    @State private var draft = ""
    @State private var review: String?
    @State private var answer = ""
    @State private var title = ""
    @State private var login = ""
    @State private var secret = ""
    @State private var receipt = false
    @State private var notice = ""
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var attachments: [ComposerAttachment] = []
    @State private var composerModel = 0
    @State private var composerFocused = false
    @FocusState private var entryFocus: EntryField?
    @State private var listening = false
    @State private var voiceLevel: Double = 0
    @StateObject private var speech = KelvinAnswerSpeech()
    private enum EntryField: Hashable { case title, login, secret }
    private var accent: Color { accentName == "Black" ? KelvinDesign.amethyst : KelvinDesign.accent(accentName) }
    private var formaState: KelvinFormaState {
        if !notice.isEmpty { return .alert }
        if speech.speaking != nil { return .speaking }
        if listening { return .listening }
        if job != nil { return mode == .chat ? .thinking : .working }
        if receipt || !answer.isEmpty { return .done }
        return .idle
    }
    private var status: LocalizedStringKey {
        if !authenticated { return "Unlock Kelvin Pass" }
        switch formaState {
        case .listening: return "Listening…"
        case .speaking: return "Speaking…"
        case .thinking: return "Thinking…"
        case .working: return "Saving…"
        case .done: return receipt ? "Saved in Vault" : "Kelvin"
        case .alert: return "Kelvin"
        case .idle: return "How can I help?"
        }
    }
    private var available: Bool { authenticated && state.vaultAuthorized && state.workspace != nil && !state.sessionExpired && scenePhase == .active }
    private var model: String? { state.passOfflineMode ? nil : account.status().confirmedModel }
    private var canSave: Bool {
        available && !state.busy && !state.passChatAtLimit && job == nil && !receipt && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.utf8.count <= 160 && login.utf8.count <= 256 && !secret.isEmpty && secret.utf8.count <= 8192
    }
    var body: some View {
        ZStack(alignment: .top) {
            Rectangle().fill(.black.opacity(reduceTransparency ? 0.85 : 0.22)).ignoresSafeArea()
                .background { if reduceTransparency { KelvinDesign.background.ignoresSafeArea() } else { Rectangle().fill(.ultraThinMaterial).ignoresSafeArea() } }.accessibilityHidden(true)
            KelvinAmbientEdge(accent: accent, level: voiceLevel, active: presented, reduceMotion: reduceMotion)
                .ignoresSafeArea(.container).allowsHitTesting(false).accessibilityHidden(true)
            VStack(spacing: 12) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !authenticated { authenticationPanel }
                        else if mode == .chat { chatPanel }
                        else { capturePanel }
                        if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary) }
                    }.padding(16).frame(maxWidth: 540)
                }.scrollBounceBehavior(.basedOnSize)
                if available && mode == .chat && review == nil { composer.padding(.horizontal, 10) }
                if authenticated { footer }
            }.padding(.horizontal, 12).padding(.bottom, 8)
            .frame(maxWidth: 560)
            .opacity(presented ? 1 : 0)
            .offset(y: presented ? 0 : -26)
        }
        .privacySensitive().accessibilityAddTraits(.isModal)
        .task {
            mode = initialMode
            character = KelvinFormaCollection.load(account: state.session.account.id).selected
            withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.84)) { presented = true }
            unlock()
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { exit() } }
        .onChange(of: state.workspace) { old, new in if old != new { exit() } }
        .onChange(of: state.passNavigationRevision) { _, _ in exit() }
        .onChange(of: state.sessionExpired) { _, expired in if expired { exit() } }
        .onChange(of: state.vaultAuthorized) { _, allowed in if !allowed && authenticated { exit() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in exit() }
        .onDisappear { reset() }
    }
    private var header: some View {
        HStack(spacing: 12) {
            KelvinFormaAvatar(state: formaState, size: 54, active: presented, character: character)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(character.name).font(.headline).lineLimit(1)
                Text(status).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            Button(action: exit) { Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 44, height: 44) }
                .buttonStyle(.plain).accessibilityLabel("Close")
        }.padding(12).background {
            if reduceTransparency { RoundedRectangle(cornerRadius: 32).fill(KelvinDesign.surface) }
            else { RoundedRectangle(cornerRadius: 32).fill(.regularMaterial) }
        }
            .overlay { RoundedRectangle(cornerRadius: 32).strokeBorder(accent.opacity(0.25), lineWidth: 1) }
            .frame(maxWidth: presented || reduceMotion ? 480 : 132)
        .clipped()
    }
    private var authenticationPanel: some View {
        VStack(spacing: 14) {
            Image(systemName: "faceid").font(.system(size: 38, weight: .light))
            Text("Unlock Kelvin Pass").font(.title3.bold())
            if job != nil { ProgressView() }
            else { Button("Unlock", action: unlock).buttonStyle(.borderedProminent).tint(accent) }
        }.frame(maxWidth: .infinity).padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28))
    }
    private var chatPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let review {
                Text("Review message").font(.headline)
                Text("Only the reviewed text below will be sent to OpenAI. Do not include passwords, recovery phrases, personal information or access tokens. Vault items and previous messages are not shared automatically.").font(.footnote).foregroundStyle(.secondary)
                Text(verbatim: review).textSelection(.enabled)
                HStack {
                    Button("Cancel") { self.review = nil; composerFocused = true }.buttonStyle(.bordered)
                    Spacer()
                    Button("Send") { send(review) }.buttonStyle(.borderedProminent).tint(accent).disabled(!available || model == nil || state.busy || job != nil)
                }
            } else if !answer.isEmpty {
                Text(verbatim: answer).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                Button { if speech.speaking != nil { speech.stop() } else { _ = speech.play(answer, id: UUID(), language: locale.identifier) } } label: {
                    Label(LocalizedStringKey(speech.speaking == nil ? "Read aloud" : "Stop"), systemImage: speech.speaking == nil ? "speaker.wave.2" : "stop.fill")
                }.buttonStyle(.bordered)
            } else {
                Text("How can I help?").font(.title2.bold())
                if model == nil { Text("Connect ChatGPT to send messages.").font(.footnote).foregroundStyle(.secondary) }
                Text("Saved passwords and documents remain in Vault.").font(.footnote).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28))
    }
    private var capturePanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            if receipt {
                Label("Saved in Vault", systemImage: "checkmark.circle.fill").font(.title2.bold()).foregroundStyle(accent)
                Text("On this device").font(.footnote).foregroundStyle(.secondary)
                Button("Add protected item") { receipt = false; entryFocus = .title }.buttonStyle(.bordered)
            } else {
                Text(mode == .password ? LocalizedStringKey("Save password") : LocalizedStringKey("Save private note")).font(.title2.bold())
                TextField("Title", text: $title).focused($entryFocus, equals: .title).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                if mode == .password {
                    TextField("Username (optional)", text: $login).focused($entryFocus, equals: .login).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                    SecureField("Password", text: $secret).focused($entryFocus, equals: .secret).textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                } else {
                    NativePrivateField(KelvinLanguage.text("Secure note", locale: locale), text: $secret, minimumHeight: 64, maximumHeight: 180, singleLine: false)
                        .padding(8).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 14))
                }
                Text("Passwords, access keys and file contents are protected in your Vault. External AI does not receive protected values or file contents.").font(.footnote).foregroundStyle(.secondary)
                if state.passChatAtLimit { Text("Continue in Kelvin").font(.footnote).foregroundStyle(.secondary) }
                Button(action: save) { if job != nil { ProgressView().frame(maxWidth: .infinity) } else { Text("Save securely").frame(maxWidth: .infinity) } }
                    .buttonStyle(.borderedProminent).tint(accent).disabled(!canSave)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28))
    }
    private var configuration: ComposerConfiguration {
        var c = ComposerConfiguration()
        c.localize = { KelvinLanguage.text($0, locale: locale) }
        c.placeholder = KelvinLanguage.text("Message Kelvin", locale: locale)
        c.accent = accent; c.sendForeground = accentName == "Black" ? .white : KelvinDesign.accentLabel(accentName)
        c.useLiquidGlass = true; c.useStableChatDock = true
        c.showCamera = false; c.showPhotos = false; c.showFiles = false; c.showPlugins = false; c.showPassword = false; c.showModel = false
        c.privateInput = true; c.allowPrivateOnDeviceDictation = true; c.allowPrivateTextSuggestions = false
        c.builtInDictation = true; c.allowsNetworkDictation = false
        c.dictationLocale = Locale(identifier: KelvinLanguage.supportedSpeechLocale(locale.identifier, supported: SFSpeechRecognizer.supportedLocales().map(\.identifier)) ?? KelvinLanguage.descriptor(locale.identifier).speechLocale)
        c.dictationContextID = generation.uuidString; c.clearOnSend = false
        c.inputLocked = !available || state.busy || job != nil || state.passChatAtLimit
        c.onDictationActivity = { active, level in listening = active; voiceLevel = level }
        return c
    }
    private var composer: some View {
        NativeComposer(text: $draft, attachments: $attachments, model: $composerModel, focused: $composerFocused, configuration: configuration,
                       isGenerating: job != nil, onSend: { submit($0.text) }, onStop: cancelWork)
    }
    private var footer: some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                modeButton(.chat, "Quick chat", "bubble.left")
                modeButton(.password, "Password", "lock")
                modeButton(.note, "Secure note", "note.text")
            }
            Button("Continue in Kelvin") { reset(); continueChat() }.font(.footnote.weight(.medium)).disabled(job != nil)
        }.padding(9).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 23))
    }
    private func modeButton(_ value: KelvinQuickMode, _ label: LocalizedStringKey, _ symbol: String) -> some View {
        Button { switchMode(value) } label: {
            VStack(spacing: 4) { Image(systemName: symbol); Text(label).font(.caption2).lineLimit(2) }
                .frame(maxWidth: .infinity).frame(minHeight: 44)
                .foregroundStyle(mode == value ? accent : Color.primary)
        }.buttonStyle(.plain).disabled(job != nil || review != nil)
        .accessibilityAddTraits(mode == value ? .isSelected : [])
    }
    private func switchMode(_ newMode: KelvinQuickMode) {
        guard job == nil, mode != newMode else { return }
        // Do not silently discard an unsaved credential or question on a mode switch.
        guard secret.isEmpty, title.isEmpty, login.isEmpty, draft.isEmpty else { notice = "Finish or close the current entry first."; return }
        speech.stop(); answer = ""; receipt = false; notice = ""; composerFocused = false; entryFocus = nil
        mode = newMode; if newMode == .chat { composerFocused = true } else { entryFocus = .title }
    }
    private func unlock() {
        guard job == nil, scenePhase == .active, state.workspace != nil else { return }
        let token = UUID(); generation = token; notice = ""
        job = Task { @MainActor in
            defer { if generation == token { job = nil } }
            do {
                // Always require an explicit device-owner check on this fast entry,
                // even when the app's optional Vault Face ID preference is disabled.
                if state.vaultFaceIDEnabled && !state.vaultAuthorized {
                    try await state.authorizeVaultAccess()
                } else {
                    try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
                }
                try state.requireInteractiveSession(); try Task.checkCancellation()
                guard generation == token, state.vaultAuthorized, scenePhase == .active else { return }
                authenticated = true
                if mode == .chat { composerFocused = true } else { entryFocus = .title }
                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            } catch { if generation == token && !Task.isCancelled { notice = "Authentication was not completed." } }
        }
    }
    private func submit(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard available, job == nil, !state.busy, !text.isEmpty, text.utf8.count <= 2500 else { return }
        speech.stop(); notice = ""
        // Reuse the application's local intent classifier; credentials never take
        // the external ChatGPT route, even if entered into the ordinary composer.
        if let credential = PassLocalDialogue.credential(text) {
            draft = ""; answer = ""; receipt = false
            mode = credential.kind == VaultItem.Kind.secureNote.rawValue ? .note : .password
            title = credential.title; secret = credential.value; login = ""; composerFocused = false; entryFocus = nil
            if credential.kind != VaultItem.Kind.password.rawValue && credential.kind != VaultItem.Kind.secureNote.rawValue {
                // Access keys are handled by the full protected composer, not mislabeled as passwords.
                title = ""; secret = ""; mode = .chat; notice = "Use the full Kelvin chat for this private action."
            }
            return
        }
        if let note = PassLocalDialogue.titledNote(text) { stageNote(title: note.title, body: note.body); return }
        if LocalVaultIntelligence.route(text) == .note, let body = PassLocalDialogue.noteBody(text) { stageNote(title: KelvinLanguage.text("Secure note"), body: body); return }
        guard KelvinPrivateDocumentIntent.route(text) == nil, PassLocalDialogue.followUp(text) == nil, LocalVaultIntelligence.route(text) == .chat else {
            notice = "Use the full Kelvin chat for this private action."; return
        }
        guard model != nil else { notice = "Check the ChatGPT connection first."; return }
        composerFocused = false; review = text
    }
    private func stageNote(title: String, body: String) {
        draft = ""; answer = ""; receipt = false; mode = .note; self.title = title; secret = body; login = ""; composerFocused = false
    }
    private func send(_ text: String) {
        guard available, review == text, let workspace = state.workspace, let model, job == nil, !state.busy, !state.passChatAtLimit else { return }
        let token = UUID(); generation = token; notice = ""; answer = ""; review = nil; composerFocused = false
        job = Task { @MainActor in
            defer { if generation == token { job = nil } }
            do {
                let capture = PassResponseCapture()
                let result = try await state.vaultChatReply(text, model: model, workspace: workspace, requestID: token, onEvent: { capture.receive($0) })
                try Task.checkCancellation(); try state.requireInteractiveSession()
                guard generation == token, state.workspace == workspace else { return }
                try await state.appendPrivateChat(text, answer: result, workspace: workspace, info: capture.snapshot())
                guard generation == token, scenePhase == .active else { return }
                draft = ""; answer = result
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch { if generation == token && !Task.isCancelled { notice = "Request blocked or failed. Check your text and connection." } }
        }
    }
    private func save() {
        guard canSave, let workspace = state.workspace else { return }
        let token = UUID(); generation = token; notice = ""; entryFocus = nil
        let kind: VaultItem.Kind = mode == .password ? .password : .secureNote
        var metadata = VaultCardMetadata(); metadata.title = title.trimmingCharacters(in: .whitespacesAndNewlines); metadata.kind = kind.rawValue
        var fields: [VaultSecretField] = []
        if kind == .password && !login.isEmpty { fields.append(.init(label: "Username", value: login)) }
        fields.append(.init(label: kind == .password ? "Password" : "Secure note", value: secret))
        job = Task { @MainActor in
            defer { if generation == token { job = nil } }
            do {
                try state.requireInteractiveSession()
                _ = try await state.saveVaultCard(workspace: workspace, metadata: metadata, fields: fields, description: "", privateChat: true)
                guard generation == token, state.workspace == workspace, scenePhase == .active else { return }
                secret = ""; login = ""; title = ""; receipt = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch { if generation == token && !Task.isCancelled { notice = "Unable to save protected attachment. Retry." } }
        }
    }
    private func cancelWork() { generation = UUID(); job?.cancel(); job = nil; listening = false; voiceLevel = 0 }
    private func reset() {
        cancelWork(); speech.stop(); authenticated = false; draft = ""; review = nil; answer = ""; title = ""; login = ""; secret = ""; attachments = []; notice = ""; receipt = false; entryFocus = nil; composerFocused = false
    }
    private func exit() { reset(); close() }
}

private struct KelvinAmbientEdge: View {
    let accent: Color
    let level: Double
    let active: Bool
    let reduceMotion: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active || reduceMotion)) { context in
            let angle = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) * 90
            let gradient = AngularGradient(colors: [accent.opacity(0.22), accent, .white.opacity(0.85), accent.opacity(0.4), accent.opacity(0.22)], center: .center, angle: .degrees(angle))
            let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
            ZStack {
                shape.strokeBorder(gradient, lineWidth: 9 + CGFloat(level * 7)).blur(radius: 10).opacity(0.76)
                shape.strokeBorder(gradient, lineWidth: 2 + CGFloat(level * 3))
            }.padding(2).opacity(active ? 1 : 0)
        }
    }
}
