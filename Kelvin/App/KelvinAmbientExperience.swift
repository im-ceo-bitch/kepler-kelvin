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
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.locale) private var locale
    @AppStorage("kelvin.ui.accent") private var accentName = KelvinDesign.defaultAccent
    @State private var character = KelvinFormaCatalog.presets[0]
    @State private var mode: KelvinQuickMode = .chat
    @State private var authenticated = false
    @State private var presented = false
    @State private var draft = ""
    @State private var review: String?
    @State private var answer = ""
    @State private var stream: KelvinLiveReply?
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
    @State private var levels = CurrentValueSubject<Double, Never>(0)
    @State private var discardPresented = false
    @State private var continueAfterDiscard = false
    @StateObject private var speech = KelvinAnswerSpeech()
    private enum EntryField: Hashable { case title, login, secret }
    private static let speechLocales = SFSpeechRecognizer.supportedLocales().map(\.identifier)
    private var scrollControls: Bool { heightClass == .compact || dynamicType.isAccessibilitySize }
    private var hasDraft: Bool { !secret.isEmpty || !title.isEmpty || !login.isEmpty || !draft.isEmpty || review != nil }
    private var accent: Color { KelvinDesign.accent(accentName) }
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
            KelvinDesign.background.ignoresSafeArea().accessibilityHidden(true)
            KelvinAmbientEdge(accent: accent, levels: levels,
                              active: presented && scenePhase == .active && (listening || job != nil || speech.speaking != nil),
                              reduceMotion: reduceMotion || reduceTransparency)
                .ignoresSafeArea(.container).allowsHitTesting(false).accessibilityHidden(true)
            VStack(spacing: 12) {
                if !scrollControls { header }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if scrollControls { header }
                        if !authenticated { authenticationPanel }
                        else if mode == .chat { chatPanel }
                        else { capturePanel.disabled(job != nil) }
                        if !notice.isEmpty {
                            Label(LocalizedStringKey(notice), systemImage: "exclamationmark.circle")
                                .font(.footnote).foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if authenticated && scrollControls { footer }
                    }.padding(.vertical, 8).padding(.horizontal, 6).frame(maxWidth: 540)
                }.scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
                if available && mode == .chat && review == nil { composer.padding(.horizontal, 10) }
                if authenticated && !scrollControls { footer }
            }.padding(.horizontal, 12).padding(.bottom, 8)
            .frame(maxWidth: 560)
        }
        .opacity(scenePhase == .active ? 1 : 0)
        .accessibilityHidden(scenePhase != .active)
        .allowsHitTesting(scenePhase == .active && presented)
        .transaction { transaction in
            if scenePhase != .active || !presented {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .privacySensitive().accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { requestExit() }
        .confirmationDialog("Discard changes?", isPresented: $discardPresented) {
            Button("Discard changes", role: .destructive) { finish(continueInChat: continueAfterDiscard) }
            Button("Cancel", role: .cancel) {}
        }
        .task {
            mode = initialMode
            character = KelvinFormaCollection.load(account: state.session.account.id).selected
            // The host owns the interruptible presentation. Avoid a second
            // offset and width animation while authentication starts.
            presented = true
            unlock()
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { exit() } }
        .onChange(of: state.workspace) { old, new in if old != new { exit() } }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in if authenticated { exit() } }
        .onChange(of: state.passNavigationRevision) { _, _ in exit() }
        .onChange(of: state.sessionExpired) { _, expired in if expired { exit() } }
        .onChange(of: state.vaultAuthorized) { _, allowed in if !allowed && authenticated { exit() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in exit() }
        .onDisappear { reset() }
    }
    private var header: some View {
        HStack(spacing: 12) {
            KelvinFormaAvatar(state: formaState, size: 54, active: presented, character: character, frozen: reduceMotion)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(character.name).font(.headline).lineLimit(dynamicType.isAccessibilitySize ? nil : 1)
                Text(status).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button { requestExit() } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .buttonStyle(KelvinPressStyle()).accessibilityLabel("Close")
        }.padding(12).background {
            if reduceTransparency { RoundedRectangle(cornerRadius: 32).fill(KelvinDesign.surface) }
            else { RoundedRectangle(cornerRadius: 32).fill(.regularMaterial) }
        }
            .overlay { RoundedRectangle(cornerRadius: 32).strokeBorder(accent.opacity(0.25), lineWidth: 1) }
            .frame(maxWidth: 480)
    }
    private var authenticationPanel: some View {
        VStack(spacing: 14) {
            Image(systemName: "faceid").font(.system(size: 38, weight: .light))
            Text("Unlock Kelvin Pass").font(.title3.bold())
            if job != nil { ProgressView() }
            else { Button("Unlock", action: unlock).buttonStyle(.borderedProminent).tint(accent) }
        }.frame(maxWidth: .infinity).padding(20).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius))
    }
    private var chatPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let review {
                Text("Review message").font(.headline)
                Text("Only the reviewed text below will be sent to OpenAI. Do not include passwords, recovery phrases, personal information or access tokens. Vault items and previous messages are not shared automatically.").font(.footnote).foregroundStyle(.secondary)
                Text(verbatim: review).textSelection(.enabled)
                let layout = dynamicType.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout())
                layout {
                    Button("Cancel") { self.review = nil; composerFocused = true }.buttonStyle(.bordered)
                    if !dynamicType.isAccessibilitySize { Spacer() }
                    Button("Send") { send(review) }.buttonStyle(.borderedProminent).tint(accent).disabled(!available || model == nil || state.busy || job != nil)
                }
            } else if let stream {
                KelvinLiveReplyRow(live: stream)
            } else if !answer.isEmpty {
                if let message = state.vaultMessages.last(where: { $0.role == .assistant && $0.replyToID == generation && $0.text == answer }) {
                    KelvinCompletedAnswer(state: state, message: message, speech: speech)
                } else {
                    // The write may have succeeded while the presentation
                    // refresh is pending. Do not invent a persisted message ID.
                    Text(verbatim: answer).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    Button { if speech.speaking != nil { speech.stop() } else { _ = speech.play(answer, id: UUID(), language: locale.identifier) } } label: {
                        Label(LocalizedStringKey(speech.speaking == nil ? "Read aloud" : "Stop"), systemImage: speech.speaking == nil ? "speaker.wave.2" : "stop.fill")
                    }.buttonStyle(.bordered)
                }
            } else {
                Text("How can I help?").font(.title2.bold())
                if model == nil { Text("Connect ChatGPT to send messages.").font(.footnote).foregroundStyle(.secondary) }
                Text("Saved passwords and documents remain in Vault.").font(.footnote).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius))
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
                    .submitLabel(mode == .password ? .next : .done)
                    .onSubmit { entryFocus = mode == .password ? .login : nil }
                if mode == .password {
                    TextField("Username (optional)", text: $login).focused($entryFocus, equals: .login).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        .submitLabel(.next).onSubmit { entryFocus = .secret }
                    SecureField("Password", text: $secret).focused($entryFocus, equals: .secret).textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        .submitLabel(.done).onSubmit { entryFocus = nil }
                } else {
                    NativePrivateField(KelvinLanguage.text("Secure note", locale: locale), text: $secret, minimumHeight: 64, maximumHeight: 180, singleLine: false)
                        .padding(8).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 14))
                }
                Text("Passwords, access keys and file contents are protected in your Vault. External AI does not receive protected values or file contents.").font(.footnote).foregroundStyle(.secondary)
                if state.passChatAtLimit { Text("Continue in Kelvin").font(.footnote).foregroundStyle(.secondary) }
                Button(action: save) { if job != nil { ProgressView().frame(maxWidth: .infinity) } else { Text("Save securely").frame(maxWidth: .infinity) } }
                    .buttonStyle(.borderedProminent).tint(accent).disabled(!canSave)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius))
    }
    private var configuration: ComposerConfiguration {
        var c = ComposerConfiguration()
        c.localize = { KelvinLanguage.text($0, locale: locale) }
        c.placeholder = KelvinLanguage.text("Message Kelvin", locale: locale)
        c.accent = KelvinDesign.accentFill(accentName)
        c.accentInk = accent
        c.sendForeground = KelvinDesign.accentLabel(accentName)
        c.onSoftImpact = { KelvinHaptics.soft() }
        c.onSelectionChanged = { KelvinHaptics.selection() }
        c.useLiquidGlass = true; c.useStableChatDock = true
        c.showCamera = false; c.showPhotos = false; c.showFiles = false; c.showPlugins = false; c.showPassword = false; c.showModel = false
        c.privateInput = true; c.allowPrivateOnDeviceDictation = true; c.allowPrivateTextSuggestions = false
        c.builtInDictation = true; c.allowsNetworkDictation = false
        c.dictationLocale = Locale(identifier: KelvinLanguage.supportedSpeechLocale(locale.identifier, supported: Self.speechLocales) ?? KelvinLanguage.descriptor(locale.identifier).speechLocale)
        c.dictationContextID = generation.uuidString; c.clearOnSend = false
        c.inputLocked = !available || state.busy || job != nil || state.passChatAtLimit
        c.onDictationActivity = { active, level in
            if listening != active { listening = active }
            // Amplitude changes affect only the edge, never the composer tree.
            levels.send(active && !reduceMotion && level.isFinite ? min(1, max(0, level)) : 0)
        }
        return c
    }
    private var composer: some View {
        NativeComposer(text: $draft, attachments: $attachments, model: $composerModel, focused: $composerFocused, configuration: configuration,
                       isGenerating: job != nil, onSend: { submit($0.text) }, onStop: cancelWork)
    }
    private var footer: some View {
        VStack(spacing: 8) {
            let layout = dynamicType.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 7)) : AnyLayout(HStackLayout(spacing: 7))
            layout {
                modeButton(.chat, "Quick chat", "bubble.left")
                modeButton(.password, "Password", "lock")
                modeButton(.note, "Secure note", "note.text")
            }
            Button { requestExit(continueInChat: true) } label: {
                Text("Continue in Kelvin").font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: KelvinDesign.target).contentShape(Rectangle())
            }.disabled(job != nil)
        }.padding(9).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 23))
    }
    private func modeButton(_ value: KelvinQuickMode, _ label: LocalizedStringKey, _ symbol: String) -> some View {
        Button { switchMode(value) } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(label).font(.caption).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
                .frame(maxWidth: .infinity).frame(minHeight: 44)
                .foregroundStyle(mode == value ? accent : Color.primary)
                .contentShape(Rectangle())
        }.buttonStyle(KelvinPressStyle(scales: false)).disabled(job != nil || review != nil)
            .animation(KelvinMotion.selection(reduceMotion), value: mode == value)
            .accessibilityAddTraits(mode == value ? .isSelected : [])
    }
    private func switchMode(_ newMode: KelvinQuickMode) {
        guard job == nil, mode != newMode else { return }
        // Do not silently discard an unsaved credential or question on a mode switch.
        guard !hasDraft else { notice = "Finish or close the current entry first."; return }
        KelvinHaptics.selection()
        speech.stop(); answer = ""; receipt = false; notice = ""; composerFocused = false; entryFocus = nil
        if newMode == .chat { reset(); continueChat(); return }
        mode = newMode; entryFocus = .title
    }
    private func unlock() {
        guard job == nil, scenePhase == .active, state.workspace != nil else { return }
        let token = UUID(); generation = token; notice = ""
        job = Task { @MainActor in
            defer { if generation == token { job = nil } }
            do {
                // Always require an explicit device-owner check on this fast entry,
                // even when the app's optional Vault Face ID preference is disabled.
                let epoch = state.vaultAuthorizationEpoch
                if state.vaultFaceIDEnabled && !state.vaultAuthorized {
                    try await state.authorizeVaultAccess()
                } else {
                    try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
                }
                try await state.awaitActiveAfterAuthentication(epoch); try Task.checkCancellation()
                guard generation == token, state.vaultAuthorized, scenePhase == .active else { return }
                authenticated = true
                if mode == .chat { composerFocused = true } else { entryFocus = .title }
                KelvinHaptics.soft()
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
        guard model != nil else { notice = "Check the ChatGPT connection first."; return }
        composerFocused = false; review = text
    }
    private func stageNote(title: String, body: String) {
        draft = ""; answer = ""; receipt = false; mode = .note; self.title = title; secret = body; login = ""; composerFocused = false
    }
    private func send(_ text: String) {
        guard available, review == text, let workspace = state.workspace, let model, job == nil, !state.busy, !state.passChatAtLimit else { return }
        let token = UUID(); generation = token; notice = ""; answer = ""; review = nil; composerFocused = false
        let live = KelvinLiveReply()
        live.begin(token)
        stream = live
        job = Task { @MainActor in
            defer { if generation == token { live.reset(); stream = nil; job = nil } }
            do {
                let result = try await state.vaultChatReply(text, model: model, workspace: workspace, requestID: token,
                    onEvent: live.receiver(for: token))
                try Task.checkCancellation(); try state.requireInteractiveSession()
                guard generation == token, state.workspace == workspace else { return }
                guard generation == token, scenePhase == .active else { return }
                draft = ""; answer = result
                KelvinHaptics.success()
            } catch { if generation == token && !Task.isCancelled { notice = "Request blocked or failed. Check your text and connection." } }
        }
    }
    private func save() {
        guard canSave, let workspace = state.workspace else { return }
        let token = UUID(); generation = token; notice = ""; entryFocus = nil
        let epoch = state.vaultAuthorizationEpoch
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
                guard !Task.isCancelled, generation == token, state.workspace == workspace, presented,
                      state.vaultAuthorizationEpoch == epoch, available else { return }
                KelvinMotion.conceal { secret = ""; login = ""; title = ""; receipt = true }
                KelvinHaptics.success()
            } catch {
                guard !Task.isCancelled, generation == token, state.workspace == workspace, presented,
                      state.vaultAuthorizationEpoch == epoch, available else { return }
                notice = "Unable to save protected attachment. Retry."
                KelvinHaptics.error()
            }
        }
    }
    private func cancelWork() {
        generation = UUID()
        job?.cancel(); job = nil
        stream?.reset(); stream = nil
        listening = false; levels.send(0)
    }
    private func reset() {
        cancelWork(); speech.stop(); authenticated = false; draft = ""; review = nil; answer = ""; title = ""; login = ""; secret = ""; attachments = []; notice = ""; receipt = false; entryFocus = nil; composerFocused = false
    }
    private func requestExit(continueInChat: Bool = false) {
        guard authenticated, hasDraft else { finish(continueInChat: continueInChat); return }
        continueAfterDiscard = continueInChat
        discardPresented = true
    }
    private func finish(continueInChat: Bool) {
        guard presented else { return }
        presented = false
        discardPresented = false
        KelvinMotion.conceal { reset() }
        if continueInChat { continueChat() } else { close() }
    }
    // Security revocation bypasses the user-initiated discard confirmation.
    private func exit() { finish(continueInChat: false) }
}

private struct KelvinAmbientEdge: View {
    let accent: Color
    let levels: CurrentValueSubject<Double, Never>
    let active: Bool
    let reduceMotion: Bool
    @State private var voiceLevel: Double = 0
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active || reduceMotion)) { context in
            let angle = !active || reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) * 90
            let gradient = AngularGradient(colors: [accent.opacity(0.22), accent, .white.opacity(0.85), accent.opacity(0.4), accent.opacity(0.22)], center: .center, angle: .degrees(angle))
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .strokeBorder(gradient, lineWidth: reduceMotion ? 2 : 2 + CGFloat(voiceLevel * 3))
                .padding(2).opacity(active ? 1 : 0.25)
        }.onReceive(levels.removeDuplicates()) { level in
            if active && !reduceMotion && voiceLevel != level { voiceLevel = level }
        }
    }
}
