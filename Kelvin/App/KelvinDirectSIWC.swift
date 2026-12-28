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
@MainActor private final class KelvinPassDraft: ObservableObject {
    @Published var text = ""
}

@MainActor private struct KelvinDraftDock<Content: View>: View {
    @ObservedObject var buffer: KelvinPassDraft
    let content: (Binding<String>) -> Content
    var body: some View {
        VStack(spacing: 0) {
            if buffer.text.utf8.count > 2500 {
                Text("Message exceeds the 2,500-byte limit.")
                    .font(.footnote).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18)
            }
            content($buffer.text)
        }
    }
}

/// Separate Vault conversation surface. Unlocking requires explicit local authentication; provider requests never carry Vault data.
@MainActor struct KelvinVaultChat: View {
    @ObservedObject var state: AppState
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
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var scrollPolicy = KelvinChatFollowPolicy()
    @State private var transcriptInitialized = false
    @State private var transcriptWorkspace: UUID?
    @State private var jumpRequest = UUID()
    // A completed warm-up has no authority over a newer gesture or send.
    @State private var scrollIntent = UUID()
    @State private var followTask: Task<Void, Never>?
    @State private var pageTask: Task<Void, Never>?
    @State private var stagedAttachments: [ComposerAttachment] = []
    @State private var didLoadDocuments = false
    @State private var savingTask: Task<Void, Never>?
    @State private var savingGeneration = UUID()
    @State private var previewTask: Task<Void, Never>?
    @State private var unlockTask: Task<Void, Never>?
    @State private var buffer = KelvinPassDraft()
    private var draft: String {
        get { buffer.text }
        nonmutating set { buffer.text = newValue }
    }
    @State private var retryTurn: String?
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
        retryTurn = nil
        directHistorySince = nil
        UserDefaults.standard.removeObject(forKey: directConsentKey)
    }
    @State private var privateIntent: VaultIntent?
    @State private var documentRequest: KelvinPrivateDocumentRequest?
    @StateObject private var secure = SecureVaultFlow()
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @StateObject private var live = KelvinLiveReply()
    // Reviewed text is ephemeral until the single encrypted write commits.
    @State private var stagedTurn: Message?
    @State private var protectedCommit = false
    @State private var speech = KelvinAnswerSpeech()
    @State private var notice = ""
    init(state: AppState, focused: Binding<Bool>, rootActive: Bool = true, keyboardVisibilityChanged: @escaping (Bool) -> Void = { _ in }, openStorage: @escaping (KelvinVaultCategory) -> Void, navigationBlocked: @escaping (Bool) -> Void = { _ in }, newTaskDraft: @escaping () -> Void) { self.state = state; self._focused = focused; self.rootActive = rootActive; self.keyboardVisibilityChanged = keyboardVisibilityChanged; self.openStorage = openStorage; self.navigationBlocked = navigationBlocked; self.newTaskDraft = newTaskDraft }
    private var preventsNavigation: Bool { job != nil || savingFiles || pending != nil || secure.capture || !secure.fields.isEmpty || !attachments.isEmpty || preview != nil || privateIntent != nil || documentRequest != nil || showConnection || showLocalSearch }
    // Only a non-secret model identifier is cached. Authorization is still
    // validated by the provider at each request; never read Keychain from body.
    private var verified: String? { state.sessionExpired ? nil : connectionModel }
    private func refreshProviderModel() {
        let model = state.sessionExpired ? nil : account.status().confirmedModel
        if connectionModel != model { connectionModel = model }
    }
    private var dnsUnavailable: Bool { notice.contains("DNS_LOOKUP_FAILED") }
    private var canCompose: Bool { rootActive && state.workspace != nil && selected != nil && selected == verified && !showConnection && documentRequest == nil && job == nil && pending == nil && state.activeCount == 0 }
    private var config: ComposerConfiguration {
        var c = ComposerConfiguration()
        c.localize = { KelvinLanguage.text($0, locale: locale) }
        c.placeholder = KelvinLanguage.text(secure.fields.isEmpty ? "Message Kelvin" : "Describe this protected card", locale: locale)
        c.accent = KelvinDesign.accentFill(accentName)
        c.onSoftImpact = { KelvinHaptics.soft() }
        c.accentInk = KelvinDesign.accent(accentName)
        c.useLiquidGlass = true; c.useStableChatDock = true; c.attachmentTitle = KelvinLanguage.text("Attachments", locale: locale); c.sendForeground = KelvinDesign.accentLabel(accentName)
        c.lightSurface = KelvinDesign.surface; c.darkSurface = KelvinDesign.surface
        c.inlineAttachmentMenu = false; c.compactAttachmentMenu = true; c.showCamera = secure.fields.isEmpty; c.builtInCamera = true; c.compactCamera = true; c.showPhotos = secure.fields.isEmpty; c.showFiles = secure.fields.isEmpty; c.showPlugins = false; c.showPassword = attachments.isEmpty; c.passwordTitle = KelvinLanguage.text("Password", locale: locale); c.hasProtectedAttachment = !secure.fields.isEmpty
        c.cameraTitle = KelvinLanguage.text("Camera", locale: locale); c.photoTitle = KelvinLanguage.text("Photos", locale: locale); c.fileTitle = KelvinLanguage.text("Files", locale: locale)
        c.importLimits = ComposerImportLimits(maxCount: 10, maxItemBytes: VaultDocument.maximumBytes, maxTotalBytes: 100 * 1024 * 1024)
        let ordinaryChat = secure.fields.isEmpty && !secure.capture
        let unobstructed = !showConnection && !showLocalSearch && preview == nil && privateIntent == nil && documentRequest == nil
        c.showMicrophone = ordinaryChat && unobstructed && state.vaultAuthorized; c.showModel = false
        c.privateInput = true
        c.allowPrivateTextSuggestions = ordinaryChat
        c.allowPrivateOnDeviceDictation = ordinaryChat
        c.builtInDictation = true; c.builtInRecording = false; c.allowsNetworkDictation = false
        c.dictationLocale = Locale(identifier: dictationLanguage ?? KelvinLanguage.descriptor(locale.identifier).speechLocale)
        c.dictationContextID = [String(describing: state.session.account.id), state.workspace?.uuidString ?? "", state.passNavigationRevision.uuidString, state.vaultAuthorizationEpoch.uuidString, c.dictationLocale.identifier, ordinaryChat && unobstructed ? "chat" : "protected-or-covered"].joined(separator: "|")
        c.voiceTitle = KelvinLanguage.text("Dictation", locale: locale); c.dictationTitle = c.voiceTitle
        c.dictationRevealTitle = KelvinLanguage.text("Show transcript", locale: locale); c.dictationHideTitle = KelvinLanguage.text("Hide transcript", locale: locale)
        c.dictationFinishTitle = KelvinLanguage.text("Finish dictation", locale: locale); c.dictationWaitingTitle = KelvinLanguage.text("Recognizing speech…", locale: locale)
        c.clearOnSend = false; c.dismissKeyboardOnSend = false
        // While an ordinary answer streams the same editor stays first responder.
        // NativeComposer still offers Stop only and canSubmit excludes a second send.
        let writingNext = job != nil && stagedTurn != nil && stagedTurn?.protectedAttachmentCount == nil
            && ordinaryChat && attachments.isEmpty && !protectedCommit
        c.inputLocked = !rootActive || state.passChatAtLimit || !state.vaultAuthorized || state.sessionExpired
            || state.retired || savingFiles || pending != nil || (!writingNext && (job != nil || state.foregroundBusy))
            || state.workspace == nil || !unobstructed || secure.capture
        c.sendTitle = KelvinLanguage.text(ordinaryChat ? "Send" : "Save protected card", locale: locale); c.stopTitle = KelvinLanguage.text("Stop", locale: locale); c.closeTitle = KelvinLanguage.text("Close", locale: locale)
        // The plus button is for chat input only. Document commands remain in Kelvin Documents.
        return c
    }
    private var welcome: some View {
        VStack(spacing: 12) {
            KelvinWordmark(width: 108)
            Text("How can I help?").font(.system(.largeTitle, design: .default, weight: .semibold)).multilineTextAlignment(.center)
            if state.workspace == nil {
                if state.bootstrapPhase == .retryRequired {
                    Text("Unable to open local memory").foregroundStyle(.secondary)
                    Button("Retry") { Task { await state.start() } }.disabled(state.foregroundBusy)
                } else { ProgressView() }
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 36).accessibilityIdentifier("kelvin.pass.welcome")
    }
    private var documentActionsReady: Bool {
        scenePhase == .active && state.vaultAuthorized && !state.sessionExpired && state.workspace != nil && !state.busy && job == nil && !savingFiles && pending == nil && documentRequest == nil && !showConnection && !showLocalSearch && preview == nil && privateIntent == nil && !secure.capture && secure.fields.isEmpty && attachments.isEmpty
    }
    private func presentDocumentAction(_ intent: KelvinPrivateDocumentIntent, consumeDraft: Bool = false) {
        guard documentActionsReady, let w = state.workspace, let token = state.kelvinDocumentAuthorizationToken(workspace: w) else { return }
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
                        if didLoadDocuments { Image(systemName: "doc").foregroundStyle(.secondary); Text("File unavailable").font(.caption).foregroundStyle(.secondary) }
                        else { ProgressView().controlSize(.small) }
                    }.frame(width: 216, height: 64).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 12))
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
    @ViewBuilder private func pendingMediaCard(_ item: ComposerAttachment, compact: Bool) -> some View {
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
            HStack(spacing: 8) { Image(systemName: "doc"); Text(item.name).lineLimit(2).font(.caption) }
                .frame(width: 216, height: 66)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 12))
        }
    }
    private func messageRow(_ turn: Message, linkedByMessage: [UUID: [UUID]], documentsByID: [UUID: VaultDocumentSummary]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if turn.role == .user {
                SecureVaultMessageCards(state: state, message: turn, compact: true)
                HStack(alignment: .top) {
                    Spacer(minLength: 32)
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
        if let stagedTurn, (job != nil || savingFiles),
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
        guard followTask == nil, rootActive, scrollPolicy.shouldFollowLayout, !followingExplicitJump else { return }
        let scope = state.workspace
        followTask = Task { @MainActor in
            defer { if !Task.isCancelled { followTask = nil } }
            await Task.yield()
            guard !Task.isCancelled, rootActive, state.workspace == scope, state.vaultAuthorized,
                  scenePhase == .active, !followingExplicitJump, scrollPolicy.shouldFollowLayout else { return }
            scrollLatest(proxy, animated: false)
        }
    }
    private func requestLatest() {
        cancelFollow(); pageTask?.cancel(); pageTask = nil; pendingAnchor = nil
        scrollIntent = UUID()
        followingExplicitJump = false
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
        scrollIntent = UUID()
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
            transcriptPresentation(proxy, entries: entries, linkedByMessage: linkedByMessage, documentsByID: documentsByID)
        }
    }
    private func transcriptContent(_ proxy: ScrollViewProxy, entries: Timeline, linkedByMessage: [UUID: [UUID]], documentsByID: [UUID: VaultDocumentSummary]) -> some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if entries.isEmpty { welcome.containerRelativeFrame(.vertical, alignment: .center) }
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
                            case .message(let turn, _): messageRow(turn, linkedByMessage: linkedByMessage, documentsByID: documentsByID)
                            case .live: KelvinLiveReplyRow(live: live)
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
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(scrollPolicy.shouldFollowLayout ? .bottom : nil, for: .sizeChanges)
                .accessibilityIdentifier("kelvin.transcript")
    }
    nonisolated private static func nearBottom(_ geometry: ScrollGeometry) -> Bool {
        let distance = geometry.contentSize.height + geometry.contentInsets.bottom
            - geometry.contentOffset.y - geometry.containerSize.height
        return distance < 72
    }
    private func transcriptTracking(_ proxy: ScrollViewProxy, entries: Timeline, linkedByMessage: [UUID: [UUID]], documentsByID: [UUID: VaultDocumentSummary]) -> some View {
        transcriptContent(proxy, entries: entries, linkedByMessage: linkedByMessage, documentsByID: documentsByID)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    Self.nearBottom(geometry)
                } action: { _, atBottom in
                    // Layout changes must not re-enable following after a reader scrolls away.
                    scrollPolicy.observeNearBottom(atBottom)
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    // Whole-line/layout changes drive scrolling, not token events.
                    // Quantize sub-point jitter from measurement and keyboard transitions.
                    // Native size anchoring handles keyboard and composer insets.
                    // Avoid competing scrollTo calls on each keyboard animation frame.
                    (geometry.contentSize.height / 4).rounded(.down)
                } action: { _, _ in
                    if scrollPolicy.shouldFollowLayout { scheduleFollow(proxy) }
                }
                .onScrollPhaseChange { _, phase, context in
                    if phase == .animating {
                        followingExplicitJump = scrollPolicy.followsLatest
                    } else if phase == .tracking || phase == .interacting || phase == .decelerating {
                        if !scrollPolicy.isUserScrolling {
                            cancelFollow(); pageTask?.cancel(); pageTask = nil; pendingAnchor = nil
                            scrollIntent = UUID()
                            followingExplicitJump = false
                            if visibleStartID == nil, let first = entries.dropFirst(windowStart(entries)).first { visibleStartID = first.id }
                            scrollPolicy.beginUserScroll()
                        }
                    } else if phase == .idle && scrollPolicy.isUserScrolling {
                        // SwiftUI can deliver the last geometry update after idle.
                        // Settle from the gesture's actual endpoint, including insets.
                        let g = context.geometry
                        scrollPolicy.observeNearBottom(Self.nearBottom(g))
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
                    guard rootActive, handledTopicJump != revision else { return }
                    let w = state.workspace
                    if let target = state.passTopicJump,
                       let index = entries.index.messagesByID[target] {
                        cancelFollow(); pageTask?.cancel(); pageTask = nil
                        scrollPolicy.pauseFollowing()
                        pendingAnchor = nil
                        let intent = UUID()
                        scrollIntent = intent
                        let local = entries.messages, epoch = state.vaultAuthorizationEpoch
                        let start = max(0, index - 5), end = min(local.count, index + 10)
                        await KelvinMarkdownCache.shared.warm(local[start..<end].filter { $0.role == .assistant }.map(\.text))
                        guard !Task.isCancelled, rootActive, state.workspace == w, state.passNavigationRevision == revision,
                              scrollIntent == intent,
                              epoch == state.vaultAuthorizationEpoch, state.vaultAuthorized,
                              !scrollPolicy.isUserScrolling, let current = state.passIndex.messagesByID[target] else { return }
                        let startIndex = max(0, current - 2)
                        visibleCount = max(40, state.vaultMessages.count - startIndex)
                        visibleStartID = state.passIndex.rowIDs[startIndex]
                        // A distant topic is a navigation destination. Avoid flying
                        // through hundreds of partially laid out TextKit views.
                        animateAnchor = current >= windowStart(entries) && entries.count - current <= 12
                        pendingAnchor = state.passIndex.rowIDs[current]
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
                    if !scrollPolicy.nearBottom && !scrollPolicy.followsLatest {
                        Button { KelvinHaptics.selection(); requestLatest() } label: {
                            Image(systemName: "chevron.down").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44)
                                .background(KelvinDesign.surface, in: Circle()).overlay { Circle().strokeBorder(KelvinDesign.line, lineWidth: 0.5) }
                        }.buttonStyle(.plain).accessibilityLabel("Jump to latest message").padding(12)
                    }
                }
    }
    private func canSubmit(_ submission: ComposerSubmission) -> Bool {
        let hasText = !submission.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return rootActive && !state.passChatAtLimit && scenePhase == .active && state.workspace != nil && state.vaultAuthorized && !state.busy && job == nil && !savingFiles && pending == nil && !showConnection && !showLocalSearch && preview == nil && privateIntent == nil && documentRequest == nil && (hasText || !submission.attachments.isEmpty || !secure.fields.isEmpty) && submission.text.utf8.count <= 2500
    }
    private var composer: some View {
        let composerConfig = config
        return VStack(spacing: 4) {
            SecureVaultAttachmentChip(flow: secure, descriptionGoesToModel: verified != nil)
                .disabled(job != nil || savingFiles)
            if secure.fields.isEmpty {
                // In a short viewport the toolbar still exposes connection
                // settings. Keep the last message visible above the keyboard.
                if verified == nil && !(heightClass == .compact && focused) {
                    Button { focused = false; showConnection = true } label: {
                        Label("Connect ChatGPT", systemImage: "sparkles")
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }.disabled(!state.canManageProvider || job != nil || pending != nil)
                }
            }
            if !notice.isEmpty { noticeBar }
            KelvinDraftDock(buffer: buffer) { text in
                NativeComposer(text: text, attachments: $attachments, model: $composerModel, focused: $focused,
                           models: ["ChatGPT"], configuration: composerConfig, isGenerating: job != nil && !protectedCommit,
                           onSend: { submission in
                               submitOnline(submission)
                           },
                           onPassword: { focused = false; secure.capture = true },
                           onStop: { if !protectedCommit { stop() } }, canSubmit: { submission in canSubmit(submission) })
                .padding(.vertical, 6)
            }
        }.background(KelvinDesign.dashboardBackground)
    }
    private var noticeBar: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.primary)
                if let retryTurn {
                    Text(verbatim: retryTurn).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let retryTurn, secure.fields.isEmpty, attachments.isEmpty {
                Button("Retry") {
                    guard directHistorySince != nil, canCompose, !state.busy else { return }
                    send(retryTurn)
                }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                 .disabled(!canCompose || directHistorySince == nil || state.busy)
            }
            Button { notice = ""; retryTurn = nil } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }.accessibilityLabel("Close")
        }.padding(.leading, 16).padding(.trailing, 4).privacySensitive()
    }
    private var chatBrowseKey: KelvinVaultBrowseKey? {
        guard rootActive, let w = state.workspace, state.vaultAuthorized, !state.sessionExpired, scenePhase == .active else { return nil }
        return state.vaultBrowseKey(workspace: w)
    }
    private func reloadDocuments() async {
        guard !Task.isCancelled, let w = state.workspace, let key = chatBrowseKey else { return }
        let attempt = UUID(); documentLoad = attempt
        if documents.isEmpty { didLoadDocuments = false }
        do {
            let result = try await state.loadVaultBrowseSnapshot(workspace: w)
            guard !Task.isCancelled, documentLoad == attempt, chatBrowseKey == key, state.workspace == w, state.vaultAuthorized, scenePhase == .active,
                  state.vaultBrowseKey(workspace: w) == key else { return }
            if documents != result.documents {
                documents = result.documents
                documentsByID = result.documentsByID
            }
            didLoadDocuments = true
        } catch is CancellationError {} catch {
            if !Task.isCancelled, documentLoad == attempt, chatBrowseKey == key, state.workspace == w, state.vaultAuthorized, scenePhase == .active,
               state.vaultBrowseKey(workspace: w) == key { didLoadDocuments = true; notice = "Unable to load private files." }
        }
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
        guard rootActive, let w = state.workspace, !savingFiles, secure.fields.isEmpty, let model = verified else { return }
        let caption = submission.text.trimmingCharacters(in: .whitespacesAndNewlines), token = UUID()
        guard !caption.isEmpty else { notice = KelvinLanguage.text("Describe the attachment before sending"); return }
        savingGeneration = token; savingFiles = true; focused = false; notice = ""
        stagedTurn = Message(id: token, role: .user, text: caption); stagedAttachments = submission.attachments; requestLatest()
        savingTask = Task { @MainActor in
            defer { if savingGeneration == token { savingFiles = false; savingTask = nil; stagedTurn = nil; stagedAttachments = [] } }
            do {
                let topic = try await state.inferPassAttachmentTopic(caption, model: model, workspace: w, allowContext: true)
                let heading = topic.recordTitle ?? topic.title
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
                guard savingGeneration == token, rootActive, state.workspace == w, state.vaultAuthorized, scenePhase == .active else { return }
                try await state.savePassDocumentExchange(values, description: caption, workspace: w, topic: topic, requestID: token)
                if savingGeneration == token, !Task.isCancelled, rootActive, state.workspace == w {
                    // These summaries belong to the just-committed local batch; remove
                    // pending previews only after the authoritative IDs can render.
                    let inserted = values.map(\.summary)
                    let insertedIDs = Set(inserted.map(\.id))
                    for document in inserted { documentsByID[document.id] = document }
                    documents = inserted + documents.filter { !insertedIDs.contains($0.id) }
                    attachments = []; draft = ""; stagedAttachments = []
                    if scenePhase == .active { KelvinHaptics.success() }
                }
            } catch { if !Task.isCancelled, savingGeneration == token, rootActive, state.workspace == w, scenePhase == .active { notice = KelvinLanguage.text("Could not save files. Check your AI connection, description and available storage.") } }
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
                    Button { focused = false; newTaskDraft() } label: {
                        Label("New task draft", systemImage: "square.and.pencil")
                    }
                    .disabled(preventsNavigation || state.store == nil)
                    .accessibilityIdentifier("kelvin.chat.newDraft")
                    Button { focused = false; showLocalSearch = true } label: { Label("Search Vault", systemImage: "magnifyingglass") }
                    if directHistorySince != nil {
                        Button { disableDirectChat() } label: { Label("Reset AI context permission", systemImage: "checkmark.shield") }
                    }
                    Button { presentDocumentAction(.help) } label: { Label("Kelvin Documents", systemImage: "lock.doc") }.disabled(!documentActionsReady)
                    if state.documentIntelligenceEnabled {
                        Button { organizeExisting() } label: { Label("Organize files on device", systemImage: "sparkles") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More actions")
                .accessibilityIdentifier("kelvin.pass.actions")
                .disabled(!state.vaultAuthorized || state.workspace == nil || state.busy || job != nil || savingFiles)
            }
            ToolbarItem(placement: .principal) {
                KelvinChatHeader(title: "Kelvin", connected: verified != nil && account.inferenceTested, modelName: verified.map { String($0.dropFirst(7)) }) { focused = false; showConnection = true }
                    .disabled(!state.canManageProvider || job != nil || pending != nil)
            }
        }
    }
    private var passSearchSurface: some View {
        passHostSurface
        .sheet(isPresented: $showLocalSearch, onDismiss: {
            defer { pendingLocalPreview = nil }
            if let document = pendingLocalPreview, let w = state.workspace,
               state.vaultAuthorized, !state.sessionExpired { open(document, workspace: w) }
        }) {
            KelvinPassLocalSearch(state: state) { document in
                pendingLocalPreview = document
                showLocalSearch = false
            }
        }
    }
    private var passConnectionSurface: some View {
        passSearchSurface
        .sheet(isPresented: $showConnection) {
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
            guard let available = try? await KelvinBackground.run(priority: .utility, {
                SFSpeechRecognizer.supportedLocales().map(\.identifier)
            }), !Task.isCancelled else { return }
            dictationLanguage = KelvinLanguage.supportedSpeechLocale(identifier, supported: available)
        }
        .task(id: chatBrowseKey) { if chatBrowseKey != nil { await reloadDocuments() } }
        .onChange(of: rootActive) { _, active in
            if active { refreshProviderModel(); navigationBlocked(preventsNavigation) }
            else { releaseHiddenChat() }
        }
        .onChange(of: account.connectionRevision) { _, _ in refreshProviderModel() }
        .onChange(of: state.passOfflineMode) { _, _ in refreshProviderModel() }
        .onChange(of: preventsNavigation) { _, blocked in navigationBlocked(rootActive && blocked) }
        .onChange(of: state.vaultAuthorized) { _, allowed in
            if !allowed { cancelFollow(); pageTask?.cancel(); pageTask = nil; didLoadDocuments = false; focused = false; stop(); cancelSavingFiles(); documentRequest = nil; preview = nil; previewTask?.cancel(); documents = []; documentsByID = [:]; documentLoad = UUID(); showLocalSearch = false; pending = nil; pendingSubmission = nil; draft = ""; attachments = []; secure.reset() }
        }
        .fullScreenCover(item: $preview) { document in
            if KelvinVaultProjection.claims(document.bytes) || KelvinVaultProjection.claims(name: document.title, mediaType: document.mediaType) { KelvinVaultProtectedPassViewer(state: state, document: document) }
            else { KelvinPassDocumentViewer(document: document) }
        }
        .onChange(of: verified) { _, model in selected = model; if model == nil && !account.connected { disableDirectChat() } }
        .onChange(of: account.connected) { _, connected in if !connected { disableDirectChat() } }
        .onChange(of: locale.identifier) { _, _ in speech.stop() }
        .onDisappear { if !rootActive || state.sessionExpired || state.retired { releaseHiddenChat() } }
    }
    private var passPrivacySurface: some View {
        passLifecycleSurface
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { cancelFollow(); pageTask?.cancel(); pageTask = nil; didLoadDocuments = false; documentRequest = nil; stop(); cancelSavingFiles(); previewTask?.cancel(); unlockTask?.cancel(); showConnection = false; privateIntent = nil; pending = nil; pendingSubmission = nil; pendingLocalPreview = nil; showLocalSearch = false; draft = ""; preview = nil; documents = []; documentsByID = [:]; documentLoad = UUID(); notice = ""; attachments = []; focused = false; secure.reset() } else if phase == .active { refreshProviderModel() }
        }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in
            // A lock can rotate the authorization epoch even with Face ID off.
            showLocalSearch = false; pendingLocalPreview = nil; retryTurn = nil; forgetFact = nil
            if !UIApplication.shared.isProtectedDataAvailable || !state.vaultAuthorized {
                stop(); cancelSavingFiles(); previewTask?.cancel()
                focused = false; draft = ""; attachments = []; secure.reset()
                documents = []; documentsByID = [:]; documentLoad = UUID(); didLoadDocuments = false
                preview = nil; pending = nil; pendingSubmission = nil
                documentRequest = nil; privateIntent = nil; showLocalSearch = false
            }
        }
        .onChange(of: state.workspace) { _, _ in forgetFact = nil; cancelFollow(); pageTask?.cancel(); pageTask = nil; didLoadDocuments = false; documentRequest = nil; stop(); cancelSavingFiles(); previewTask?.cancel(); unlockTask?.cancel(); pending = nil; pendingSubmission = nil; pendingLocalPreview = nil; showLocalSearch = false; secure.reset(); draft = ""; attachments = []; preview = nil; documents = []; documentsByID = [:]; documentLoad = UUID(); visibleCount = 40; visibleStartID = nil }
    }
    private var passReviewSurface: some View {
        passPrivacySurface
        .confirmationDialog("Remove from AI memory", isPresented: Binding(get: { forgetFact != nil }, set: { if !$0 { forgetFact = nil } })) {
            Button("Remove", role: .destructive) { if let id = forgetFact { forgetFact = nil; Task { await state.forgetPassFact(id) } } }
            Button("Cancel", role: .cancel) { forgetFact = nil }
        } message: { Text("The conversation remains visible, but this saved fact and its original exchange will no longer be sent as AI context.") }
        .onChange(of: state.sessionExpired) { _, expired in if expired { showLocalSearch = false; pendingLocalPreview = nil; cancelFollow(); pageTask?.cancel(); pageTask = nil; didLoadDocuments = false; documentRequest = nil; stop(); cancelSavingFiles(); previewTask?.cancel(); unlockTask?.cancel(); draft = ""; attachments = []; documents = []; documentsByID = [:]; documentLoad = UUID(); pending = nil; pendingSubmission = nil; preview = nil; secure.reset() } }
        .sheet(item: $documentRequest, onDismiss: { Task { await reloadDocuments() } }) { request in
            KelvinPrivateDocumentActionSheet(state: state, request: request)
        }
        .sheet(isPresented: $secure.capture) {
            SecureVaultCapture(flow: secure).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .sheet(item: $privateIntent) { intent in if let w = state.workspace { VaultIntentSheet(state: state, workspace: w, intent: intent) } }
        .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil; pendingSubmission = nil } })) {
            NavigationStack {
                Form {
                    Section { Text("Allow ChatGPT to use ordinary chat, remembered facts and safe Vault descriptions to connect discussions and find records? Passwords, secret fields and file contents stay on your device. Use protected cards for secrets. You can reset this permission in the chat menu.").font(.subheadline) }
                    Section("AI context") { Label("Protected contents are never sent", systemImage: "lock.shield") }
                    Section {
                        Button("Allow and continue") {
                            let submission = pendingSubmission
                            pendingSubmission = nil; pending = nil
                            enableDirectChat()
                            if let submission { submitOnline(submission) }
                        }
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
    private func submitOnline(_ submission: ComposerSubmission) {
        guard !state.busy, job == nil, !savingFiles, state.vaultAuthorized else { return }
        guard verified != nil else { focused = false; showConnection = true; return }
        if directHistorySince == nil {
            focused = false; pendingSubmission = submission; pending = "AI context"; return
        }
        retryTurn = nil
        if !submission.attachments.isEmpty { saveAttachments(submission) }
        else { review(submission.text) }
    }
    private func review(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!text.isEmpty || !secure.fields.isEmpty), text.utf8.count <= 2500 else { return }
        if !secure.fields.isEmpty { saveProtected(text); return }
        // Explicit inline credential syntax is intercepted ONLY to keep raw
        // credentials out of the network. Classification still uses the model.
        if let credential = PassLocalDialogue.credential(text) {
            saveInlineCredential(credential); return
        }
        guard canCompose else { notice = KelvinLanguage.text("Check the ChatGPT connection first."); return }
        send(text)
    }
    private func performLocal(failure: String = "Local search failed.", _ operation: @escaping @MainActor (UUID) async throws -> Void) {
        guard job == nil, let w = state.workspace else { return }
        focused = false; notice = ""; let id = UUID(); generation = id
        job = Task { @MainActor in
            defer { if generation == id { job = nil } }
            do { try await operation(w); if generation == id && state.workspace == w { draft = ""; if scenePhase == .active { KelvinHaptics.soft() } } }
            catch { if generation == id && !Task.isCancelled { notice = KelvinLanguage.text(failure) } }
        }
    }
    private func saveInlineCredential(_ credential: (title: String, value: String, kind: String, label: String)) {
        guard let model = verified else { showConnection = true; return }
        guard !credential.title.isEmpty else { secure.capture = true; return }
        performLocal(failure: "Unable to save protected attachment. Retry.") { w in
            let fields: [VaultSecretField] = [.init(label: credential.label, value: credential.value)]
            var metadata = try await state.classifyProtectedDescriptionOnline(credential.title, labels: fields.map(\.label), stagedValues: fields.map(\.value), workspace: w, model: model)
            metadata.kind = credential.kind
            let topic = try await state.inferPassAttachmentTopic(credential.title, model: model, workspace: w, stagedValues: fields.map(\.value), allowContext: true)
            _ = try await state.saveVaultCard(workspace: w, metadata: metadata, fields: fields, description: credential.title, privateChat: true, topic: topic)
        }
    }
    private func cancelSavingFiles() {
        savingGeneration = UUID(); savingTask?.cancel(); savingTask = nil; savingFiles = false; stagedAttachments = []
    }
    private func releaseHiddenChat() {
        forgetFact = nil; navigationBlocked(false); focused = false; keyboardVisibilityChanged(false)
        cancelFollow(); pageTask?.cancel(); pageTask = nil
        let retainOrdinary = state.vaultAuthorized && !state.sessionExpired && !state.retired && scenePhase == .active &&
            secure.fields.isEmpty && !secure.capture && attachments.isEmpty && job == nil && !savingFiles && pending == nil
        let ordinaryDraft = retainOrdinary ? draft : ""
        stop(); cancelSavingFiles(); documentRequest = nil
        previewTask?.cancel(); previewTask = nil; preview = nil; unlockTask?.cancel()
        secure.reset(); draft = ordinaryDraft; attachments = []; if !retainOrdinary { documents = []; documentsByID = [:]; documentLoad = UUID(); didLoadDocuments = false }
        pending = nil; pendingSubmission = nil; pendingLocalPreview = nil; showLocalSearch = false; privateIntent = nil; showConnection = false
    }
    private func stop() {
        if let stagedTurn, stagedTurn.protectedAttachmentCount == nil, state.passIndex.messagesByID[stagedTurn.id] == nil, draft.isEmpty { draft = stagedTurn.text }
        scrollIntent = UUID()
        pendingAnchor = nil; followingExplicitJump = false; retryTurn = nil; notice = ""
        generation = UUID(); stagedTurn = nil; protectedCommit = false; live.reset(); speech.stop(); job?.cancel(); job = nil
    }
    private func saveProtected(_ text: String) {
        guard job == nil, let w = state.workspace, !secure.fields.isEmpty, let model = verified else { return }
        let id = UUID(); generation = id; notice = ""; focused = false
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { notice = KelvinLanguage.text("Describe this protected card"); return }
        guard PassCloudPrivacy.permits(text, secrets: secure.fields.map(\.value)) else { notice = KelvinLanguage.text("Use only a description, not protected values"); return }
        let description = text.isEmpty ? KelvinLanguage.text("Protected attachment") : text
        // The transient user bubble holds description and count only, never field data.
        stagedTurn = Message(id: id, role: .user, text: description, protectedAttachmentCount: secure.fields.count)
        requestLatest()
        job = Task { @MainActor in
            defer { if generation == id { job = nil; stagedTurn = nil; protectedCommit = false; live.reset() } }
            do {
                let fields = secure.fields
                let metadata = try await state.classifyProtectedDescriptionOnline(text, labels: fields.map(\.label), stagedValues: fields.map(\.value), workspace: w, model: model)
                let topic = try await state.inferPassAttachmentTopic(text, model: model, workspace: w, stagedValues: fields.map(\.value), allowContext: true)
                try Task.checkCancellation()
                guard generation == id, state.workspace == w, scenePhase == .active else { return }
                protectedCommit = true
                _ = try await state.saveVaultCard(workspace: w, metadata: metadata, fields: fields, description: text, privateChat: true, requestID: id, topic: topic)
                if generation == id && state.workspace == w { secure.clearDraft(); draft = ""; if scenePhase == .active { KelvinHaptics.success() } }
            } catch { if generation == id && !Task.isCancelled { notice = KelvinLanguage.text("Unable to save protected attachment. Retry.") } }
        }
    }
    private func send(_ text: String) {
        guard canCompose, scenePhase == .active, state.vaultAuthorized, !state.passChatAtLimit, let w = state.workspace, let model = selected, model == verified else { notice = KelvinLanguage.text("Check the ChatGPT connection first."); return }
        let id = UUID(); generation = id; notice = ""
        if retryTurn == nil || draft == text { draft = "" }
        retryTurn = nil
        stagedTurn = Message(id: id, role: .user, text: text); requestLatest(); live.begin(id); speech.stop()
        job = Task { @MainActor in
            defer { if generation == id { stagedTurn = nil; job = nil; live.reset() } }
            do {
                _ = try await state.vaultChatReply(text, model: model, workspace: w, requestID: id, onEvent: { event in Task { @MainActor in live.receive(event, id: id) } }, approvedHistorySince: directHistorySince)
            } catch is CancellationError { }
            catch {
                guard generation == id, !Task.isCancelled, state.workspace == w, state.vaultAuthorized,
                      !state.sessionExpired, !state.retired else { return }
                if draft.isEmpty { draft = text }
                switch (error as? KelvinDirectSIWCFailure)?.error.code {
                case "NETWORK_FAILURE", "DNS_LOOKUP_FAILED", "TEMPORARY_UNAVAILABLE":
                    notice = KelvinLanguage.text("Connection unavailable")
                    retryTurn = text
                case "AUTH_EXPIRED": notice = KelvinLanguage.text("Sign in again")
                case "USAGE_LIMIT": notice = KelvinLanguage.text("Usage limit reached")
                case "MODEL_UNAVAILABLE": notice = KelvinLanguage.text("No available models")
                default: notice = KelvinLanguage.text("Request blocked or failed. Check your text and connection.")
                }
            }
        }
    }
}

// Search lives inside the sheet. Keystrokes do not invalidate the timeline
// and results are only mounted for their original authorization and revision.
@MainActor private struct KelvinPassLocalSearch: View {
    @ObservedObject var state: AppState
    let open: (VaultDocumentSummary) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var query = ""
    @State private var retry = UUID()
    @State private var result: Matches?
    @State private var failed: Request?

    private struct Request: Equatable, Sendable {
        let key: KelvinVaultBrowseKey
        let query: String
        let retry: UUID
    }
    private struct Matches: Sendable {
        let request: Request
        let cards: [VaultItemSummary]
        let files: [VaultDocumentSummary]
    }
    private var request: Request? {
        guard phase == .active, state.vaultAuthorized, !state.sessionExpired,
              let w = state.workspace else { return nil }
        return Request(key: state.vaultBrowseKey(workspace: w),
                       query: query.trimmingCharacters(in: .whitespacesAndNewlines), retry: retry)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let current = request {
                        if let result, result.request == current {
                            ForEach(result.cards) { item in
                                SecureVaultNativeCard(state: state, item: item)
                            }
                            ForEach(result.files) { document in
                                KelvinPassDocumentCard(state: state, workspace: current.key.workspace, document: document) {
                                    guard request == current else { return }
                                    open(document)
                                }
                            }
                            if result.cards.isEmpty && result.files.isEmpty {
                                ContentUnavailableView("No matching records.", systemImage: "magnifyingglass")
                            }
                        } else if failed == current {
                            Text("Local search failed.")
                            Button("Retry") { retry = UUID() }.buttonStyle(.bordered)
                        } else {
                            ProgressView().frame(maxWidth: .infinity, minHeight: 64)
                        }
                    }
                }.padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .searchable(text: $query, prompt: Text("Search on device"))
            .task(id: request) { await search(request) }
            .navigationTitle("Search Vault").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.privacySensitive()
    }
    private func search(_ input: Request?) async {
        result = nil
        failed = nil
        guard let input else { return }
        do {
            if !input.query.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
            let snapshot = try await state.loadVaultBrowseSnapshot(workspace: input.key.workspace)
            guard snapshot.key == input.key else { return }
            let matches = try await KelvinBackground.run {
                let q = input.query
                if q.isEmpty { return Matches(request: input, cards: snapshot.items, files: snapshot.documents) }
                let cards = try snapshot.items.filter { item in
                    try Task.checkCancellation()
                    let fields = [item.title, item.serviceName ?? "", item.projectName ?? "",
                                  item.purpose ?? "", item.kind.rawValue] + item.fields.map(\.label)
                    return LocalVaultIntelligence.score(q, fields) > 0
                }
                let files = try snapshot.documents.filter { document in
                    try Task.checkCancellation()
                    return document.matches(q)
                }
                return Matches(request: input, cards: cards, files: files)
            }
            try Task.checkCancellation()
            try state.checkTransfer(input.key.epoch)
            guard request == input else { return }
            result = matches
        } catch {
            if !Task.isCancelled, request == input { failed = input }
        }
    }
}

// Local-only attachment cards. Neither file bytes nor metadata enter model history.
@MainActor private struct KelvinPassDocumentCard: View {
    @ObservedObject var state: AppState
    let workspace: UUID
    let document: VaultDocumentSummary
    var showCaption = false
    var compactMedia = false
    let open: () -> Void
    private var fileIdentity: KelvinFileIdentity { .init(name: document.title, mediaType: document.mediaType) }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showCaption, let title = document.cardTitle, !title.isEmpty { Text(title).font(.subheadline.weight(.semibold)).lineLimit(2) }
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
                            Text(document.cardTitle ?? document.title).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                            KelvinLocalizedByteCount(bytes: Int64(document.byteCount)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 3)
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }.padding(9).frame(maxWidth: 240, alignment: .leading)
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
    @State private var previousZoom: CGFloat = 1
    @State private var preparing = true
    @State private var image: UIImage?
    @State private var generation = UUID()
    @State private var exportJob: Task<Void, Never>?
    private var imageFile: Bool { KelvinFileIdentity(name: document.title, mediaType: document.mediaType).kind == .photos }
    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    GeometryReader { geo in
                        ScrollView([.horizontal, .vertical], showsIndicators: false) {
                            Image(uiImage: image).resizable().scaledToFit().frame(width: geo.size.width * zoom, height: geo.size.height * zoom).frame(minWidth: geo.size.width, minHeight: geo.size.height)
                                .gesture(MagnifyGesture().onChanged { value in if value.magnification.isFinite { zoom = min(4, max(1, previousZoom * value.magnification)) } }.onEnded { _ in previousZoom = zoom })
                                .onTapGesture(count: 2) { withAnimation(KelvinMotion.selection(reduceMotion)) { zoom = zoom == 1 ? 2 : 1; previousZoom = zoom } }
                        }.background(.black)
                    }
                } else if let url = copyURL, QLPreviewController.canPreview(url as NSURL) {
                    KelvinPassQuickLook(url: url)
                } else if preparing {
                    ProgressView()
                } else {
                    VStack(spacing: 10) {
                        KelvinFileIcon(identity: .init(name: document.title, mediaType: document.mediaType), size: 100)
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

        .sheet(isPresented: $export) { if let url = copyURL { KelvinPassExportPicker(url: url) } }
        .sheet(isPresented: $sharing) { if let url = copyURL { KelvinPassShareSheet(url: url) } }
        .alert("Kelvin", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) { Button("OK") { notice = "" } } message: { Text(notice) }
        .onChange(of: phase) { _, value in if value == .background { cleanup(); dismiss() } }
        .onDisappear { cleanup() }
    }
    private func prepareExport(share: Bool) {
        guard exportJob == nil, phase != .background else { return }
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
        let token = generation
        Task { @MainActor in
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard token == generation, phase != .background else { return }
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

@MainActor struct KelvinPrivateDocumentActionSheet: View {
    @ObservedObject var state: AppState
    let request: KelvinPrivateDocumentRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var intent: KelvinPrivateDocumentIntent
    @State private var records: [VaultItemSummary] = []
    @State private var initialIDs = Set<UUID>()
    @State private var documents: [VaultDocumentSummary] = []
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
            if state.workspace == request.workspace && state.vaultAuthorized && !state.sessionExpired { content }
            else { KelvinPrivacyShield(compact: true) }
        }
            .privacySensitive()

            .onChange(of: phase) { _, value in if value == .background { close() } }
            .onChange(of: state.workspace) { _, value in if value != request.workspace { close() } }
            .onChange(of: state.vaultAuthorized) { _, allowed in if !allowed { close() } }
            .onChange(of: state.sessionExpired) { _, expired in if expired { close() } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in close() }
            .onDisappear { clear() }
            .task(id: intent) { await prepare() }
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
                if failure { Text("Operation not authorized or unavailable").foregroundStyle(.secondary) }
                else { ProgressView() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("Kelvin Documents").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { close() } } }
        }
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
    private var matchingDocuments: [VaultDocumentSummary] {
        documents.filter { KelvinPrivateDocumentSelection.matches(query: query, metadata: [$0.title, $0.cardTitle ?? ""]) }
    }
    private var browser: some View {
        NavigationStack {
            List {
                Section {
                    Button { guard permitted, openJob == nil else { return }; filePicker = true } label: { Label("Choose Kelvin Pass file", systemImage: "folder") }
                        .disabled(openJob != nil || state.busy)
                }
                Section("Kelvin Documents") {
                    if !loaded && !failure { ProgressView() }
                    if loaded && matchingDocuments.isEmpty { Text("No matching records.").foregroundStyle(.secondary) }
                    ForEach(matchingDocuments) { document in
                        Button { openStored(document.id) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "lock.doc.fill").foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: document.title).foregroundStyle(.primary)
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(document.byteCount), countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.frame(minHeight: 44)
                        }.disabled(openJob != nil || state.busy)
                    }
                }
                if openJob != nil { ProgressView() }
                if failure { Text("Unable to open Kelvin.pass.").font(.footnote).foregroundStyle(.secondary) }
            }.searchable(text: $query, prompt: Text("Search on device"))
                .navigationTitle("Open document").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { close() } } }
                .fileImporter(isPresented: $filePicker, allowedContentTypes: [.data]) { result in
                    if case .success(let url) = result { openExternal(url) }
                }
                .sheet(item: $viewer) { document in KelvinVaultProtectedPassViewer(state: state, document: document, prefersRecovery: request.prefersRecovery) }
        }
    }
    private func choose(_ action: KelvinPrivateDocumentIntent) {
        guard permitted, !state.busy else { return }
        records = []; initialIDs = []; documents = []; loaded = false; failure = false; query = ""; intent = action
    }
    private func prepare() async {
        guard permitted else { failure = true; return }
        do {
            switch intent {
            case .create(let scope):
                let items = try await state.listVaultItems(workspace: request.workspace)
                try Task.checkCancellation(); guard permitted else { throw KelvinError.denied }
                let candidates = items.filter { $0.workspaceID == request.workspace }.map { item -> KelvinPrivateDocumentCandidate in
                    let kind: KelvinPrivateDocumentIntent.Kind
                    switch item.kind { case .password: kind = .account; case .apiKey: kind = .key; case .secureNote: kind = .note }
                    return .init(id: item.id, kind: kind, metadata: [item.title, item.serviceName ?? "", item.projectName ?? "", item.purpose ?? ""])
                }
                records = items.filter { $0.workspaceID == request.workspace }
                initialIDs = KelvinPrivateDocumentSelection.proposedIDs(scope: scope, candidates: candidates)
            case .open:
                let values = try await state.loadPassDocuments(workspace: request.workspace)
                try Task.checkCancellation(); guard permitted else { throw KelvinError.denied }
                documents = values.filter { KelvinVaultProjection.claims(name: $0.title, mediaType: $0.mediaType) }
            case .help, .exportVault, .importFile: break
            }
            loaded = true
        } catch is CancellationError {} catch { if !Task.isCancelled { failure = true } }
    }
    private func openStored(_ id: UUID) {
        guard permitted, openJob == nil, documents.contains(where: { $0.id == id }) else { return }
        failure = false
        openJob = Task { @MainActor in
            defer { openJob = nil }
            do {
                let document = try await state.loadPassDocument(id, workspace: request.workspace)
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
                let document = try await Task.detached(priority: .userInitiated) { try KelvinVaultFileReader.read(url, workspace: w) }.value
                try show(document)
            } catch { if !Task.isCancelled { failure = true } }
        }
    }
    private func show(_ document: VaultDocument) throws {
        try Task.checkCancellation()
        guard permitted, document.workspaceID == request.workspace, KelvinVaultProjection.claims(document.bytes) else { throw KelvinError.denied }
        _ = try KelvinPassEnvelope.decode(document.bytes)
        viewer = document // viewer independently authenticates; no automatic save or import
    }
    private func clear() {
        openJob?.cancel(); openJob = nil; records = []; initialIDs = []; documents = []; query = ""; viewer = nil; filePicker = false
    }
    private func close() { clear(); dismiss() }
}
