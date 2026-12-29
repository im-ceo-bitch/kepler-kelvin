import SwiftUI
import KelvinPassKit
import Speech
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
    let enabled: Bool
    let select: (String) -> Void
    var autoSelect = false
    @State private var choice = ""
    @State private var localFailure: PassChatGPTError?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var confirmDisconnect = false
    @StateObject private var windowAnchor = KelvinSIWCWindowAnchor()
    @ObservedObject private var account = PassSIWCAccount.shared
    private var busy: Bool { job != nil || account.isManaging || account.isInferring }
    private var status: PassChatGPTStatus { account.status() }
    private var failure: PassChatGPTError? { localFailure ?? account.recoveryFailure }
    private var canAct: Bool { enabled && !busy }
    init(enabled: Bool, select: @escaping (String) -> Void, autoSelect: Bool = false) {
        self.enabled = enabled
        self.select = select; self.autoSelect = autoSelect
    }
    private var statusKey: String {
        if account.isManaging || job != nil { return "Connecting securely…" }
        if account.requiresConsent { return "Sign in again" }
        if account.planPermissionRequired { return "Account linked · plan not enabled" }
        if account.inferenceTested && status.verified { return "Connected" }
        if account.connected { return "Account saved · test required" }
        return "Sign in with your ChatGPT account"
    }
    private func failureKey(_ error: PassChatGPTError) -> String {
        switch error.code {
        case "AUTH_CANCELLED", "AUTH_TIMEOUT", "AUTH_CODE_EXPIRED": return "Authentication was not completed."
        case "AUTH_EXPIRED": return "Sign in again"
        case "PLAN_PERMISSION_REQUIRED": return "Account linked · plan not enabled"
        case "PLAN_ACCESS_DENIED": return "Plan usage unavailable"
        case "USAGE_LIMIT": return "Usage limit reached"
        case "CLIENT_CONFIGURATION_REQUIRED": return "Provider setup required"
        case "MODEL_UNAVAILABLE": return "No available models"
        case "KEYCHAIN_FAILURE": return "Unable to prepare secure storage. Unlock your device and retry."
        case "REVOCATION_UNCONFIRMED": return "Remote revocation unconfirmed"
        case "OFFLINE_MODE": return "Offline · stored on device"
        case "ACCOUNT_MISMATCH": return "Account mismatch"
        case "NETWORK_FAILURE", "DNS_LOOKUP_FAILED", "TEMPORARY_UNAVAILABLE": return "Connection unavailable"
        default: return "Connection check failed"
        }
    }
    private var accountHeader: some View {
        HStack(spacing: 12) {
            Image("PassChatGPTMark").resizable().scaledToFit().frame(width: 32, height: 32).frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text("ChatGPT").font(.title3.weight(.semibold))
                if statusKey == "Connected" { Label("Connected", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                else { Text(LocalizedStringKey(statusKey)).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
        }
    }
    private var modelPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Model").font(.headline)
            VStack(spacing: 0) {
                ForEach(status.models, id: \.self) { model in
                    Button {
                        choice = model
                        if status.verified && !account.requestBlocked { account.selectModel(model) }
                    } label: {
                        HStack(spacing: 12) {
                            Text(model.hasPrefix("openai/") ? String(model.dropFirst(7)) : model).font(.subheadline).foregroundStyle(.primary)
                            Spacer()
                            if choice == model { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                        }.frame(minHeight: 48).padding(.horizontal, 12).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(choice == model ? .isSelected : [])
                    if model != status.models.last { Divider().padding(.horizontal, 12) }
                }
            }.background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: 16)).disabled(!canAct)
        }
    }
    @ViewBuilder private var primaryActions: some View {
        if !enabled {
            Text("Operation not authorized or unavailable").font(.subheadline).foregroundStyle(.secondary)
        } else if account.needsStorageRetry {
            KelvinPrimaryButton(title: "Retry") { run(.retryStorage) }.disabled(!canAct)
        } else if !account.connected {
            Text("Sign in only on the official OpenAI page.").font(.caption).foregroundStyle(.secondary)
            KelvinPrimaryButton(title: "Continue with ChatGPT") { run(.signIn) }.disabled(!canAct)
        } else if account.requiresConsent {
            KelvinPrimaryButton(title: "Sign in again") { run(.signIn) }.disabled(!canAct)
        } else if account.planPermissionRequired {
            KelvinPrimaryButton(title: "Enable plan usage") { run(.consent) }.disabled(!canAct)
        } else {
            if !status.models.isEmpty { modelPicker }
            if autoSelect, let model = status.confirmedModel, model == choice {
                KelvinPrimaryButton(title: "Use selected model") { select(model) }.disabled(!canAct)
            }
            Button("Check connection") { run(.verify) }.kelvinGlass().disabled(!canAct)
            Button("Refresh models") { run(.refresh) }.kelvinGlass().disabled(!canAct)
        }
    }
    @ViewBuilder private var connectionSettings: some View {
        if account.connected {
            DisclosureGroup("Connection settings") {
                if !account.requiresConsent && !account.planPermissionRequired {
                    Button("Sign in again") { run(.signIn) }.font(.subheadline).disabled(!canAct)
                }
                Button("Disconnect direct account", role: .destructive) { confirmDisconnect = true }.font(.subheadline).disabled(!canAct)
            }.font(.subheadline)
        }
    }
    @ViewBuilder private var connectionFeedback: some View {
        if account.isManaging || job != nil {
            VStack(spacing: 8) {
                ProgressView().controlSize(.regular)
                Text("Connecting ChatGPT").font(.subheadline.weight(.medium))
            }.frame(maxWidth: .infinity).padding(.vertical, 10)
            Button("Cancel", role: .cancel) {
                if job != nil { stop() } else { account.cancelLogin() }
            }.kelvinGlass()
        } else if account.isInferring {
            Text("Operation in progress").font(.caption).foregroundStyle(.secondary)
        }
        if let failure {
            VStack(alignment: .leading, spacing: 8) {
                Label(LocalizedStringKey(failureKey(failure)), systemImage: "exclamationmark.circle").font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                if failure.code == "USAGE_LIMIT" || failure.code == "PLAN_ACCESS_DENIED" || failure.code == "REVOCATION_UNCONFIRMED" {
                    Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!).font(.subheadline)
                }
                let diagnostic = failure.diagnostic ?? failure.code
                DisclosureGroup("Connection diagnostics") {
                    Text(diagnostic).font(.caption.monospaced()).textSelection(.enabled)
                    Button("Copy diagnostics") { UIPasteboard.general.string = diagnostic }.font(.caption).kelvinGlass()
                }.font(.subheadline)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: 14))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            accountHeader
            if let email = account.email { LabeledContent("Account", value: email).font(.subheadline) }
            primaryActions
            connectionFeedback
            connectionSettings
            if account.connected && failure == nil {
                Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!).font(.subheadline)
            }
            Text("Access and limits depend on your ChatGPT plan and eligibility.").font(.caption).foregroundStyle(.secondary)
        }.padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20))
            .background(KelvinSIWCWindowReader(anchor: windowAnchor).allowsHitTesting(false))
            .onAppear { refreshChoice() }
            .onChange(of: account.connectionRevision) { _, _ in refreshChoice() }
            // Presenting Apple's browser is not a dismissal of the connection screen.
            // Workspace changes do not own or cancel account-scoped OAuth.
            .onDisappear { if !account.isBrowserPresenting { stop() } }
            .confirmationDialog("Disconnect direct account?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { run(.signOut) }; Button("Cancel", role: .cancel) {}
            } message: { Text("Remove this device's ChatGPT connection. Your conversations and Vault stay on this device.") }
    }
    private enum Operation: Equatable { case signIn, consent, verify, refresh, retryStorage, signOut }
    private func refreshChoice() {
        let current = status
        if let model = current.model { choice = model }
        else if !current.models.contains(choice) { choice = current.models.first ?? "" }
    }
    private func stop() { generation = UUID(); job?.cancel(); job = nil; refreshChoice() }
    private func run(_ operation: Operation) {
        guard enabled, !busy else { return }
        let id = UUID(); generation = id; localFailure = nil
        job = Task { @MainActor in
            defer { if generation == id { job = nil; refreshChoice() } }
            do {
                var result: String?
                switch operation {
                case .signIn, .consent:
                    try Task.checkCancellation()
                    result = try await account.signIn(preferredWindow: windowAnchor.window, requestConsent: operation == .consent)
                case .verify:
                    result = try await account.verify(preferred: choice.isEmpty ? nil : choice)
                case .refresh:
                    await account.restoreConnection(force: true)
                case .retryStorage:
                    account.retryStorage()
                    if account.connected { await account.restoreConnection(force: true) }
                case .signOut:
                    try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
                    try Task.checkCancellation()
                    try await account.signOut()
                }
                guard generation == id, !Task.isCancelled else { return }
                // Never close the sheet on cancellation, sign-out, or catalog-only refresh.
                if autoSelect, let result, account.inferenceTested, account.status().confirmedModel == result { select(result) }
            } catch is CancellationError { }
            catch {
                guard generation == id, !Task.isCancelled else { return }
                localFailure = (error as? PassChatGPTError) ?? PassChatGPTError(code: "OPERATION_NOT_AUTHORIZED")
            }
        }
    }
}

/// Observe keystrokes in the dock alone. The transcript reads the value only
/// from actions (send, cancel and privacy teardown), never while rendering rows.
@MainActor fileprivate final class KelvinPassDraft: ObservableObject {
    private(set) var revision: UInt64 = 0
    @Published var text = "" { didSet { if !oldValue.utf8.elementsEqual(text.utf8) { revision &+= 1 } } }
}

@MainActor private struct KelvinDraftDock<Content: View>: View {
    @ObservedObject var buffer: KelvinPassDraft
    let hasAttachment: Bool
    let needsDescription: Bool
    let content: (Binding<String>) -> Content
    var body: some View {
        VStack(spacing: 0) {
            if let reason = KelvinPassSubmissionPolicy.explanation(buffer.text, attachment: hasAttachment,
                                                                  organize: needsDescription) {
                Text(LocalizedStringKey(reason))
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18)
            }
            content($buffer.text)
        }
    }
}

/// Ordinary requests belong to the signed-in host, never to a tab or a row.
/// Only the editor observes keystrokes. Only the live row observes deltas.
@MainActor final class KelvinPassSession: ObservableObject {
    struct Interruption {
        let workspace: UUID
        let epoch: UUID
        let id: UUID
        let text: String
        let model: String
        let historySince: Date?
        let reason: String
        let restoredRevision: UInt64?
    }

    fileprivate let buffer = KelvinPassDraft()
    let live = KelvinLiveReply()
    @Published private(set) var stagedTurn: Message?
    @Published private(set) var interruption: Interruption?
    @Published private(set) var stopping = false
    private var task: Task<Void, Never>?
    private var generation = UUID()
    var running: Bool { stagedTurn != nil }

    func dismissInterruption() { interruption = nil }

    func cancel() {
        guard running, !stopping else { return }
        stopping = true
        task?.cancel()
        live.reset()
    }

    func invalidate() {
        generation = UUID()
        task?.cancel()
        task = nil
        live.reset()
        stagedTurn = nil
        stopping = false
        interruption = nil
        buffer.text = ""
    }

    @discardableResult
    func start(_ text: String, state: AppState, model: String, historySince: Date?, retry: Bool) -> Bool {
        guard !running, !state.busy, let w = state.workspace, state.vaultAuthorized,
              !state.retired, !state.sessionExpired, !text.isEmpty else { return false }
        let previous = interruption
        if let previous, previous.workspace != w || previous.epoch != state.vaultAuthorizationEpoch {
            invalidate()
            return false
        }
        let restored = previous?.restoredRevision == buffer.revision && previous?.text.utf8.elementsEqual(text.utf8) == true
        let sameRequest = (retry || restored) && previous?.model == model &&
            previous?.historySince == historySince && previous?.text.utf8.elementsEqual(text.utf8) == true
        guard !retry || sameRequest else { return false }
        let id = sameRequest ? previous?.id ?? UUID() : UUID()
        let epoch = state.vaultAuthorizationEpoch
        let token = UUID()
        generation = token
        if !retry || restored { buffer.text = "" }
        interruption = nil
        stagedTurn = Message(id: id, role: .user, text: text)
        live.begin(token)
        let receive = live.receiver(for: token)
        task = Task { @MainActor [weak self] in
            var failure: String?
            do {
                try Task.checkCancellation()
                guard self?.generation == token, state.vaultAuthorizationEpoch == epoch,
                      state.workspace == w, state.vaultAuthorized, !state.sessionExpired, !state.retired else {
                    throw CancellationError()
                }
                _ = try await state.vaultChatReply(text, model: model, workspace: w, requestID: id,
                                                   onEvent: receive, approvedHistorySince: historySince)
            } catch is CancellationError {
                failure = "Reply stopped"
            } catch {
                switch (error as? KelvinDirectSIWCFailure)?.error.code {
                case "NETWORK_FAILURE", "DNS_LOOKUP_FAILED", "TEMPORARY_UNAVAILABLE":
                    failure = "Connection unavailable"
                case "AUTH_EXPIRED": failure = "Sign in again"
                case "USAGE_LIMIT": failure = "Usage limit reached"
                case "MODEL_UNAVAILABLE": failure = "No available models"
                default: failure = "Request blocked or failed. Check your text and connection."
                }
            }
            guard let self, generation == token else { return }
            guard state.workspace == w, state.vaultAuthorizationEpoch == epoch,
                  state.vaultAuthorized, !state.retired, !state.sessionExpired else {
                invalidate()
                return
            }
            // A committed receipt wins over a late Stop or a refresh failure.
            if let failure, state.passIndex.messagesByID[id] == nil {
                let restore = buffer.text.isEmpty
                if restore { buffer.text = text }
                interruption = Interruption(workspace: w, epoch: epoch, id: id, text: text, model: model, historySince: historySince,
                                            reason: stopping ? "Reply stopped" : failure,
                                            restoredRevision: restore ? buffer.revision : nil)
            }
            stagedTurn = nil
            live.reset()
            stopping = false
            task = nil
        }
        return true
    }
}


/// Separate Vault conversation surface. Unlocking requires explicit local authentication; provider requests never carry Vault data.
@MainActor struct KelvinVaultChat: View {
    @ObservedObject var state: AppState
    @ObservedObject var session: KelvinPassSession
    @Binding var focused: Bool
    let rootActive: Bool
    let keyboardVisibilityChanged: (Bool) -> Void
    let openStorage: (KelvinVaultCategory) -> Void
    let navigationBlocked: (Bool) -> Void
    let newTaskDraft: () -> Void
    @ObservedObject private var account = PassSIWCAccount.shared
    @AppStorage("kelvin.ui.accent") private var accentName = KelvinDesign.defaultAccent
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var scrollPolicy = KelvinChatFollowPolicy()
    @State private var transcriptInitialized = false
    @State private var transcriptWorkspace: UUID?
    @State private var jumpRequest = UUID()
    @State private var followTask: Task<Void, Never>?
    @State private var pageTask: Task<Void, Never>?
    @State private var stagedAttachments: [ComposerAttachment] = []
    @State private var didLoadDocuments = false
    @State private var savingTask: Task<Void, Never>?
    @State private var savingGeneration = UUID()
    @State private var previewTask: Task<Void, Never>?
    @State private var unlockTask: Task<Void, Never>?
    @State private var protectedBuffer = KelvinPassDraft()
    @State private var fileBuffer = KelvinPassDraft()
    @State private var organizeAttachment = false
    @State private var attachmentActivity = false
    private var buffer: KelvinPassDraft { !secure.fields.isEmpty ? protectedBuffer : attachments.isEmpty ? session.buffer : fileBuffer }
    private var draft: String {
        get { buffer.text }
        nonmutating set { buffer.text = newValue }
    }
    @State private var loadedDocumentRevision: UUID?
    @State private var loadedDocumentKey: KelvinVaultBrowseKey?
    @State private var documentReadFailed = false
    @State private var documentRetry: UUID?
    @State private var dictationLanguage: String?
    @State private var documentsByID: [UUID: VaultDocumentSummary] = [:]
    @State private var documentLoad = UUID()
    @State private var pendingAnchor: String?
    @State private var animateAnchor = false
    @State private var followingExplicitJump = false
    @State private var documents: [VaultDocumentSummary] = []
    @State private var preview: VaultDocument?
    @State private var savingFiles = false
    @State private var visibleCount = 40
    @State private var visibleStartID: String?
    @State private var attachments: [ComposerAttachment] = []
    @State private var composerModel = 0
    @State private var selected: String?
    @State private var connectionModel: String?
    @State private var toolFocus = KelvinFocusReturn()
    @State private var showConnection = false
    @State private var showLocalSearch = false
    @State private var pendingLocalPreview: VaultDocumentSummary?
    @State private var pending: String?
    @State private var pendingSubmission: ComposerSubmission?
    @State private var handledTopicJump: UUID?
    @State private var forgetFact: UUID?
    @State private var directHistorySince: Date?
    private var directConsentKey: String { "kelvin.pass.directConsent.v2." + state.session.account.id }
    private func loadDirectConsent() {
        let timestamp = UserDefaults.standard.double(forKey: directConsentKey)
        directHistorySince = timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
    }
    private func enableDirectChat() {
        let now = Date()
        directHistorySince = now
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: directConsentKey)
    }
    private func disableDirectChat() {
        session.dismissInterruption()
        directHistorySince = nil
        UserDefaults.standard.removeObject(forKey: directConsentKey)
    }
    @State private var privateIntent: VaultIntent?
    @State private var documentRequest: KelvinPrivateDocumentRequest?
    @StateObject private var secure = SecureVaultFlow()
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    private var live: KelvinLiveReply { session.live }
    // Reviewed text is ephemeral until the single encrypted write commits.
    @State private var localTurn: Message?
    private var stagedTurn: Message? { session.stagedTurn ?? localTurn }
    @State private var protectedCommit = false
    @State private var speech = KelvinAnswerSpeech()
    @State private var notice = ""
    init(state: AppState, session: KelvinPassSession, focused: Binding<Bool>, rootActive: Bool = true, keyboardVisibilityChanged: @escaping (Bool) -> Void = { _ in }, openStorage: @escaping (KelvinVaultCategory) -> Void, navigationBlocked: @escaping (Bool) -> Void = { _ in }, newTaskDraft: @escaping () -> Void) { self.state = state; self.session = session; self._focused = focused; self.rootActive = rootActive; self.keyboardVisibilityChanged = keyboardVisibilityChanged; self.openStorage = openStorage; self.navigationBlocked = navigationBlocked; self.newTaskDraft = newTaskDraft }
    private var preventsNavigation: Bool { attachmentActivity || job != nil || savingFiles || pending != nil || secure.capture || !secure.fields.isEmpty || !attachments.isEmpty || preview != nil || privateIntent != nil || documentRequest != nil || showConnection || showLocalSearch }
    // Only a non-secret model identifier is cached. Authorization is still
    // validated by the provider at each request; never read Keychain from body.
    private var verified: String? { state.sessionExpired ? nil : connectionModel }
    private func refreshProviderModel() {
        let model = state.sessionExpired ? nil : account.status().confirmedModel
        if connectionModel != model { connectionModel = model }
    }
    private var canCompose: Bool { rootActive && state.workspace != nil && selected != nil && selected == verified && !showConnection && documentRequest == nil && !session.running && job == nil && pending == nil && state.activeCount == 0 }
    private var config: ComposerConfiguration {
        var c = ComposerConfiguration()
        c.localize = { KelvinLanguage.text($0, locale: locale) }
        c.placeholder = KelvinLanguage.text(secure.fields.isEmpty ? "Message Kelvin" : "Describe this protected card", locale: locale)
        c.accent = KelvinDesign.accentFill(accentName)
        c.onSoftImpact = { KelvinHaptics.soft() }
        c.onSelectionChanged = { KelvinHaptics.selection() }
        c.accentInk = KelvinDesign.accent(accentName)
        c.useLiquidGlass = true; c.useStableChatDock = true; c.attachmentTitle = KelvinLanguage.text("Attachments", locale: locale); c.sendForeground = KelvinDesign.accentLabel(accentName)
        c.lightSurface = KelvinDesign.surface; c.darkSurface = KelvinDesign.surface
        c.inlineAttachmentMenu = false; c.compactAttachmentMenu = true; c.showCamera = secure.fields.isEmpty; c.builtInCamera = true; c.compactCamera = true; c.showPhotos = secure.fields.isEmpty; c.showFiles = secure.fields.isEmpty; c.showPlugins = false; c.showPassword = attachments.isEmpty && secure.fields.isEmpty; c.passwordTitle = KelvinLanguage.text("Password", locale: locale); c.hasProtectedAttachment = !secure.fields.isEmpty
        c.cameraTitle = KelvinLanguage.text("Camera", locale: locale); c.photoTitle = KelvinLanguage.text("Photos", locale: locale); c.fileTitle = KelvinLanguage.text("Files", locale: locale)
        c.importLimits = ComposerImportLimits(maxCount: 10, maxItemBytes: VaultDocument.maximumBytes, maxTotalBytes: 100 * 1024 * 1024)
        let ordinaryChat = secure.fields.isEmpty && !secure.capture && attachments.isEmpty
        let unobstructed = !showConnection && !showLocalSearch && preview == nil && privateIntent == nil && documentRequest == nil
        c.showMicrophone = ordinaryChat && unobstructed && state.vaultAuthorized; c.showModel = false
        c.privateInput = true
        c.allowPrivateTextSuggestions = ordinaryChat
        c.allowPrivateOnDeviceDictation = ordinaryChat
        c.builtInDictation = true; c.builtInRecording = false; c.allowsNetworkDictation = false
        c.dictationLocale = Locale(identifier: dictationLanguage ?? KelvinLanguage.descriptor(locale.identifier).speechLocale)
        c.dictationContextID = [String(describing: state.session.account.id), state.workspace?.uuidString ?? "", state.passNavigationRevision.uuidString, state.vaultAuthorizationEpoch.uuidString, c.dictationLocale.identifier, secure.fields.isEmpty && !secure.capture && unobstructed ? "chat" : "protected-or-covered"].joined(separator: "|")
        c.voiceTitle = KelvinLanguage.text("Dictation", locale: locale); c.dictationTitle = c.voiceTitle
        c.dictationRevealTitle = KelvinLanguage.text("Show transcript", locale: locale); c.dictationHideTitle = KelvinLanguage.text("Hide transcript", locale: locale)
        c.dictationFinishTitle = KelvinLanguage.text("Finish dictation", locale: locale); c.dictationWaitingTitle = KelvinLanguage.text("Recognizing speech…", locale: locale)
        c.clearOnSend = false; c.dismissKeyboardOnSend = false
        // While an ordinary answer streams the same editor stays first responder.
        // NativeComposer still offers Stop only and canSubmit excludes a second send.
        let writingNext = session.running
            && ordinaryChat && attachments.isEmpty && !protectedCommit
        c.inputLocked = !rootActive || state.passChatAtLimit || !state.vaultAuthorized || state.sessionExpired
            || state.retired || savingFiles || pending != nil || (!writingNext && (job != nil || state.foregroundBusy))
            || state.workspace == nil || !unobstructed || secure.capture
        c.sendTitle = KelvinLanguage.text(!attachments.isEmpty ? "Save securely" : ordinaryChat ? "Send" : "Save protected card", locale: locale); c.stopTitle = KelvinLanguage.text("Stop", locale: locale); c.closeTitle = KelvinLanguage.text("Close", locale: locale)
        c.sendSymbol = hasAttachment ? "checkmark" : "arrow.up"
        c.isStopping = session.stopping
        c.onAttachmentActivityChanged = { active in attachmentActivity = active }
        if documentActionsReady { c.onDocuments = { presentDocumentAction(.help) } }
        if !preventsNavigation && !session.running && !state.busy && state.store != nil {
            c.onNewTaskDraft = { if !preventsNavigation && !session.running && !state.busy { newTaskDraft() } }
        }
        if hasAttachment { c.placeholder = KelvinLanguage.text("Description (optional)", locale: locale) }
        if organizeAttachment { c.placeholder = KelvinLanguage.text("Description for AI", locale: locale) }
        return c
    }
    private var welcome: some View {
        VStack(spacing: 12) {
            KelvinWordmark(width: 108).accessibilityHidden(true)
            Text("How can I help?").font(.title.weight(.semibold))
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if state.workspace == nil {
                if state.bootstrapPhase == .retryRequired {
                    Text("Unable to open local memory").foregroundStyle(.secondary)
                    Button("Retry") { Task { await state.start() } }.disabled(state.foregroundBusy)
                } else { ProgressView() }
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 18).accessibilityIdentifier("kelvin.pass.welcome")
    }
    private var documentActionsReady: Bool {
        scenePhase == .active && state.vaultAuthorized && !state.sessionExpired && state.workspace != nil && !state.busy && !session.running && !attachmentActivity && job == nil && !savingFiles && pending == nil && documentRequest == nil && !showConnection && !showLocalSearch && preview == nil && privateIntent == nil && !secure.capture && secure.fields.isEmpty && attachments.isEmpty
    }
    private func presentDocumentAction(_ intent: KelvinPrivateDocumentIntent, consumeDraft: Bool = false) {
        guard documentActionsReady, let w = state.workspace, let token = state.kelvinDocumentAuthorizationToken(workspace: w) else { return }
        toolFocus.capture(.documents, focused: focused, workspace: w, epoch: state.vaultAuthorizationEpoch)
        focused = false; speech.stop(); notice = ""
        if consumeDraft { draft = "" }
        documentRequest = .init(workspace: w, authorization: token, intent: intent)
    }
    // Media groups share one layout. A bounded horizontal gallery avoids a long
    // vertical stack for multiple photos/videos, while documents keep file cards.
    @ViewBuilder private func documentRows(_ ids: [UUID], documentsByID: [UUID: VaultDocumentSummary], showCaption: Bool = false, outgoing: Bool = false) -> some View {
        if let w = state.workspace {
            let summaries = ids.compactMap { documentsByID[$0] }
            let visual = summaries.filter { KelvinFileIdentity(name: $0.title, mediaType: $0.mediaType).isVisual }
            let other = summaries.filter { !KelvinFileIdentity(name: $0.title, mediaType: $0.mediaType).isVisual }
            VStack(alignment: outgoing ? .trailing : .leading, spacing: 8) {
                if visual.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(visual) { document in
                                KelvinPassDocumentCard(state: state, workspace: w, document: document, showCaption: showCaption, compactMedia: true) { open(document, workspace: w) }
                            }
                        }.padding(.vertical, 2)
                    }.scrollIndicators(.hidden).frame(maxWidth: 264)
                } else if let document = visual.first {
                    KelvinPassDocumentCard(state: state, workspace: w, document: document, showCaption: showCaption) { open(document, workspace: w) }
                }
                ForEach(other) { document in
                    KelvinPassDocumentCard(state: state, workspace: w, document: document, showCaption: showCaption) { open(document, workspace: w) }
                }
                ForEach(ids.filter { documentsByID[$0] == nil }, id: \.self) { _ in
                    HStack(spacing: 8) {
                        if didLoadDocuments { Image(systemName: "doc").foregroundStyle(.secondary).accessibilityHidden(true); Text("File unavailable").font(.caption).foregroundStyle(.secondary) }
                        else { ProgressView().controlSize(.small).accessibilityLabel("Attachments") }
                    }.padding(8).frame(width: 216).frame(minHeight: 64).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
    private func isPendingVisual(_ item: ComposerAttachment) -> Bool {
        item.preview != nil || KelvinFileIdentity(name: item.name, mediaType: "").isVisual
    }
    @ViewBuilder private func pendingMedia(_ items: [ComposerAttachment]) -> some View {
        let visual = items.filter(isPendingVisual)
        let other = items.filter { !isPendingVisual($0) }
        VStack(alignment: .trailing, spacing: 8) {
            if visual.count == 1, let item = visual.first {
                pendingMediaCard(item, compact: false)
            } else if visual.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { ForEach(visual) { item in pendingMediaCard(item, compact: true) } }
                }.scrollIndicators(.hidden).frame(maxWidth: 264)
            }
            ForEach(other) { item in pendingMediaCard(item, compact: false) }
        }
    }
    private func pendingMediaCard(_ item: ComposerAttachment, compact: Bool) -> some View {
        pendingMediaContent(item, compact: compact)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: item.name))
    }
    @ViewBuilder private func pendingMediaContent(_ item: ComposerAttachment, compact: Bool) -> some View {
        if let image = item.preview {
            let ratio = image.size.height > 0 ? Double(image.size.width / image.size.height) : nil
            let size = KelvinChatMediaLayout.size(aspect: ratio, compact: compact)
            Image(uiImage: image).resizable().scaledToFit().frame(width: size.width, height: size.height)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 13))
                .clipShape(RoundedRectangle(cornerRadius: 13))
        } else if isPendingVisual(item) {
            let size = KelvinChatMediaLayout.size(aspect: nil, compact: compact)
            KelvinFileIcon(identity: .init(name: item.name, mediaType: ""), size: 56)
                .frame(width: size.width, height: size.height)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 13))
        } else {
            HStack(spacing: 8) {
                Image(systemName: "doc")
                Text(verbatim: item.name).font(.caption)
                    .lineLimit(dynamicType.isAccessibilitySize ? 3 : 2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
                .padding(8).frame(width: 216).frame(minHeight: 66)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 12))
        }
    }
    private func messageRow(_ turn: Message, linkedByMessage: [UUID: [UUID]], documentsByID: [UUID: VaultDocumentSummary]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if turn.role == .user {
                SecureVaultMessageCards(state: state, message: turn, compact: true)
                HStack(alignment: .top) {
                    Spacer(minLength: dynamicType.isAccessibilitySize ? 4 : 32)
                    VStack(alignment: .trailing, spacing: 5) {
                        if stagedTurn?.id == turn.id, !stagedAttachments.isEmpty,
                           linkedByMessage[turn.id]?.allSatisfy({ documentsByID[$0] != nil }) != true {
                            pendingMedia(stagedAttachments)
                        } else if let ids = linkedByMessage[turn.id] {
                            documentRows(ids, documentsByID: documentsByID, outgoing: true)
                        }
                        if (turn.text != KelvinLanguage.text("Attachments") || linkedByMessage[turn.id] == nil)
                            && !(turn.protectedAttachmentCount != nil && turn.text == KelvinLanguage.text("Protected attachment")) {
                            Text(turn.text).font(.body).textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 8)
                                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                    }
                }
            } else {
                if turn.passOperation != nil {
                    KelvinAnswer(text: turn.text, interactive: false)
                } else { KelvinCompletedAnswer(state: state, message: turn, speech: speech) }
            }
            if turn.role == .assistant {
                if let fact = turn.passRememberedFact {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "brain.head.profile").foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Remembered").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(fact).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        Button { forgetFact = turn.id } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                            .buttonStyle(.plain).accessibilityLabel("Remove from AI memory").disabled(state.busy)
                    }.padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 15))
                }
                SecureVaultMessageCards(state: state, message: turn, compact: true)
            }
            if turn.passOperation != .savedDocuments, let ids = turn.vaultDocumentIDs { documentRows(ids, documentsByID: documentsByID) }
        }.privacySensitive()
    }
    private enum TimelineEntry: Identifiable {
        case message(Message, String), live(UUID), saving(UUID)
        var id: String {
            switch self {
            case .message(_, let rowID): return rowID
            case .live(let parent), .saving(let parent): return KelvinChatRowIdentity.reply(parent)
            }
        }
    }
    /// Only a transient tail is appended. Stored messages and their stable
    /// identities share snapshot storage even after paging back thousands of rows.
    private struct Timeline: RandomAccessCollection {
        let messages: [Message]
        let index: KelvinTranscriptIndex
        let tail: [TimelineEntry]
        var startIndex: Int { 0 }
        var endIndex: Int { messages.count + tail.count }
        subscript(position: Int) -> TimelineEntry {
            if position < messages.count { return .message(messages[position], index.rowIDs[position]) }
            return tail[position - messages.count]
        }
    }
    private var timeline: Timeline {
        let index = state.passIndex
        var tail: [TimelineEntry] = []
        if let stagedTurn, index.messagesByID[stagedTurn.id] == nil {
            tail.append(.message(stagedTurn, KelvinChatRowIdentity.message(stagedTurn)))
        }
        if let stagedTurn, (session.running || job != nil || savingFiles),
           index.position[KelvinChatRowIdentity.reply(stagedTurn.id)] == nil {
            tail.append(savingFiles || (stagedTurn.protectedAttachmentCount ?? 0) > 0 ? .saving(stagedTurn.id) : .live(stagedTurn.id))
        }
        return Timeline(messages: state.vaultMessages, index: index, tail: tail)
    }
    private func scrollLatest(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if animated && !reduceMotion {
            withAnimation(KelvinMotion.scroll(reduceMotion)) { proxy.scrollTo("vault-chat-bottom", anchor: .bottom) }
        } else {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { proxy.scrollTo("vault-chat-bottom", anchor: .bottom) }
        }
    }
    private func cancelFollow() { followTask?.cancel(); followTask = nil }
    private func scheduleFollow(_ proxy: ScrollViewProxy) {
        guard followTask == nil, rootActive, scrollPolicy.shouldFollowLayout, !followingExplicitJump, !voiceOver else { return }
        let scope = state.workspace
        followTask = Task { @MainActor in
            defer { if !Task.isCancelled { followTask = nil } }
            await Task.yield()
            guard !Task.isCancelled, rootActive, state.workspace == scope, state.vaultAuthorized,
                  scenePhase == .active, !voiceOver, !followingExplicitJump, scrollPolicy.shouldFollowLayout else { return }
            scrollLatest(proxy, animated: false)
        }
    }
    private func requestLatest() {
        cancelFollow(); pageTask?.cancel(); pageTask = nil; pendingAnchor = nil
        scrollPolicy.requestLatest()
        jumpRequest = UUID()
    }
    private func windowStart(_ entries: Timeline) -> Int {
        entries.index.start(count: entries.count, visible: visibleCount, keeping: visibleStartID)
    }
    private func pageOlder(_ proxy: ScrollViewProxy, entries: Timeline) {
        let start = windowStart(entries)
        guard pageTask == nil, start > 0, entries.indices.contains(start) else { return }
        let anchor = entries[start].id, next = max(0, start - 40)
        cancelFollow(); scrollPolicy.pauseFollowing()
        let scope = state.workspace, epoch = state.vaultAuthorizationEpoch
        let revision = state.passHistoryRevision
        pageTask = Task { @MainActor in
            defer { if !Task.isCancelled { pageTask = nil } }
            let page = entries[next..<start]
            let texts = page.compactMap { entry -> String? in
                if case .message(let m, _) = entry, m.role == .assistant { return m.text }; return nil
            }
            await KelvinMarkdownCache.shared.warm(texts)
            guard !Task.isCancelled, scope == state.workspace, rootActive, state.vaultAuthorized,
                  epoch == state.vaultAuthorizationEpoch, revision == state.passHistoryRevision else { return }
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                visibleStartID = entries[next].id
                visibleCount = max(visibleCount, entries.count - next)
                animateAnchor = false; pendingAnchor = anchor
            }
        }
    }
    private var transcript: some View {
        let entries = timeline
        let linkedByMessage = entries.index.documentsByParent
        return ScrollViewReader { proxy in
            transcriptPresentation(proxy, entries: entries, linkedByMessage: linkedByMessage,
                                   documentsByID: hasCurrentDocuments ? documentsByID : [:])
        }
    }
    private func transcriptContent(_ proxy: ScrollViewProxy, entries: Timeline, linkedByMessage: [UUID: [UUID]], documentsByID: [UUID: VaultDocumentSummary]) -> some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if entries.isEmpty { welcome }
                    if windowStart(entries) > 0 {
                        Button { pageOlder(proxy, entries: entries) } label: {
                            Text("Load older items").opacity(pageTask == nil ? 1 : 0)
                                .overlay { if pageTask != nil { ProgressView().controlSize(.small) } }
                                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }.font(.subheadline).disabled(pageTask != nil)
                    }
                    ForEach(entries.dropFirst(windowStart(entries))) { entry in
                        Group {
                            switch entry {
                            case .message(let turn, _):
                                messageRow(turn, linkedByMessage: linkedByMessage, documentsByID: documentsByID)
                                    .transition(outgoingTransition(turn))
                            case .live:
                                if session.stopping { ProgressView().controlSize(.small).accessibilityLabel("Stop") }
                                else { KelvinLiveReplyRow(live: live) }
                            case .saving:
                                HStack(spacing: 9) {
                                    ProgressView().controlSize(.small)
                                    Text(LocalizedStringKey(savingFiles ? "Saving privately…" : "Saving protected card…")).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }.id(entry.id)
                    }
                    Color.clear.frame(height: 1).id("vault-chat-bottom")
                }.padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 16)
                    .frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .center)
            }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively).scrollEdgeEffectHidden(true, for: .all)
                .defaultScrollAnchor(entries.isEmpty ? .center : .bottom, for: .alignment)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                // VoiceOver can read an earlier row without a touch scroll.
                // Only explicit jumps should move it while new lines arrive.
                .defaultScrollAnchor(!voiceOver && scrollPolicy.shouldFollowLayout ? .bottom : nil, for: .sizeChanges)
                .onChange(of: voiceOver) { _, enabled in
                    if enabled { cancelFollow(); scrollPolicy.pauseFollowing() }
                }
                .accessibilityIdentifier("kelvin.transcript")
    }
    // Animate the local insertion only. No animation on the history container,
    // replacement of a streamed answer, vault redaction or row removal.
    private func outgoingTransition(_ turn: Message) -> AnyTransition {
        guard !reduceMotion, turn.role == .user, turn.id == stagedTurn?.id,
              turn.protectedAttachmentCount == nil, stagedAttachments.isEmpty else { return .identity }
        let arrival = AnyTransition.opacity.combined(with: .offset(y: 5))
        return .asymmetric(insertion: arrival.animation(KelvinMotion.insertion(reduceMotion)), removal: .identity)
    }
    private func transcriptTracking(_ proxy: ScrollViewProxy, entries: Timeline, linkedByMessage: [UUID: [UUID]], documentsByID: [UUID: VaultDocumentSummary]) -> some View {
        transcriptContent(proxy, entries: entries, linkedByMessage: linkedByMessage, documentsByID: documentsByID)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.height + geometry.contentInsets.bottom - geometry.contentOffset.y - geometry.containerSize.height < 72
                } action: { _, atBottom in
                    // Layout changes must not re-enable following after a reader scrolls away.
                    scrollPolicy.observeNearBottom(atBottom)
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    // Whole-line/layout changes drive scrolling, not token events.
                    // Quantize sub-point jitter from measurement and keyboard transitions.
                    ((geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height) / 4).rounded(.down)
                } action: { _, _ in
                    if scrollPolicy.shouldFollowLayout { scheduleFollow(proxy) }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .animating {
                        followingExplicitJump = scrollPolicy.followsLatest
                    } else if phase == .tracking || phase == .interacting || phase == .decelerating {
                        if !scrollPolicy.isUserScrolling {
                            cancelFollow(); pageTask?.cancel(); pageTask = nil; pendingAnchor = nil
                            followingExplicitJump = false
                            if visibleStartID == nil, let first = entries.dropFirst(windowStart(entries)).first { visibleStartID = first.id }
                            scrollPolicy.beginUserScroll()
                        }
                    } else if phase == .idle && scrollPolicy.isUserScrolling {
                        scrollPolicy.endUserScroll()
                        if scrollPolicy.shouldFollowLayout { scheduleFollow(proxy) }
                    } else if phase == .idle && followingExplicitJump {
                        followingExplicitJump = false
                        if !scrollPolicy.nearBottom { scheduleFollow(proxy) }
                    }
                }
    }
    private func transcriptPresentation(_ proxy: ScrollViewProxy, entries: Timeline, linkedByMessage: [UUID: [UUID]], documentsByID: [UUID: VaultDocumentSummary]) -> some View {
        transcriptTracking(proxy, entries: entries, linkedByMessage: linkedByMessage, documentsByID: documentsByID)
                // The geometry observer is the only automatic scroll driver.
                .onChange(of: jumpRequest) { _, _ in
                    guard rootActive, state.vaultAuthorized else { return }
                    scrollLatest(proxy, animated: !scrollPolicy.nearBottom)
                }
                // The task runs on the newly installed slice, not on a guessed
                // timer that can fire before the target exists on a slow phone.
                .task(id: pendingAnchor) {
                    guard let rowID = pendingAnchor, rootActive, state.vaultAuthorized,
                          entries.index.position[rowID] != nil else { return }
                    await Task.yield()
                    guard !Task.isCancelled, pendingAnchor == rowID, !scrollPolicy.isUserScrolling,
                          state.vaultAuthorized, state.workspace == transcriptWorkspace else { return }
                    var transaction = Transaction(animation: animateAnchor ? KelvinMotion.scroll(reduceMotion) : nil)
                    transaction.disablesAnimations = !animateAnchor || reduceMotion
                    withTransaction(transaction) { proxy.scrollTo(rowID, anchor: .top) }
                    pendingAnchor = nil
                }
                .task(id: rootActive ? state.passNavigationRevision : nil) {
                    let revision = state.passNavigationRevision
                    guard rootActive else { return }
                    guard handledTopicJump != revision else {
                        // Rejoin only if the reader was following before switching tabs.
                        if scrollPolicy.shouldFollowLayout && pendingAnchor == nil { scheduleFollow(proxy) }
                        return
                    }
                    let w = state.workspace
                    if let target = state.passTopicJump,
                       let index = entries.index.messagesByID[target] {
                        cancelFollow(); pageTask?.cancel(); pageTask = nil
                        scrollPolicy.pauseFollowing()
                        pendingAnchor = nil
                        let local = entries.messages, epoch = state.vaultAuthorizationEpoch
                        let start = max(0, index - 5), end = min(local.count, index + 10)
                        await KelvinMarkdownCache.shared.warm(local[start..<end].filter { $0.role == .assistant }.map(\.text))
                        guard !Task.isCancelled, rootActive, state.workspace == w, state.passNavigationRevision == revision,
                              epoch == state.vaultAuthorizationEpoch, state.vaultAuthorized,
                              !scrollPolicy.isUserScrolling, let current = state.passIndex.messagesByID[target] else { return }
                        let startIndex = max(0, current - 2)
                        visibleCount = max(40, state.vaultMessages.count - startIndex)
                        visibleStartID = state.passIndex.rowIDs[startIndex]
                        animateAnchor = true; pendingAnchor = state.passIndex.rowIDs[current]
                    } else if transcriptInitialized && transcriptWorkspace == w { requestLatest() }
                    handledTopicJump = revision
                }
                .task(id: state.workspace) {
                    let workspace = state.workspace
                    // TabView appearance alone must not reset a reader's position.
                    guard !transcriptInitialized || transcriptWorkspace != workspace else { return }
                    if state.passTopicJump == nil { scrollPolicy = KelvinChatFollowPolicy(); visibleCount = 40; visibleStartID = nil }
                    await Task.yield()
                    guard !Task.isCancelled, state.workspace == workspace else { return }
                    if state.passTopicJump == nil { scrollLatest(proxy, animated: false) }
                    transcriptWorkspace = workspace; transcriptInitialized = true
                }
                .overlay(alignment: .bottomTrailing) {
                    ZStack {
                        if !scrollPolicy.nearBottom && (voiceOver || !scrollPolicy.followsLatest) {
                            Button { KelvinHaptics.selection(); requestLatest() } label: {
                                Image(systemName: "chevron.down").font(.body.weight(.semibold)).frame(width: 44, height: 44)
                                    .background(KelvinDesign.surface, in: Circle())
                                    .overlay { Circle().strokeBorder(KelvinDesign.line, lineWidth: 0.5) }
                            }
                            .buttonStyle(KelvinPressStyle())
                            .accessibilityLabel("Jump to latest message")
                            .padding(12)
                            .transition(KelvinMotion.indicator(reduceMotion))
                        }
                    }
                    .animation(KelvinMotion.content(reduceMotion), value: !scrollPolicy.nearBottom && (voiceOver || !scrollPolicy.followsLatest))
                }
    }
    private func route(_ submission: ComposerSubmission) -> KelvinPassSubmissionPolicy.Route {
        let ready = rootActive && scenePhase == .active && state.workspace != nil && state.vaultAuthorized
            && !state.passChatAtLimit && !state.sessionExpired && !state.retired && !state.busy
            && !session.running && job == nil && !savingFiles && !attachmentActivity && pending == nil
            && !showConnection && !showLocalSearch && preview == nil && privateIntent == nil
            && documentRequest == nil && !secure.capture
        let input = submission.text
        let credential = KelvinPassSubmissionPolicy.isCredential(input)
        return KelvinPassSubmissionPolicy.resolve(text: input, files: !submission.attachments.isEmpty,
            fields: !secure.fields.isEmpty, ready: ready, connected: verified != nil && selected == verified,
            organize: organizeAttachment, credential: credential)
    }
    private func canSubmit(_ submission: ComposerSubmission) -> Bool {
        route(submission) != .blocked
    }
    private var hasAttachment: Bool { !secure.fields.isEmpty || !attachments.isEmpty }
    private var composer: some View {
        VStack(spacing: 4) {
            if hasAttachment {
                SecureVaultAttachmentChip(flow: secure, descriptionGoesToModel: organizeAttachment)
                    .disabled(job != nil || savingFiles)
                if verified != nil {
                    Toggle(isOn: $organizeAttachment) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Classify with ChatGPT").font(.subheadline)
                            if organizeAttachment && secure.fields.isEmpty {
                                Text("Only your description goes to ChatGPT").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, 16).frame(minHeight: 44)
                    .disabled(job != nil || savingFiles)
                    .accessibilityIdentifier("kelvin.chat.organize")
                }
            } else if verified == nil && !session.running {
                Button { presentTool(.connection) } label: {
                    Label("Connect ChatGPT", systemImage: "sparkles")
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                }.disabled(!state.canManageProvider || !toolsAvailable)
            }
            if documentReadFailed {
                HStack(spacing: 12) {
                    Text("Unable to load private files.").font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        documentReadFailed = false
                        documentRetry = UUID()
                    } label: {
                        Text("Retry").font(.subheadline.weight(.medium))
                            .frame(minWidth: KelvinDesign.target, minHeight: KelvinDesign.target)
                    }.accessibilityIdentifier("kelvin.chat.retryDocumentList")
                }.padding(.horizontal, 16)
            }
            let composerConfig = config
            KelvinDraftDock(buffer: buffer, hasAttachment: hasAttachment, needsDescription: organizeAttachment) { text in
                VStack(spacing: 0) {
                    if !notice.isEmpty || (session.interruption != nil && !hasAttachment) { noticeBar }
                    editor(text, configuration: composerConfig)
                }
            }
        }.background(KelvinDesign.dashboardBackground)
    }
    private func editor(_ text: Binding<String>, configuration: ComposerConfiguration) -> some View {
        var c = configuration
        if let reason = KelvinPassSubmissionPolicy.explanation(text.wrappedValue, attachment: hasAttachment,
                                                               organize: organizeAttachment) {
            c.submissionHint = KelvinLanguage.text(reason, locale: locale)
        } else if !hasAttachment && KelvinPassSubmissionPolicy.isCredential(text.wrappedValue) {
            c.sendTitle = KelvinLanguage.text("Review protected card", locale: locale)
            c.sendSymbol = "lock.fill"
        } else if verified == nil && !hasAttachment {
            c.submissionHint = KelvinLanguage.text("Connect ChatGPT", locale: locale)
        }
        return NativeComposer(text: text, attachments: $attachments, model: $composerModel, focused: $focused,
                   models: ["ChatGPT"], configuration: c,
                   isGenerating: session.running || (job != nil && !protectedCommit),
                   onSend: { submission in submitOnline(submission) },
                   onPassword: {
                       guard toolsAvailable, !hasAttachment else { return }
                       toolFocus.capture(.secret, focused: focused, workspace: state.workspace, epoch: state.vaultAuthorizationEpoch)
                       focused = false; secure.capture = true
                   },
                   onStop: {
                       if session.running { session.cancel() }
                       else if !protectedCommit { cancelLocal() }
                   }, canSubmit: { submission in canSubmit(submission) })
            .padding(.vertical, 6)
    }
    private var noticeBar: some View {
        let interrupted = notice.isEmpty && !hasAttachment ? session.interruption : nil
        let detail = VStack(alignment: .leading, spacing: 2) {
            Text(LocalizedStringKey(interrupted?.reason ?? notice)).font(.footnote).foregroundStyle(.primary)
            if let interrupted, interrupted.restoredRevision != session.buffer.revision {
                Text(verbatim: String(interrupted.text.prefix(120))).lineLimit(2).font(.caption).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        let layout = dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        return layout {
            if dynamicType.isAccessibilitySize {
                // Leave the editor and recovery actions reachable with the keyboard up.
                ViewThatFits(in: .vertical) {
                    detail.fixedSize(horizontal: false, vertical: true)
                    ScrollView { detail }
                }.frame(maxHeight: 108)
            } else {
                detail
            }
            HStack(spacing: 8) {
                if let interrupted, interrupted.model == verified, interrupted.historySince == directHistorySince {
                    Button { send(interrupted.text, retry: true) } label: {
                        Text("Retry").font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(!canCompose || state.busy || attachmentActivity)
                    .accessibilityIdentifier("kelvin.chat.retry")
                }
                if dynamicType.isAccessibilitySize { Spacer(minLength: 0) }
                Button {
                    if interrupted != nil { session.dismissInterruption() } else { notice = "" }
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("Close")
            }
        }.padding(.leading, 16).padding(.trailing, 4).privacySensitive()
    }

    private var chatBrowseKey: KelvinVaultBrowseKey? {
        guard rootActive, let w = state.workspace, state.vaultAuthorized, !state.sessionExpired, scenePhase == .active else { return nil }
        return state.vaultBrowseKey(workspace: w)
    }
    private var hasCurrentDocuments: Bool {
        // An unrelated recency or card change must not make file rows flash.
        guard let key = chatBrowseKey, let published = loadedDocumentKey else { return false }
        return published.matchesScope(key) && published.documentsRevision == key.documentsRevision
    }
    private func reloadDocuments() async {
        guard !Task.isCancelled, let w = state.workspace, let key = chatBrowseKey else { return }
        let attempt = UUID(); documentLoad = attempt
        if !hasCurrentDocuments || loadedDocumentRevision == nil { didLoadDocuments = false }
        documentReadFailed = false
        do {
            _ = try await state.loadVaultBrowseSnapshot(workspace: w)
            guard !Task.isCancelled, documentLoad == attempt, chatBrowseKey == key, state.workspace == w, state.vaultAuthorized, scenePhase == .active,
                  state.vaultBrowseKey(workspace: w) == key else { return }
            applyCurrentDocuments()
        } catch {
            if !Task.isCancelled, documentLoad == attempt, chatBrowseKey == key, state.workspace == w, state.vaultAuthorized, scenePhase == .active,
               state.vaultBrowseKey(workspace: w) == key {
                if !hasCurrentDocuments {
                    documents = []; documentsByID = [:]
                    loadedDocumentKey = nil; loadedDocumentRevision = nil
                }
                didLoadDocuments = true
                documentReadFailed = loadedDocumentRevision == nil
            }
        }
    }
    // A forced refresh can publish a newer snapshot under the same browse key.
    // Adopt only the currently visible revision. Never schedule a second read here.
    private func applyCurrentDocuments() {
        guard let key = chatBrowseKey, let result = state.visibleVaultBrowseSnapshot(workspace: key.workspace),
              result.key == key else { return }
        loadedDocumentKey = key
        documentReadFailed = false
        if loadedDocumentRevision != result.revision {
            loadedDocumentRevision = result.revision
            documents = result.documents
            documentsByID = result.documentsByID
        }
        didLoadDocuments = true
    }
    private func open(_ document: VaultDocumentSummary, workspace w: UUID) {
        guard rootActive, state.vaultAuthorized, scenePhase == .active, state.workspace == w else { return }
        focused = false; previewTask?.cancel()
        previewTask = Task { @MainActor in
            do {
                let value = try await state.loadPassDocument(document.id, workspace: w)
                guard !Task.isCancelled, rootActive, scenePhase == .active, state.workspace == w, state.vaultAuthorized else { return }
                preview = value
            } catch { if !Task.isCancelled && state.workspace == w && scenePhase == .active { notice = "Unable to open private file." } }
        }
    }
    private func saveAttachments(_ submission: ComposerSubmission) {
        guard rootActive, let w = state.workspace, !savingFiles, secure.fields.isEmpty else { return }
        let epoch = state.vaultAuthorizationEpoch
        let classify = organizeAttachment, model = verified
        let caption = submission.text.trimmingCharacters(in: .whitespacesAndNewlines), token = UUID()
        guard caption.isEmpty || PassCloudPrivacy.permits(caption, secrets: []) else {
            notice = KelvinLanguage.text("Use only a description, not protected values")
            return
        }
        let fallback = KelvinLanguage.text("Attachments", locale: locale)
        savingGeneration = token; savingFiles = true; focused = false; notice = ""
        localTurn = Message(id: token, role: .user, text: caption.isEmpty ? fallback : caption); stagedAttachments = submission.attachments; requestLatest()
        savingTask = Task { @MainActor in
            defer { if savingGeneration == token { savingFiles = false; savingTask = nil; localTurn = nil; stagedAttachments = [] } }
            do {
                let topic: PassOnlineTopic?
                if classify {
                    guard let model, verified == model, !caption.isEmpty, organizeAttachment,
                          savingGeneration == token, epoch == state.vaultAuthorizationEpoch else { throw KelvinError.denied }
                    topic = try await state.inferPassAttachmentTopic(caption, model: model, workspace: w, allowContext: false)
                } else { topic = nil }
                try Task.checkCancellation()
                let heading = topic?.recordTitle ?? topic?.title ?? (caption.isEmpty ? fallback : KelvinPassSubmissionPolicy.title(caption))
                let organizationEnabled = state.documentIntelligenceEnabled
                let payloads = submission.attachments.map { (name: $0.name, data: $0.data) }
                let values = try await KelvinBackground.run { try payloads.map { attachment -> VaultDocument in
                    try Task.checkCancellation()
                    // Treat the new protected container as opaque, never as image or generic preview data.
                    if KelvinVaultProjection.claims(attachment.data) || KelvinVaultProjection.claims(name: attachment.name, mediaType: "") {
                        _ = try KelvinPassEnvelope.decode(attachment.data)
                        let name = try KelvinVaultProjection.filename((attachment.name as NSString).deletingPathExtension)
                        return try VaultDocument(workspace: w, title: name, mediaType: KelvinVaultProjection.mimeType, bytes: attachment.data, cardTitle: heading, caption: caption)
                    }
                    let source = CGImageSourceCreateWithData(attachment.data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
                    let imageType = source.flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) }
                    let ext = (attachment.name as NSString).pathExtension
                    let type = imageType ?? (ext.isEmpty || ext.utf8.count > 64 ? nil : UTType(filenameExtension: ext)) ?? .data
                    var name = attachment.name
                    if ext.isEmpty, let suffix = type.preferredFilenameExtension { name += "." + suffix }
                    var document = try VaultDocument(workspace: w, title: name, mediaType: type.preferredMIMEType ?? "application/octet-stream", bytes: attachment.data, cardTitle: heading, caption: caption)
                    document.category = organizationEnabled ? .organized(document.mediaType, name: name, description: caption) : document.summary.resolvedCategory
                    return document
                } }
                try Task.checkCancellation()
                guard savingGeneration == token, rootActive, state.workspace == w, state.vaultAuthorized, epoch == state.vaultAuthorizationEpoch, scenePhase == .active else { return }
                try await state.savePassDocumentExchange(values, description: caption, workspace: w, topic: topic, requestID: token)
                if savingGeneration == token, !Task.isCancelled, rootActive, state.workspace == w,
                   state.vaultAuthorizationEpoch == epoch, state.vaultAuthorized {
                    // These summaries belong to the just-committed local batch; remove
                    // pending previews only after the authoritative IDs can render.
                    let inserted = values.map(\.summary)
                    let insertedIDs = Set(inserted.map(\.id))
                    // Do not carry older, possibly deleted summaries across a revision.
                    if !hasCurrentDocuments { documents = []; documentsByID = [:] }
                    for document in inserted { documentsByID[document.id] = document }
                    loadedDocumentKey = state.vaultBrowseKey(workspace: w)
                    loadedDocumentRevision = nil
                    documents = inserted + documents.filter { !insertedIDs.contains($0.id) }
                    fileBuffer.text = ""; attachments = []; stagedAttachments = []; organizeAttachment = false
                    if scenePhase == .active { KelvinHaptics.success() }
                }
            } catch { if !Task.isCancelled, savingGeneration == token, rootActive, state.workspace == w, scenePhase == .active { notice = KelvinLanguage.text("Could not save files. Check the description and available storage.") } }
        }
    }
    private var lockedContent: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield").font(.system(size: 36, weight: .light)).foregroundStyle(Color.accentColor)
            Text("Unlock Kelvin Pass").font(.title2.weight(.semibold))
            Button { unlock() } label: { Text("Unlock Vault").padding(.horizontal, 20).frame(minHeight: 44) }.buttonStyle(.borderedProminent).disabled(unlockTask != nil)
            if unlockTask != nil { ProgressView() }
            if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.caption).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(24)
    }
    private func unlock() {
        guard unlockTask == nil, scenePhase == .active else { return }
        notice = ""
        unlockTask = Task { @MainActor in
            defer { unlockTask = nil }
            do { try await state.authorizeVaultAccess() }
            catch { if !Task.isCancelled { notice = KelvinLanguage.text("Operation not authorized or unavailable") } }
        }
    }
    var body: some View {
        passReviewSurface
    }
    private var passHostSurface: some View {
        NativeComposerHost(focused: focused, keyboardVisibilityChanged: keyboardVisibilityChanged) {
            if state.vaultAuthorized { transcript } else { lockedContent }
        } composer: {
            if state.vaultAuthorized { composer } else { EmptyView() }
        } bottomBar: { EmptyView() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { newTaskDraft() } label: {
                        Label("New task draft", systemImage: "square.and.pencil")
                    }
                    .disabled(preventsNavigation || state.store == nil)
                    .accessibilityIdentifier("kelvin.chat.newDraft")
                    Button { presentTool(.search) } label: { Label("Search Vault", systemImage: "magnifyingglass") }
                        .disabled(!toolsAvailable)
                        .accessibilityIdentifier("kelvin.chat.searchVault")
                    if directHistorySince != nil {
                        Button { disableDirectChat() } label: { Label("Reset AI context permission", systemImage: "checkmark.shield") }
                    }
                    Button { presentDocumentAction(.help) } label: { Label("Kelvin Documents", systemImage: "lock.doc") }.disabled(!documentActionsReady)
                    if state.documentIntelligenceEnabled {
                        Button { organizeExisting() } label: { Label("Organize files on device", systemImage: "sparkles") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More")
                .accessibilityIdentifier("kelvin.chat.actions")
                .disabled(!state.vaultAuthorized || state.workspace == nil || state.busy || session.running || attachmentActivity || job != nil || savingFiles)
            }
            ToolbarItem(placement: .principal) {
                KelvinChatHeader(title: "Kelvin", connected: verified != nil && account.inferenceTested, modelName: verified.map { String($0.dropFirst(7)) }) { presentTool(.connection) }
                    .disabled(!state.canManageProvider || !toolsAvailable)
            }
        }
    }
    private var toolsAvailable: Bool {
        rootActive && scenePhase == .active && state.vaultAuthorized && !state.sessionExpired &&
        !state.retired && state.workspace != nil && UIApplication.shared.isProtectedDataAvailable &&
        !showConnection && !showLocalSearch && preview == nil && documentRequest == nil &&
        privateIntent == nil && !session.running && !attachmentActivity && job == nil && !savingFiles && pending == nil
    }
    private func presentTool(_ surface: KelvinFocusReturn.Surface) {
        guard toolsAvailable, surface == .connection || surface == .search else { return }
        toolFocus.capture(surface, focused: focused && secure.fields.isEmpty && !secure.capture,
                          workspace: state.workspace, epoch: state.vaultAuthorizationEpoch)
        focused = false
        if surface == .connection { showConnection = true }
        else { showLocalSearch = true }
    }
    private func resumeTool(_ surface: KelvinFocusReturn.Surface) {
        if toolFocus.consume(surface, workspace: state.workspace, epoch: state.vaultAuthorizationEpoch,
                             permitted: toolsAvailable && !secure.capture && secure.fields.isEmpty) {
            focused = true
        }
    }
    private var passSearchSurface: some View {
        passHostSurface
        .sheet(isPresented: $showLocalSearch, onDismiss: {
            if let document = pendingLocalPreview {
                pendingLocalPreview = nil
                toolFocus.cancel()
                if toolsAvailable, let w = state.workspace { open(document, workspace: w) }
            } else { resumeTool(.search) }
        }) {
            KelvinPassLocalSearch(state: state, isPresented: $showLocalSearch) { document in
                pendingLocalPreview = document
                showLocalSearch = false
            }
        }
    }
    private var passConnectionSurface: some View {
        passSearchSurface
        .sheet(isPresented: $showConnection, onDismiss: { resumeTool(.connection) }) {
            NavigationStack {
                ScrollView {
                    KelvinDirectSIWCCard(enabled: state.canManageProvider && job == nil && pending == nil, select: { model in
                        state.setPassOfflineMode(false); refreshProviderModel(); selected = model; showConnection = false; notice = ""
                    }, autoSelect: true).padding(KelvinDesign.pageInset)
                }.navigationTitle("ChatGPT").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showConnection = false } } }
            }.presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        .background(KelvinDesign.dashboardBackground.ignoresSafeArea())
        .toolbarBackground(KelvinDesign.dashboardBackground, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }
    private var passLifecycleSurface: some View {
        passConnectionSurface
        .task { loadDirectConsent(); refreshProviderModel(); selected = verified; navigationBlocked(rootActive && preventsNavigation) }
        .task(id: locale.identifier) {
            let identifier = locale.identifier
            let available = SFSpeechRecognizer.supportedLocales().map(\.identifier)
            dictationLanguage = KelvinLanguage.supportedSpeechLocale(identifier, supported: available)
        }
        .task(id: chatBrowseKey) { if chatBrowseKey != nil { await reloadDocuments() } }
        .task(id: documentRetry) {
            guard let ticket = documentRetry else { return }
            await reloadDocuments()
            if documentRetry == ticket { documentRetry = nil }
        }
        .onChange(of: state.vaultBrowseSnapshot?.revision) { _, _ in applyCurrentDocuments() }
        .onChange(of: rootActive) { _, active in
            if active { refreshProviderModel(); navigationBlocked(preventsNavigation) }
            else { releaseHiddenChat() }
        }
        .onChange(of: attachments.map(\.id)) { _, ids in
            organizeAttachment = false
            if ids.isEmpty { fileBuffer.text = "" }
        }
        .onChange(of: secure.fields.isEmpty) { _, empty in
            organizeAttachment = false
            if empty { protectedBuffer.text = "" }
        }
        .onChange(of: secure.capture) { _, open in if open { organizeAttachment = false } }
        .onChange(of: account.connectionRevision) { _, _ in refreshProviderModel() }
        .onChange(of: state.passOfflineMode) { _, _ in refreshProviderModel() }
        .onChange(of: preventsNavigation) { _, blocked in navigationBlocked(rootActive && blocked) }
        .onChange(of: state.vaultAuthorized) { _, allowed in
            if !allowed { clearPrivateState() }
        }
        .fullScreenCover(item: $preview) { document in
            if KelvinVaultProjection.claims(document.bytes) || KelvinVaultProjection.claims(name: document.title, mediaType: document.mediaType) { KelvinVaultProtectedPassViewer(state: state, document: document) }
            else { KelvinPassDocumentViewer(document: document) }
        }
        .onChange(of: verified) { _, model in selected = model; organizeAttachment = false; if model == nil && !account.connected { disableDirectChat() } }
        .onChange(of: account.connected) { _, connected in if !connected { disableDirectChat() } }
        .onChange(of: locale.identifier) { _, _ in speech.stop() }
        .onDisappear { if !rootActive || state.sessionExpired || state.retired { releaseHiddenChat() } }
    }
    private func clearPrivateState() {
        toolFocus.cancel()
        forgetFact = nil; pendingLocalPreview = nil
        cancelFollow(); pageTask?.cancel(); pageTask = nil
        didLoadDocuments = false
        documentRequest = nil
        stop(); cancelSavingFiles(); previewTask?.cancel(); unlockTask?.cancel()
        previewTask = nil; preview = nil; focused = false
        privateIntent = nil; showLocalSearch = false
        pending = nil; pendingSubmission = nil
        documents = []; documentsByID = [:]; documentLoad = UUID(); loadedDocumentRevision = nil
        loadedDocumentKey = nil; documentReadFailed = false; documentRetry = nil
        protectedBuffer.text = ""; fileBuffer.text = ""; organizeAttachment = false
        attachments = []; secure.reset()
        visibleCount = 40; visibleStartID = nil; handledTopicJump = nil
        transcriptInitialized = false; transcriptWorkspace = nil
        scrollPolicy = KelvinChatFollowPolicy()
    }
    private var passPrivacySurface: some View {
        passLifecycleSurface
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { clearPrivateState(); showConnection = false }
            else if phase == .active { refreshProviderModel() }
        }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in
            // The epoch may change even when both snapshots say "unlocked".
            clearPrivateState()
        }
        .onChange(of: state.workspace) { _, _ in clearPrivateState() }
        .onChange(of: state.session.account.id) { _, _ in
            clearPrivateState()
            showConnection = false
            loadDirectConsent()
        }
    }
    private var passReviewSurface: some View {
        passPrivacySurface
        .confirmationDialog("Remove from AI memory", isPresented: Binding(get: { forgetFact != nil }, set: { if !$0 { forgetFact = nil } })) {
            Button("Remove", role: .destructive) { if let id = forgetFact { forgetFact = nil; Task { await state.forgetPassFact(id) } } }
            Button("Cancel", role: .cancel) { forgetFact = nil }
        } message: { Text("The conversation remains visible, but this saved fact and its original exchange will no longer be sent as AI context.") }
        .onChange(of: state.sessionExpired) { _, expired in
            if expired { clearPrivateState(); showConnection = false }
        }
        .sheet(item: $documentRequest, onDismiss: {
            resumeTool(.documents)
            Task { await reloadDocuments() }
        }) { request in
            KelvinPrivateDocumentActionSheet(state: state, request: request)
        }
        .sheet(isPresented: $secure.capture, onDismiss: { resumeTool(.secret) }) {
            SecureVaultCapture(flow: secure).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .sheet(item: $privateIntent) { intent in if let w = state.workspace { VaultIntentSheet(state: state, workspace: w, intent: intent) } }
        .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil; pendingSubmission = nil } }), onDismiss: { resumeTool(.consent) }) {
            NavigationStack {
                Form {
                    Section { Text("Allow ChatGPT to use ordinary chat, remembered facts and safe Vault descriptions to connect discussions and find records? Passwords, secret fields and file contents stay on your device. Use protected cards for secrets. You can reset this permission in the chat menu.").font(.subheadline) }
                    Section("AI context") { Label("Protected contents are never sent", systemImage: "lock.shield") }
                    Section {
                        Button("Allow and continue") { approvePending(once: false) }
                            .accessibilityIdentifier("kelvin.chat.context")
                    }
                    Section {
                        Button("Send once") { approvePending(once: true) }
                            .accessibilityIdentifier("kelvin.chat.once")
                    } footer: {
                        Text("Send only this message without past conversations.")
                    }
                }.navigationTitle("ChatGPT privacy").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pending = nil; pendingSubmission = nil } }
                }
            }.privacySensitive()
        }
    }
    private func organizeExisting() {
        guard job == nil, let w = state.workspace else { return }
        let id = UUID(); generation = id
        job = Task { @MainActor in
            defer { if generation == id { job = nil } }
            do {
                try await state.organizePassDocuments(workspace: w)
                guard generation == id, !Task.isCancelled else { return }
                await reloadDocuments()
                if generation == id, !Task.isCancelled { notice = KelvinLanguage.text("File organization complete.") }
            } catch { if generation == id, !Task.isCancelled { notice = KelvinLanguage.text("Local organization unavailable. Your files remain saved.") } }
        }
    }
    private func submitOnline(_ submission: ComposerSubmission, once: Bool = false) {
        guard submission.attachments.map(\.id) == attachments.map(\.id) else { return }
        let text = submission.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch route(submission) {
        case .blocked: return
        case .credential:
            guard let credential = PassLocalDialogue.credential(text) else { return }
            // Remove the raw command before showing a local review. No model,
            // consent sheet or transcript ever receives the secret.
            session.buffer.text = ""
            organizeAttachment = false
            protectedBuffer.text = credential.title
            secure.fields = [.init(label: credential.label, value: credential.value)]
            focused = false
            notice = ""
        case .files:
            saveAttachments(submission)
        case .card:
            saveProtected(text)
        case .chat:
            guard PassCloudPrivacy.permits(text, secrets: []) else {
                notice = KelvinLanguage.text("Use only a description, not protected values")
                return
            }
            if directHistorySince == nil && !once {
                toolFocus.capture(.consent, focused: focused, workspace: state.workspace, epoch: state.vaultAuthorizationEpoch)
                focused = false
                pendingSubmission = submission
                pending = "AI context"
                return
            }
            send(text, once: once)
        }
    }
    private func approvePending(once: Bool) {
        let submission = pendingSubmission
        pendingSubmission = nil
        pending = nil
        guard let submission, submission.attachments.isEmpty, !hasAttachment,
              submission.text.trimmingCharacters(in: .whitespacesAndNewlines) == draft.trimmingCharacters(in: .whitespacesAndNewlines),
              route(submission) == .chat else { return }
        if !once { enableDirectChat() }
        toolFocus.cancel()
        submitOnline(submission, once: once)
    }
    private func cancelSavingFiles() {
        savingGeneration = UUID()
        savingTask?.cancel(); savingTask = nil
        savingFiles = false; stagedAttachments = []; localTurn = nil
    }
    private func releaseHiddenChat() {
        toolFocus.cancel()
        forgetFact = nil; navigationBlocked(false); focused = false; keyboardVisibilityChanged(false)
        cancelFollow(); pageTask?.cancel(); pageTask = nil
        if scrollPolicy.isUserScrolling { scrollPolicy.endUserScroll() }
        let safe = state.vaultAuthorized && !state.sessionExpired && !state.retired && scenePhase != .background
        if !safe { session.invalidate() }
        else if KelvinPassSubmissionPolicy.isCredential(session.buffer.text) {
            session.buffer.text = ""
        }
        cancelLocal(); cancelSavingFiles(); documentRequest = nil
        previewTask?.cancel(); previewTask = nil; preview = nil; unlockTask?.cancel()
        protectedBuffer.text = ""; fileBuffer.text = ""; organizeAttachment = false
        secure.reset(); attachments = []; attachmentActivity = false
        if !safe {
            documents = []; documentsByID = [:]; documentLoad = UUID(); loadedDocumentRevision = nil
            loadedDocumentKey = nil; documentReadFailed = false; documentRetry = nil; didLoadDocuments = false
        }
        pending = nil; pendingSubmission = nil; pendingLocalPreview = nil
        showLocalSearch = false; privateIntent = nil; showConnection = false
    }
    private func cancelLocal() {
        pendingAnchor = nil; followingExplicitJump = false; notice = ""
        generation = UUID(); localTurn = nil; protectedCommit = false
        speech.stop(); job?.cancel(); job = nil
    }
    private func stop() {
        session.invalidate()
        cancelLocal()
        protectedBuffer.text = ""; fileBuffer.text = ""; organizeAttachment = false
        attachmentActivity = false
    }
    private func saveProtected(_ text: String) {
        guard job == nil, let w = state.workspace, !secure.fields.isEmpty else { return }
        let id = UUID(), epoch = state.vaultAuthorizationEpoch
        let model = verified
        let classify = organizeAttachment
        generation = id; notice = ""; focused = false
        let fields = secure.fields
        guard text.isEmpty || PassCloudPrivacy.permits(text, secrets: fields.map(\.value)) else {
            notice = KelvinLanguage.text("Use only a description, not protected values")
            return
        }
        let description = text.isEmpty ? KelvinLanguage.text("Protected attachment") : text
        // The transient bubble holds only the description and the field count.
        localTurn = Message(id: id, role: .user, text: description, protectedAttachmentCount: secure.fields.count)
        requestLatest()
        job = Task { @MainActor in
            defer { if generation == id { job = nil; localTurn = nil; protectedCommit = false } }
            do {
                let metadata: VaultCardMetadata
                let topic: PassOnlineTopic?
                if classify {
                    guard let model, model == verified, !text.isEmpty, generation == id, organizeAttachment,
                          state.workspace == w, state.vaultAuthorizationEpoch == epoch, state.vaultAuthorized,
                          rootActive, scenePhase == .active, !Task.isCancelled else { throw KelvinError.denied }
                    metadata = try await state.classifyProtectedDescriptionOnline(text, labels: fields.map(\.label), stagedValues: fields.map(\.value), workspace: w, model: model)
                    try Task.checkCancellation()
                    guard generation == id, state.workspace == w, epoch == state.vaultAuthorizationEpoch,
                          rootActive, scenePhase == .active, organizeAttachment, model == verified else { return }
                    topic = try await state.inferPassAttachmentTopic(text, model: model, workspace: w, stagedValues: fields.map(\.value), allowContext: false)
                } else {
                    metadata = KelvinPassSubmissionPolicy.localCard(description: description, labels: fields.map(\.label))
                    topic = nil
                }
                try Task.checkCancellation()
                guard generation == id, state.workspace == w, state.vaultAuthorizationEpoch == epoch,
                      rootActive, scenePhase == .active, state.vaultAuthorized else { return }
                protectedCommit = true
                _ = try await state.saveVaultCard(workspace: w, metadata: metadata, fields: fields, description: text,
                                                  privateChat: true, requestID: id, topic: topic)
                if generation == id, state.workspace == w, state.vaultAuthorizationEpoch == epoch {
                    protectedBuffer.text = ""
                    secure.clearDraft()
                    organizeAttachment = false
                    if scenePhase == .active { KelvinHaptics.success() }
                }
            } catch {
                if generation == id && !Task.isCancelled { notice = KelvinLanguage.text("Unable to save protected attachment. Retry.") }
            }
        }
    }
    private func send(_ text: String, once: Bool = false, retry: Bool = false) {
        guard canCompose, !attachmentActivity, !hasAttachment, !secure.capture, !savingFiles,
              scenePhase == .active, state.vaultAuthorized, !state.passChatAtLimit,
              let model = selected, model == verified, state.workspace != nil else { return }
        let since = once ? nil : directHistorySince
        guard session.start(text, state: state, model: model, historySince: since, retry: retry) else { return }
        notice = ""
        speech.stop()
        requestLatest()
    }

}

// The sheet owns its query. Typing does not invalidate the chat transcript.
// Match identifiers are valid only for a single published, authorized revision.
private struct KelvinPassSearchKey: Equatable, Sendable {
    let scope: KelvinVaultBrowseKey
    let revision: UUID?
    let query: String
    let retry: UUID

    func accepts(_ snapshot: KelvinVaultBrowseSnapshot) -> Bool {
        scope == snapshot.key && revision == snapshot.revision
    }

    func accepts(_ result: KelvinVaultMatches) -> Bool {
        revision == result.request.revision && query == result.request.query
    }

    func search(_ snapshot: KelvinVaultBrowseSnapshot) async throws -> KelvinVaultMatches? {
        try Task.checkCancellation()
        guard accepts(snapshot) else { throw CancellationError() }
        guard !query.isEmpty else { return nil }
        let request = KelvinVaultMatches.Request(revision: snapshot.revision, query: query)
        try await Task.sleep(for: .milliseconds(100))
        return try await KelvinBackground.run {
            try KelvinVaultMatches(request: request, snapshot: snapshot)
        }
    }
}

@MainActor private struct KelvinPassLocalSearch: View {
    @ObservedObject var state: AppState
    @Binding var isPresented: Bool
    let select: (VaultDocumentSummary) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var query = ""
    @State private var retry = UUID()
    @State private var authorizedRevision: UUID?
    @State private var matches: KelvinVaultMatches?
    @State private var failed: KelvinPassSearchKey?
    @State private var waiting: KelvinPassSearchKey?

    private var key: KelvinPassSearchKey? {
        guard isPresented, phase == .active, let w = state.workspace, state.vaultAuthorized,
              !state.sessionExpired, !state.retired, UIApplication.shared.isProtectedDataAvailable else { return nil }
        let scope = state.vaultBrowseKey(workspace: w)
        let snapshot = state.visibleVaultBrowseSnapshot(workspace: w)
        let revision = snapshot?.key == scope ? snapshot?.revision : nil
        return .init(scope: scope, revision: revision,
                     query: query.trimmingCharacters(in: .whitespacesAndNewlines), retry: retry)
    }

    var body: some View {
        let request = key
        NavigationStack {
            ScrollView {
                if let request {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if failed == request {
                            Text("Local search failed.").foregroundStyle(.secondary)
                            Button { retry = UUID() } label: { Text("Retry").frame(minWidth: 44, minHeight: 44) }
                        } else if let snapshot = state.visibleVaultBrowseSnapshot(workspace: request.scope.workspace),
                                  request.accepts(snapshot), authorizedRevision == snapshot.revision, request.query.isEmpty {
                            if snapshot.items.isEmpty && snapshot.documents.isEmpty { empty }
                            ForEach(snapshot.items) { item in SecureVaultNativeCard(state: state, item: item) }
                            ForEach(snapshot.documents) { file in document(file, request) }
                        } else if let snapshot = state.visibleVaultBrowseSnapshot(workspace: request.scope.workspace),
                                  request.accepts(snapshot), let matches, request.accepts(matches) {
                            if matches.rankedItems.isEmpty && matches.orderedDocuments.isEmpty { empty }
                            ForEach(matches.rankedItems, id: \.self) { id in
                                if let item = snapshot.itemsByID[id] { SecureVaultNativeCard(state: state, item: item) }
                            }
                            ForEach(matches.orderedDocuments, id: \.self) { id in
                                if let file = snapshot.documentsByID[id] { document(file, request) }
                            }
                        } else if waiting == request {
                            ProgressView().accessibilityLabel("Searching Vault…").frame(maxWidth: .infinity).padding()
                        }
                    }.padding(16)
                }
            }
            .searchable(text: $query, prompt: Text("Search on device"))
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Search Vault").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button("Done") { isPresented = false }.accessibilityIdentifier("kelvin.chat.searchDone")
            } }
        }.privacySensitive()
        .task(id: request) { await update(request) }
        .task(id: request) {
            guard let request, request.revision == nil || !request.query.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled, key == request, matches == nil, failed == nil { waiting = request }
        }
    }

    private var empty: some View {
        ContentUnavailableView("No matching records.", systemImage: "magnifyingglass")
    }

    private func document(_ file: VaultDocumentSummary, _ request: KelvinPassSearchKey) -> some View {
        KelvinPassDocumentCard(state: state, workspace: request.scope.workspace, document: file) {
            guard key == request, (try? state.checkTransfer(request.scope.epoch)) != nil else { return }
            select(file)
        }
    }

    private func update(_ request: KelvinPassSearchKey?) async {
        guard !Task.isCancelled, key == request else { return }
        matches = nil
        failed = nil
        waiting = nil
        guard let request else { authorizedRevision = nil; return }
        do {
            let w = request.scope.workspace
            guard let snapshot = state.visibleVaultBrowseSnapshot(workspace: w), request.accepts(snapshot) else {
                // Publishing a new revision triggers its own keyed task. A cached
                // query never repeats the initial load on each keystroke.
                _ = try await state.loadVaultBrowseSnapshot(workspace: w)
                return
            }
            let result = try await request.search(snapshot)
            try Task.checkCancellation()
            try state.checkTransfer(request.scope.epoch)
            guard key == request else { return }
            authorizedRevision = snapshot.revision
            matches = result
        } catch {
            guard !Task.isCancelled, key == request else { return }
            failed = request
        }
    }
}

// Local-only attachment cards. Neither file bytes nor metadata enter model history.
@MainActor private struct KelvinPassDocumentCard: View {
    @ObservedObject var state: AppState
    let workspace: UUID
    let document: VaultDocumentSummary
    var showCaption = false
    @Environment(\.dynamicTypeSize) private var dynamicType
    var compactMedia = false
    let open: () -> Void
    private var fileIdentity: KelvinFileIdentity { .init(name: document.title, mediaType: document.mediaType) }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showCaption, let title = document.cardTitle, !title.isEmpty { Text(title).font(.subheadline.weight(.semibold)).lineLimit(dynamicType.isAccessibilitySize ? nil : 2) }
            Button(action: open) {
                if fileIdentity.isVisual {
                    let size = KelvinChatMediaLayout.size(aspect: document.imageGeometry?.aspectRatio, compact: compactMedia)
                    KelvinFilePreview(state: state, workspace: workspace, document: document, size: size.width, previewPixels: 640, fitImage: true,
                        presentationWidth: size.width, presentationHeight: size.height)
                        .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 13))
                } else {
                    HStack(spacing: 9) {
                        KelvinFileIcon(identity: fileIdentity, size: 48)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(document.cardTitle ?? document.title).font(.subheadline.weight(.medium))
                                .lineLimit(dynamicType.isAccessibilitySize ? nil : 1).truncationMode(.middle)
                                .fixedSize(horizontal: false, vertical: true)
                            KelvinLocalizedByteCount(bytes: Int64(document.byteCount)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 3)
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }.padding(9).frame(maxWidth: dynamicType.isAccessibilitySize ? .infinity : 240, alignment: .leading)
                        .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }.buttonStyle(.plain).accessibilityLabel(Text(document.title))
            if showCaption {
                if let caption = document.caption, !caption.isEmpty { Text(caption).font(.subheadline).fixedSize(horizontal: false, vertical: true) }
                Label(KelvinLanguage.text(document.resolvedCategory.rawValue.capitalized), systemImage: "lock").font(.caption2).foregroundStyle(.secondary)
            }
        }.privacySensitive()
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
// Scale the visible photograph, not the black space around it. A panoramic
// photo at 2x may still fit vertically and should not scroll into empty space.
private enum KelvinPassPhotoLayout {
    static func scale(_ value: CGFloat) -> CGFloat {
        value.isFinite ? min(4, max(1, value)) : 1
    }
    static func size(image: CGSize, viewport: CGSize, zoom: CGFloat) -> CGSize {
        guard image.width.isFinite, image.height.isFinite, viewport.width.isFinite, viewport.height.isFinite,
              min(image.width, image.height, viewport.width, viewport.height) > 0 else { return .zero }
        let ratio = min(viewport.width / image.width, viewport.height / image.height) * scale(zoom)
        return CGSize(width: image.width * ratio, height: image.height * ratio)
    }
}

@MainActor struct KelvinPassDocumentViewer: View {
    let document: VaultDocument
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var copyURL: URL?
    @State private var export = false
    @State private var sharing = false
    @State private var notice = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @State private var preparing = true
    @State private var image: UIImage?
    @State private var generation = UUID()
    @State private var exportJob: Task<Void, Never>?
    private var canExport: Bool {
        phase == .active && !preparing && !sharing && !export && exportJob == nil
    }
    private var imageFile: Bool { KelvinFileIdentity(name: document.title, mediaType: document.mediaType).kind == .photos }
    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    GeometryReader { geo in
                        let fitted = KelvinPassPhotoLayout.size(image: image.size, viewport: geo.size, zoom: zoom * pinch)
                        ScrollView([.horizontal, .vertical], showsIndicators: false) {
                            Image(uiImage: image).resizable().scaledToFit()
                                .frame(width: fitted.width, height: fitted.height)
                                .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                                .contentShape(Rectangle())
                                .gesture(MagnifyGesture()
                                    .updating($pinch) { value, state, _ in
                                        if value.magnification.isFinite { state = value.magnification }
                                    }
                                    .onEnded { value in zoom = KelvinPassPhotoLayout.scale(zoom * value.magnification) })
                                .onTapGesture(count: 2) { setZoom(zoom == 1 ? 2 : 1) }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text(verbatim: document.title))
                                .accessibilityValue(Text(Double(zoom), format: .percent.precision(.fractionLength(0))))
                                .accessibilityAdjustableAction { direction in
                                    switch direction {
                                    case .increment: setZoom(zoom + 0.5)
                                    case .decrement: setZoom(zoom - 0.5)
                                    @unknown default: break
                                    }
                                }
                        }
                        .defaultScrollAnchor(.center, for: .sizeChanges)
                        .defaultScrollAnchor(.center, for: .alignment)
                        .background(.black)
                    }
                } else if let url = copyURL, QLPreviewController.canPreview(url as NSURL) {
                    KelvinPassQuickLook(url: url)
                } else if preparing {
                    ProgressView().accessibilityLabel(Text(verbatim: document.title))
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            KelvinFileIcon(identity: .init(name: document.title, mediaType: document.mediaType), size: 100)
                            Text(document.title).font(.headline).multilineTextAlignment(.center)
                            KelvinLocalizedByteCount(bytes: Int64(document.bytes.count)).font(.subheadline).foregroundStyle(.secondary)
                            Text("Preview unavailable. You can save or share the original file.").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }.padding(24).frame(maxWidth: .infinity)
                    }.defaultScrollAnchor(.center, for: .alignment)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).privacySensitive()
                .navigationTitle(document.title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close") }
                    ToolbarItem(placement: .topBarTrailing) {
                        if image != nil {
                            Button { saveImage() } label: { Image(systemName: "square.and.arrow.down") }
                                .accessibilityLabel("Save image").disabled(!canExport)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { prepareExport(share: false) } label: { Label("Save to Files", systemImage: "square.and.arrow.down") }
                            Button { prepareExport(share: true) } label: { Label("Share a copy", systemImage: "square.and.arrow.up") }
                        } label: {
                            if exportJob != nil { ProgressView().controlSize(.small) }
                            else { Image(systemName: "ellipsis") }
                        }.accessibilityLabel("File actions").disabled(!canExport)
                    }
                }
                .toolbarBackground(image != nil ? Color.black : KelvinDesign.background, for: .navigationBar)
                .toolbarColorScheme(image != nil ? .dark : nil, for: .navigationBar)
                .background(image != nil ? Color.black : KelvinDesign.background)
        }
        .task {
            let token = generation, source = document
            defer { if token == generation { preparing = false } }
            do {
                if imageFile {
                    let thumbnail = try await KelvinBackground.run { KelvinImageBudget.thumbnail(source.bytes, pixels: 4096) }
                    try Task.checkCancellation()
                    guard generation == token, phase != .background else { return }
                    image = thumbnail.map { UIImage(cgImage: $0) }
                } else if copyURL == nil {
                    let url = try await Self.makeCopy(source)
                    guard !Task.isCancelled, generation == token, phase != .background, copyURL == nil else {
                        Self.removeCopy(url); return
                    }
                    copyURL = url
                }
            } catch { if !Task.isCancelled, generation == token { notice = "Unable to prepare file preview." } }
        }

        .sheet(isPresented: $export, onDismiss: discardImageCopy) { if let url = copyURL { KelvinPassExportPicker(url: url) } }
        .sheet(isPresented: $sharing, onDismiss: discardImageCopy) { if let url = copyURL { KelvinPassShareSheet(url: url) } }
        .alert("Kelvin", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) { Button("OK") { notice = "" } } message: { Text(notice) }
        .onChange(of: phase) { _, value in if value == .background { cleanup(); dismiss() } }
        .onDisappear { cleanup() }
    }
    private func setZoom(_ value: CGFloat) {
        withAnimation(KelvinMotion.selection(reduceMotion)) {
            zoom = KelvinPassPhotoLayout.scale(value)
        }
    }
    private func discardImageCopy() {
        // Quick Look needs its file until the viewer closes. An image is already decoded.
        guard imageFile, let copyURL else { return }
        Self.removeCopy(copyURL)
        self.copyURL = nil
    }
    private func prepareExport(share: Bool) {
        guard canExport else { return }
        let token = generation, source = document
        exportJob = Task { @MainActor in
            defer { if generation == token { exportJob = nil } }
            do {
                if copyURL == nil {
                    let url = try await Self.makeCopy(source)
                    guard !Task.isCancelled, generation == token, phase != .background else { Self.removeCopy(url); return }
                    if copyURL == nil { copyURL = url } else { Self.removeCopy(url) }
                }
                guard !Task.isCancelled, generation == token else { return }
                if share { sharing = true } else { export = true }
            } catch { if !Task.isCancelled, generation == token { notice = "Unable to prepare file preview." } }
        }
    }
    nonisolated private static func makeCopy(_ source: VaultDocument) async throws -> URL {
        try await KelvinBackground.run {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KelvinPassPreview", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
            let filename = (source.title as NSString).lastPathComponent
            guard !filename.isEmpty, filename != ".", filename != "..", filename == source.title else { throw KelvinError.invalidInput }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(filename, isDirectory: false)
            do {
                try Task.checkCancellation()
                try source.bytes.write(to: url, options: [.atomic, .completeFileProtection])
                try Task.checkCancellation()
                return url
            } catch { try? FileManager.default.removeItem(at: folder); throw error }
        }
    }
    nonisolated private static func removeCopy(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    private func cleanup() {
        generation = UUID(); exportJob?.cancel(); exportJob = nil; image = nil
        if let copyURL { Self.removeCopy(copyURL) }; copyURL = nil
    }
    private func saveImage() {
        guard canExport, image != nil else { return }
        let token = generation
        exportJob = Task { @MainActor in
            defer { if token == generation { exportJob = nil } }
            guard !Task.isCancelled, token == generation else { return }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard !Task.isCancelled, token == generation, phase != .background else { return }
            guard status == .authorized || status == .limited else { notice = "Allow Photos access to save a copy."; return }
            do {
                let data = document.bytes
                try await PHPhotoLibrary.shared().performChanges { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }
                if token == generation { notice = "Image saved." }
            } catch { if token == generation { notice = "Unable to save image." } }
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

// MARK: - Kelvin Private Intelligence / protected document actions
// Requests carry only an ephemeral intent and its host authorization epoch. No history or provider data.
struct KelvinPrivateDocumentRequest: Identifiable {
    let id = UUID()
    let workspace: UUID
    let authorization: UUID
    let intent: KelvinPrivateDocumentIntent
    var prefersRecovery = false
}

// Preserve the stricter whole-word policy for protected document commands.
// The general Vault search ranks fuzzy matches and must not broaden this list.
private struct KelvinPassDocumentLookup: Equatable, Sendable {
    let revision: Int
    let query: String
    let retry: UUID

    func match(_ files: [VaultDocumentSummary]) async throws -> [VaultDocumentSummary] {
        try Task.checkCancellation()
        guard !query.isEmpty else { return files }
        guard query.utf8.count <= 2500 else { return [] }
        try await Task.sleep(for: .milliseconds(100))
        return try await KelvinBackground.run {
            try files.filter {
                try Task.checkCancellation()
                return KelvinPrivateDocumentSelection.matches(query: query, metadata: [$0.title, $0.cardTitle ?? ""])
            }
        }
    }
}

@MainActor struct KelvinPrivateDocumentActionSheet: View {
    @ObservedObject var state: AppState
    let request: KelvinPrivateDocumentRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var intent: KelvinPrivateDocumentIntent
    @State private var records: [VaultItemSummary] = []
    @State private var initialIDs = Set<UUID>()
    @State private var documents: [VaultDocumentSummary] = []
    @State private var documentsRevision: Int?
    @State private var results: (lookup: KelvinPassDocumentLookup, files: [VaultDocumentSummary])?
    @State private var failedLookup: KelvinPassDocumentLookup?
    @State private var retry = UUID()
    @State private var query = ""
    @State private var loaded = false
    @State private var failure = false
    @State private var filePicker = false
    @State private var viewer: VaultDocument?
    @State private var openJob: Task<Void, Never>?

    init(state: AppState, request: KelvinPrivateDocumentRequest) {
        self.state = state; self.request = request
        _intent = State(initialValue: request.intent)
        if case .open(let value) = request.intent { _query = State(initialValue: value) }
    }
    private var permitted: Bool {
        phase == .active && state.workspace == request.workspace && state.vaultAuthorized && !state.sessionExpired &&
        state.kelvinDocumentAuthorizationToken(workspace: request.workspace) == request.authorization
    }
    var body: some View {
        Group {
            if state.workspace == request.workspace && state.vaultAuthorized && !state.sessionExpired && state.vaultAuthorizationEpoch == request.authorization { content }
            else { KelvinPrivacyShield(compact: true) }
        }
            .privacySensitive()

            .onChange(of: phase) { _, value in if value == .background { close() } }
            .onChange(of: state.workspace) { _, value in if value != request.workspace { close() } }
            .onChange(of: state.vaultAuthorizationEpoch) { _, epoch in if epoch != request.authorization { close() } }
            .onChange(of: state.vaultAuthorized) { _, allowed in if !allowed { close() } }
            .onChange(of: state.sessionExpired) { _, expired in if expired { close() } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in close() }
            .onDisappear { clear() }
    }
    @ViewBuilder private var content: some View {
        switch intent {
        case .create:
            if loaded && !failure {
                KelvinVaultPassCreateSheet(state: state, workspace: request.workspace, ids: initialIDs, items: records, onCreated: {})
            } else { loadingPage }
        case .exportVault:
            NavigationStack { KelvinWalletTransferPage(state: state, mode: .export, modal: true) }
        case .importFile:
            NavigationStack { KelvinWalletTransferPage(state: state, mode: .importFile, modal: true) }
        case .open:
            browser
        case .help:
            chooser
        }
    }
    private var loadingPage: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if failure {
                    Text("Operation not authorized or unavailable").foregroundStyle(.secondary)
                    Button { failure = false; retry = UUID() } label: {
                        Text("Retry").frame(minWidth: 44, minHeight: 44)
                    }.accessibilityIdentifier("kelvin.chat.documents.retry")
                } else { ProgressView().accessibilityLabel("Kelvin Documents") }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("Kelvin Documents").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { close() } } }
        }
        .task(id: retry) { await prepare() }
    }
    private var chooser: some View {
        NavigationStack {
            List {
                Section { Text("Document commands stay on this device.").font(.subheadline).foregroundStyle(.secondary) }
                Section {
                    Button { choose(.create(.choose)) } label: { Label("Create Kelvin Pass", systemImage: "lock.doc") }
                    Button { choose(.open(query: "")) } label: { Label("Open document", systemImage: "folder") }
                    Button { choose(.exportVault) } label: { Label("Download wallet", systemImage: "arrow.down.to.line") }
                    Button { choose(.importFile) } label: { Label("Import wallet", systemImage: "arrow.up.doc") }
                }.disabled(state.busy)
            }.navigationTitle("Kelvin Documents").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { close() } } }
        }
    }
    private var lookup: KelvinPassDocumentLookup? {
        // Presentation only. Keep Keychain/session revalidation out of body.
        guard case .open = intent, phase == .active, state.workspace == request.workspace,
              state.vaultAuthorized, !state.sessionExpired, !state.retired,
              state.vaultAuthorizationEpoch == request.authorization, UIApplication.shared.isProtectedDataAvailable else { return nil }
        return .init(revision: state.vaultDocumentGeneration, query: query, retry: retry)
    }
    private var browser: some View {
        let current = lookup
        return NavigationStack {
            List {
                Section {
                    Button { guard permitted, openJob == nil else { return }; filePicker = true } label: { Label("Choose Kelvin Pass file", systemImage: "folder") }
                        .disabled(openJob != nil || state.busy)
                }
                Section("Kelvin Documents") {
                    if let current, failedLookup == current {
                        Text("Local search failed.").foregroundStyle(.secondary)
                        Button("Retry") { retry = UUID() }
                    } else if let current, let results, results.lookup == current {
                        if results.files.isEmpty { Text("No matching records.").foregroundStyle(.secondary) }
                        ForEach(results.files) { document in
                            Button { openStored(document.id, from: current) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "lock.doc.fill").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: document.title).foregroundStyle(.primary)
                                        KelvinLocalizedByteCount(bytes: Int64(document.byteCount)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                                }.frame(minHeight: 44)
                            }.disabled(openJob != nil || state.busy)
                        }
                    } else if current != nil { ProgressView() }
                }
                if openJob != nil { ProgressView() }
                if failure { Text("Unable to open Kelvin.pass.").font(.footnote).foregroundStyle(.secondary) }
            }.searchable(text: $query, prompt: Text("Search on device"))
                .scrollDismissesKeyboard(.interactively)
                .task(id: current) { await searchDocuments(current) }
                .navigationTitle("Open document").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { close() } } }
                .fileImporter(isPresented: $filePicker, allowedContentTypes: [.data]) { result in
                    if case .success(let url) = result { openExternal(url) }
                }
                .sheet(item: $viewer) { document in KelvinVaultProtectedPassViewer(state: state, document: document, prefersRecovery: request.prefersRecovery) }
        }
    }
    private func searchDocuments(_ current: KelvinPassDocumentLookup?) async {
        guard !Task.isCancelled, let current, lookup == current else { return }
        failedLookup = nil
        do {
            if documentsRevision != current.revision {
                let w = request.workspace
                let files: [VaultDocumentSummary]
                if let snapshot = state.visibleVaultBrowseSnapshot(workspace: w),
                   snapshot.key == state.vaultBrowseKey(workspace: w) {
                    files = try await KelvinBackground.run {
                        try snapshot.documents.filter {
                            try Task.checkCancellation()
                            return snapshot.passDocumentIDs.contains($0.id)
                        }
                    }
                } else {
                    let all = try await state.loadPassDocuments(workspace: w)
                    try Task.checkCancellation()
                    guard lookup == current else { return }
                    files = try await KelvinBackground.run {
                        try all.filter {
                            try Task.checkCancellation()
                            return KelvinVaultProjection.claims(name: $0.title, mediaType: $0.mediaType)
                        }
                    }
                }
                try Task.checkCancellation()
                guard lookup == current else { return }
                documents = files
                documentsRevision = current.revision
            }
            let filtered = try await current.match(documents)
            try Task.checkCancellation()
            guard lookup == current else { return }
            guard permitted else { throw KelvinError.denied }
            results = (current, filtered)
        } catch {
            if !Task.isCancelled, lookup == current { failedLookup = current }
        }
    }
    private func choose(_ action: KelvinPrivateDocumentIntent) {
        guard permitted, !state.busy else { return }
        records = []; initialIDs = []; documents = []; documentsRevision = nil; results = nil; failedLookup = nil
        loaded = false; failure = false; query = ""; intent = action
    }
    private func prepare() async {
        guard !Task.isCancelled, case .create(let scope) = intent else { return }
        guard permitted else { failure = true; return }
        let w = request.workspace, revision = state.vaultCloudGeneration
        do {
            let items = try await state.listVaultItems(workspace: w)
            try Task.checkCancellation()
            guard permitted, revision == state.vaultCloudGeneration else { throw KelvinError.denied }
            let selection = try await KelvinBackground.run {
                let visible = items.filter { $0.workspaceID == w }
                let candidates = try visible.map { item -> KelvinPrivateDocumentCandidate in
                    try Task.checkCancellation()
                    let kind: KelvinPrivateDocumentIntent.Kind
                    switch item.kind { case .password: kind = .account; case .apiKey: kind = .key; case .secureNote: kind = .note }
                    return .init(id: item.id, kind: kind, metadata: [item.title, item.serviceName ?? "", item.projectName ?? "", item.purpose ?? ""])
                }
                return (visible, KelvinPrivateDocumentSelection.proposedIDs(scope: scope, candidates: candidates))
            }
            try Task.checkCancellation()
            guard permitted, revision == state.vaultCloudGeneration else { throw KelvinError.denied }
            records = selection.0
            initialIDs = selection.1
            loaded = true
        } catch {
            // A shared load can be cancelled independently of this still-visible
            // sheet. Only a cancelled view task may end without a recovery action.
            if !Task.isCancelled { failure = true }
        }
    }
    private func openStored(_ id: UUID, from current: KelvinPassDocumentLookup) {
        guard permitted, lookup == current, results?.lookup == current, openJob == nil, !state.busy else { return }
        failure = false
        openJob = Task { @MainActor in
            defer { openJob = nil }
            do {
                let document = try await state.loadPassDocument(id, workspace: request.workspace)
                try Task.checkCancellation()
                guard lookup == current, document.id == id else { return }
                try await KelvinBackground.run { _ = try KelvinPassEnvelope.decode(document.bytes) }
                guard lookup == current else { return }
                try show(document)
            } catch { if !Task.isCancelled { failure = true } }
        }
    }
    private func openExternal(_ url: URL) {
        guard permitted, openJob == nil else { return }
        failure = false; let w = request.workspace
        openJob = Task { @MainActor in
            defer { openJob = nil }
            do {
                // The reader already decodes a claimed envelope in its coordinated read.
                let document = try await KelvinBackground.run { try KelvinVaultFileReader.read(url, workspace: w) }
                try show(document)
            } catch { if !Task.isCancelled { failure = true } }
        }
    }
    private func show(_ document: VaultDocument) throws {
        try Task.checkCancellation()
        guard permitted, document.workspaceID == request.workspace, KelvinVaultProjection.claims(document.bytes) else { throw KelvinError.denied }
        viewer = document // viewer independently authenticates; no automatic save or import
    }
    private func clear() {
        openJob?.cancel(); openJob = nil; records = []; initialIDs = []; documents = []; query = ""; viewer = nil; filePicker = false
        documentsRevision = nil; results = nil; failedLookup = nil
    }
    private func close() { clear(); dismiss() }
}
