import SwiftUI
import Speech
import UIKit
import NativeComposerKit
import KelvinRichResponses
import UniformTypeIdentifiers
import CryptoKit
import PhotosUI
import UserNotifications
import AVFoundation

@MainActor struct KelvinInterfaceHost: View {
    private enum Page: Hashable { case chat, vault, you }
    @StateObject private var state: AppState
    @ObservedObject var identity: KelvinIdentity
    @Environment(\.scenePhase) private var scenePhase
    init(session: KelvinSession, identity: KelvinIdentity) { _state = StateObject(wrappedValue: AppState(session: session)); self.identity = identity }
    @State private var page: Page = .chat
    @State private var menu = false
    @State private var sidebarSearch = false
    @State private var visibleRoots: Set<Page> = []
    @State private var focused = false
    @State private var keyboard = false
    @State private var systemKeyboard = false
    @State private var launch = true
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @AppStorage("kelvin.ui.appearance") private var appearance = "System"
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    private var drawerConfig: OverlayConfiguration {
        var config = OverlayConfiguration.kelvinReference
        config.edgeWidth = .greatestFiniteMagnitude
        config.edgeSwipeEnabled = visibleRoots.contains(page) && !focused && !keyboard && !systemKeyboard && !launch
        config.hapticsEnabled = false
        return config
    }
    private func rootChrome<V: View>(_ view: V, page root: Page) -> some View {
        view.onAppear { visibleRoots.insert(root) }
            .onDisappear { visibleRoots.remove(root) }
    }
    var body: some View {
        NavigationOverlay(isPresented: $menu, configuration: drawerConfig) {
            TabView(selection: $page) {
                NavigationStack {
                    rootChrome(KelvinVaultChat(state: state, focused: $focused, keyboardVisibilityChanged: { keyboard = $0 }, openStorage: { _ in page = .vault }).toolbar { ToolbarItem(placement: .topBarLeading) { menuButton } }, page: .chat)
                }.toolbar(keyboard || systemKeyboard || focused ? .hidden : .visible, for: .tabBar).tabItem { Label("Kelvin Pass", systemImage: "message") }.tag(Page.chat)
                NavigationStack {
                    rootChrome(ScrollView {
                        if let w = state.workspace {
                            VaultItemSections(state: state, workspace: w, rootDashboard: true).id(w).padding(.horizontal, 20).padding(.vertical, 12)
                        } else { ProgressView().padding(20) }
                    }.navigationTitle("Kelvin.passwords").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { menuButton }
                        ToolbarItem(placement: .principal) {
                            VStack(alignment: .leading, spacing: 0) {
                                KelvinWordmark(width: 72)
                                Text("passwords").font(.system(size: 12, weight: .bold)).foregroundStyle(.primary)
                            }.accessibilityElement(children: .ignore).accessibilityLabel("Kelvin passwords")
                        }
                    }.privacySensitive(), page: .vault)
                }.tabItem { Label("Vault", systemImage: "lock.shield.fill") }.tag(Page.vault)
                NavigationStack {
                    rootChrome(KelvinSimpleSettings(state: state, identity: identity).navigationTitle("You").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .topBarLeading) { menuButton } }, page: .you)
                }.tabItem { Label("You", systemImage: "person.crop.circle.fill") }.tag(Page.you)
            }
                .onChange(of: page) { _, _ in focused = false; keyboard = false }
        } menu: {
            VStack(alignment: .leading, spacing: 12) {
                KelvinWordmark(width: 132).padding(.top, 22).padding(.bottom, 18)
                OverlaySidebarRow("Kelvin Pass", systemImage: "house", style: .primary) { page = .chat; menu = false }
                OverlaySidebarRow("Vault", systemImage: "lock.shield", style: .primary) { page = .vault; menu = false }
                OverlaySidebarRow("Kelvin ID", systemImage: "person.crop.circle", style: .primary) { page = .you; menu = false }
                Spacer(minLength: 20)
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "checkmark.shield").font(.title2)
                    Text("Secured by Kelvin Pass").font(.headline)
                    Text("Passwords, access keys and file contents are protected in your Vault. External AI does not receive protected values or file contents.").font(.subheadline).foregroundStyle(.secondary)
                }.padding(.bottom, 24)
            }.padding(.horizontal, 24).frame(maxWidth: .infinity, alignment: .leading)
        } closedControls: { EmptyView() } openControls: { EmptyView() }
        .onChange(of: menu) { _, opened in if !opened { sidebarSearch = false; UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in systemKeyboard = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in systemKeyboard = false }
        .task { if !state.passOfflineMode { await PassSIWCAccount.shared.restoreConnection() } }
        .onChange(of: scenePhase) { _, phase in if phase == .active && !state.passOfflineMode { Task { await PassSIWCAccount.shared.restoreConnection() } } }
        .tint(KelvinDesign.accent(accent)).preferredColorScheme(appearance == "Dark" ? .dark : appearance == "Light" ? .light : nil)
        .overlay { if launch { KelvinLaunchMark().transition(.opacity) } }
        .task { await state.start(); if !reducedMotion { try? await Task.sleep(for: .milliseconds(700)) }; withAnimation(reducedMotion ? nil : .easeOut(duration: 0.22)) { launch = false } }
        .task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(45)); if Task.isCancelled { break }; if scenePhase == .active { await state.syncCloud(); await state.refreshVaultCloud() } } }
        .onChange(of: scenePhase) { _, phase in if phase == .background { state.lockVaultAccess(); KelvinMarkdownCache.shared.clear() }; if phase == .active { Task { await state.syncCloud(); await state.refreshVaultCloud() } } }
        .onChange(of: state.sessionExpired) { _, expired in if expired && identity.session == state.session && !identity.working { identity.expired() } }
        .onDisappear { KelvinMarkdownCache.shared.clear() }

        .alert("Kelvin", isPresented: Binding(get: { !state.status.isEmpty }, set: { if !$0 { state.status = "" } })) { Button("OK") { state.status = "" } } message: { Text(state.status) }
    }
    private var menuButton: some View {
        // System toolbar provides the glass surround; do not nest another glass circle.
        Button { focused = false; menu = true } label: {
            Image(systemName: "line.3.horizontal").font(.system(size: 22, weight: .medium))
        }.accessibilityLabel("Menu")
    }
}

// Sidebar owns paging/search state; changing a query never changes the active transcript.
@MainActor private struct KelvinConversationMenu: View {
    @Environment(\.locale) private var locale
    @ObservedObject var state: AppState
    let accent: String
    let onOpen: () -> Void
    @State private var query = ""
    @State private var results: [ConversationSummary] = []
    @Binding var searchPresented: Bool
    let chatSelected: Bool
    let onDismiss: () -> Void
    let onHome: () -> Void
    let onVault: () -> Void
    let onAccount: () -> Void
    init(state: AppState, accent: String, onOpen: @escaping () -> Void, searchPresented: Binding<Bool>, chatSelected: Bool, onDismiss: @escaping () -> Void, onHome: @escaping () -> Void, onVault: @escaping () -> Void, onAccount: @escaping () -> Void) {
        self.state = state; self.accent = accent; self.onOpen = onOpen; self._searchPresented = searchPresented; self.chatSelected = chatSelected; self.onDismiss = onDismiss; self.onHome = onHome; self.onVault = onVault; self.onAccount = onAccount
    }
    @State private var limit = ConversationPolicy.pageSize
    @State private var renameTarget: ConversationSummary?
    @State private var renameText = ""
    @State private var deleteTarget: ConversationSummary?
    @State private var share: SharePayload?
    private struct SharePayload: Identifiable { let id = UUID(); let text: String }
    private var matches: [ConversationSummary] { (query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? state.conversations : results) }
    private struct SearchKey: Equatable { let query: String; let revision: UUID }
    var body: some View {
        VStack(spacing: 0) {
            if searchPresented { KelvinGlassSearch(prompt: KelvinLanguage.text("Search conversations", locale: locale), text: $query, autoFocus: true).padding(.horizontal, 24).padding(.vertical, 8) }
            GeometryReader { viewport in
            ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                KelvinWordmark(width: 132).padding(.top, 22).padding(.bottom, 18)
                OverlaySidebarRow("Kelvin", systemImage: "house", style: .primary, action: onHome)
                OverlaySidebarRow("Kelvin.passwords", systemImage: "lock.shield", style: .primary, action: onVault)
                OverlaySidebarRow("Kelvin ID", systemImage: "person.crop.circle", style: .primary, action: onAccount)
                if matches.contains(where: { $0.pinned }) && query.isEmpty {
                    OverlaySidebarHeading(KelvinLanguage.text("Pinned", locale: locale))
                }
                ForEach(Array(matches.prefix(limit)).filter { $0.pinned && query.isEmpty }) { chat in chatRow(chat) }
                OverlaySidebarHeading(KelvinLanguage.text("Chats", locale: locale))
                ForEach(Array(matches.prefix(limit)).filter { !$0.pinned || !query.isEmpty }) { chat in chatRow(chat) }
                if matches.count > limit {
                    Button("Load older chats") { limit += ConversationPolicy.pageSize }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(12)
                        .id(limit).onAppear { let previous = limit; DispatchQueue.main.async { if limit == previous { limit += ConversationPolicy.pageSize } } }
                }
            }.padding(.horizontal, 24).padding(.bottom, 88)
                .frame(minHeight: viewport.size.height, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: onDismiss).accessibilityHidden(true) }
            }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
            }
        }
        .onChange(of: searchPresented) { _, visible in if !visible { query = "" } }
        .task(id: SearchKey(query: query, revision: state.historyRevision)) {
            let requested = query
            if requested.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { results = []; return }
            try? await Task.sleep(for: .milliseconds(180)); guard !Task.isCancelled else { return }
            let found = await state.findChats(requested); guard !Task.isCancelled, query == requested else { return }; results = found
        }
        .onChange(of: query) { _, _ in limit = ConversationPolicy.pageSize; results = [] }
        .alert("Rename chat", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("Chat title", text: $renameText)
            Button("Cancel", role: .cancel) { renameTarget = nil }
            Button("Save") { if let id = renameTarget?.id { let title = renameText; renameTarget = nil; Task { await state.editChat(id, title: title) } } }
        }
        .confirmationDialog("Delete conversation?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), titleVisibility: .visible) {
            Button("Delete chat only", role: .destructive) { remove(forget: false) }
            Button("Delete chat and its context", role: .destructive) { remove(forget: true) }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        } message: { Text("Deleting context removes memory linked only to this chat. Independent saved items, passwords and documents remain.") }
        .sheet(item: $share) { item in KelvinChatShareSheet(text: item.text) }
    }
    private func chatRow(_ chat: ConversationSummary) -> some View {
        HStack(spacing: 8) {
            Button { Task { await state.openChat(chat.id); if state.conversation == chat.id { onOpen() } } } label: {
                Text(chat.title).font(.body).lineLimit(2).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 8).padding(.horizontal, 4)
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }.buttonStyle(.plain).disabled(state.busy).layoutPriority(1).contextMenu {
            Button { renameText = chat.title; renameTarget = chat } label: { Label("Rename chat", systemImage: "pencil") }
            Button { Task { await state.editChat(chat.id, pinned: !chat.pinned) } } label: { Label(LocalizedStringKey(chat.pinned ? "Unpin chat" : "Pin chat"), systemImage: chat.pinned ? "pin.slash" : "pin") }
            if !chat.localOnly { Button { Task { do { share = SharePayload(text: try await state.shareChat(chat.id)) } catch { state.status = error.localizedDescription } } } label: { Label("Share chat", systemImage: "square.and.arrow.up") } }
            Button(role: .destructive) { deleteTarget = chat } label: { Label("Delete", systemImage: "trash") }
        }
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: onDismiss).accessibilityHidden(true)
                .frame(minWidth: 8, minHeight: 48)
            if chatSelected && chat.id == state.conversation {
                Image(systemName: "checkmark.circle").font(.system(size: 19, weight: .medium)).foregroundStyle(.primary)
                    .onTapGesture(perform: onDismiss).accessibilityHidden(true)
            }
        }.frame(minHeight: 48)
    }
    private func remove(forget: Bool) { if let id = deleteTarget?.id { deleteTarget = nil; Task { await state.deleteChat(id, forgetContext: forget) } } }
}
private struct KelvinChatShareSheet: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [text], applicationActivities: nil) }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

final class KelvinMarkdownCache: @unchecked Sendable {
    private final class Entry: NSObject { let document: MarkdownDocumentModel; init(_ document: MarkdownDocumentModel) { self.document = document } }
    static let shared = KelvinMarkdownCache()
    private let cache = NSCache<NSString, Entry>()
    private init() { cache.countLimit = 90; cache.totalCostLimit = 8 * 1024 * 1024 }
    private let lock = NSLock()
    private var generation = UUID()
    func clear() { lock.lock(); generation = UUID(); cache.removeAllObjects(); lock.unlock() }
    func document(_ text: String) -> MarkdownDocumentModel {
        let key = text as NSString
        lock.lock(); let epoch = generation; let existing = cache.object(forKey: key); lock.unlock()
        if let existing { return existing.document }
        let doc = MarkdownDocumentModel(source: text)
        lock.lock(); if generation == epoch { cache.setObject(Entry(doc), forKey: key, cost: max(1, text.utf8.count * 4)) }; lock.unlock()
        return doc
    }
}
struct KelvinAnswer: View {
    let text: String
    var checklistState: [String: Bool] = [:]
    var onChecklist: ((String, Bool) -> Void)? = nil
    var onCopyCode: ((String) -> Void)? = nil
    @State private var parsed: MarkdownDocumentModel?
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale
    var body: some View {
        Group {
        if let parsed, parsed.source == text {
        KelvinRichResponseView(document: parsed, theme: theme, checklistState: checklistState, onChecklist: onChecklist) { action in
            switch action {
            case .copyCode(let code): if let onCopyCode { onCopyCode(code) } else { UIPasteboard.general.string = code }
            case .openLink(let url): if ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil { openURL(url) }
            default: break
            }
        }
        } else { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
        }.task(id: text) {
            let source = text
            let document = await Task.detached(priority: .userInitiated) { KelvinMarkdownCache.shared.document(source) }.value
            if !Task.isCancelled { parsed = document }
        }
    }
    private var theme: KelvinRichResponseTheme { var t = KelvinRichResponseTheme(); t.localize = { KelvinLanguage.text($0, locale: locale) }; t.foreground = KelvinDesign.foreground; t.link = KelvinDesign.accent(accent); t.codeBackground = KelvinDesign.surface; t.rule = KelvinDesign.line; return t }
}

// Streaming state is observed only by the live row, not by the transcript.
@MainActor final class KelvinLiveReply: ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var phase = "Thinking…"
    private var token = UUID()
    func begin(_ id: UUID) { token = id; text = ""; phase = "Thinking…" }
    func reset() { token = UUID(); text = ""; phase = "Thinking…" }
    func context(_ id: UUID) { if token == id && text.isEmpty { phase = "Restoring context…" } }
    func receive(_ event: PassResponseEvent, id: UUID) {
        guard token == id else { return }
        switch event {
        case .text(let snapshot): if !snapshot.isEmpty { text = snapshot }
        case .thinking: phase = "Thinking…"
        case .webSearch: phase = "Searching the web…"
        case .completed: break
        }
    }
}
@MainActor struct KelvinLiveReplyRow: View {
    @ObservedObject var live: KelvinLiveReply
    var onUpdate: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if live.text.isEmpty {
                Text(LocalizedStringKey(live.phase)).foregroundStyle(.secondary)
            } else { Text(live.text).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true) }
            // A live text row has no actions, selectable secrets, or Markdown work until completion.
        }.accessibilityIdentifier("kelvin.liveReply").onChange(of: live.text) { _, _ in onUpdate?() }
    }
}
@MainActor final class KelvinAnswerSpeech: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    @Published private(set) var speaking: UUID?
    private var utterance: AVSpeechUtterance?
    override init() { super.init(); synthesizer.delegate = self }
    func stop() { utterance = nil; speaking = nil; synthesizer.stopSpeaking(at: .immediate) }
    @discardableResult func play(_ text: String, id: UUID, language: String) -> Bool {
        stop()
        let voices = AVSpeechSynthesisVoice.speechVoices()
        guard let selected = KelvinLanguage.supportedSpeechLocale(language, supported: voices.map(\.language)),
              let voice = AVSpeechSynthesisVoice(language: selected) else { return false }
        let item = AVSpeechUtterance(string: text); item.voice = voice
        utterance = item; speaking = id; synthesizer.speak(item); return true
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { Task { @MainActor in if self.utterance === utterance { self.utterance = nil; self.speaking = nil } } }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { Task { @MainActor in if self.utterance === utterance { self.utterance = nil; self.speaking = nil } } }
}
@MainActor struct KelvinAnswerActions: View {
    @ObservedObject var state: AppState
    let message: Message
    @ObservedObject var speech: KelvinAnswerSpeech
    var branch: (() -> Void)? = nil
    var retry: ((Bool) -> Void)? = nil
    @State private var copied = false
    @State private var share: SharePayload?
    @State private var sources = false
    @State private var actionJob: Task<Void, Never>?
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale
    @Environment(\.kelvinRegionalLocale) private var regionalLocale
    private struct SharePayload: Identifiable { let id = UUID(); let text: String }
    private enum Export { case copy, speech, share }
    private func export(_ operation: Export) {
        guard actionJob == nil else { return }
        if operation == .speech && speech.speaking == message.id { speech.stop(); return }
        actionJob = Task { @MainActor in
            defer { actionJob = nil }
            do {
                let raw = message.text
                let plain = await Task.detached(priority: .userInitiated) { KelvinMarkdownCache.shared.document(raw).plainText }.value
                let text = try await state.answerTextForExport(message, plainText: plain)
                try Task.checkCancellation()
                switch operation {
                case .copy: UIPasteboard.general.setItems([[UTType.plainText.identifier: text]], options: [.localOnly: true]); copied = true
                case .speech: if !speech.play(text, id: message.id, language: locale.identifier) { state.status = KelvinLanguage.text("Read-aloud voice unavailable for this language.", locale: locale) }
                case .share: share = SharePayload(text: text)
                }
            } catch is CancellationError {} catch { state.status = KelvinLanguage.text("Protected content cannot be exported.") }
        }
    }
    private func icon(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 16, weight: .medium)).frame(width: 34, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(Text(label))
    }
    var body: some View {
        HStack(spacing: 1) {
            icon(copied ? "checkmark" : "doc.on.doc", "Copy message") { export(.copy) }
            icon(message.feedback == 1 ? "hand.thumbsup.fill" : "hand.thumbsup", "Good answer") { Task { await state.setAnswerState(message.id, feedback: message.feedback == 1 ? 0 : 1) } }.disabled(state.busy)
            icon(message.feedback == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown", "Bad answer") { Task { await state.setAnswerState(message.id, feedback: message.feedback == -1 ? 0 : -1) } }.disabled(state.busy)
            icon(speech.speaking == message.id ? "stop.fill" : "speaker.wave.2", speech.speaking == message.id ? "Stop" : "Read aloud") { export(.speech) }
            icon("square.and.arrow.up", "Share message") { export(.share) }
            Menu {
                Section { Text(KelvinLanguage.displayDate(message.date, includingTime: true, locale: regionalLocale)) }
                if let branch { Button { branch() } label: { Label("Branch in new chat", systemImage: "arrow.triangle.branch") }.disabled(state.busy) }
                Section {
                    if let retry {
                        Button { retry(false) } label: { Label("Regenerate answer", systemImage: "arrow.clockwise") }.disabled(state.busy)
                        Button { retry(true) } label: { Label("Search the web", systemImage: "globe") }.disabled(state.busy)
                    } else { Text(message.responseModel ?? KelvinLanguage.text("Model not reported")) }
                } header: { Text(message.responseModel ?? KelvinLanguage.text("Model not reported")) }
            } label: { Image(systemName: "ellipsis").font(.system(size: 16, weight: .medium)).frame(width: 34, height: 44) }.accessibilityLabel("More actions")
            if !(message.answerSources ?? []).isEmpty {
                Button { sources = true } label: { Label("Sources", systemImage: "globe").font(.caption.weight(.medium)).lineLimit(2).minimumScaleFactor(0.8).frame(minHeight: 44) }.buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }.foregroundStyle(.secondary)
            .sheet(item: $share) { KelvinChatShareSheet(text: $0.text) }
            .sheet(isPresented: $sources) {
                NavigationStack {
                    List {
                        ForEach(Array((message.answerSources ?? []).enumerated()), id: \.offset) { _, source in
                            if let raw = source.url, let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil {
                                Button { openURL(url) } label: { VStack(alignment: .leading, spacing: 4) { Label(url.host ?? "", systemImage: "globe").font(.caption).foregroundStyle(.secondary); Text(source.title).foregroundStyle(.primary); Text(raw).font(.caption2).foregroundStyle(.secondary).lineLimit(2) } }
                            } else if source.kind == "chat", let id = source.recordID, let chat = state.conversations.first(where: { $0.id == id }) {
                                Button { sources = false; speech.stop(); Task { await state.openChat(id) } } label: { VStack(alignment: .leading, spacing: 4) { Label("Conversation context", systemImage: "bubble.left.and.bubble.right").font(.caption).foregroundStyle(.secondary); Text(chat.title).foregroundStyle(.primary) } }.disabled(state.busy)
                            } else if source.kind == "memory", let id = source.recordID, let record = state.memories.first(where: { $0.id == id && $0.shareWithModels }) {
                                VStack(alignment: .leading, spacing: 4) { Label("Memory context", systemImage: "brain").font(.caption).foregroundStyle(.secondary); Text(LocalizedStringKey(record.category.rawValue)); Text(record.text).font(.caption).foregroundStyle(.secondary).lineLimit(6) }
                            } else {
                                Label("Context no longer available", systemImage: "questionmark.circle").foregroundStyle(.secondary)
                            }
                        }
                    }.navigationTitle("Sources").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { sources = false } } }
                }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            }
            .task(id: copied) { if copied { try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled { copied = false } } }
            .onChange(of: locale.identifier) { _, _ in actionJob?.cancel(); speech.stop() }
            .onDisappear { actionJob?.cancel() }
    }
}
@MainActor struct KelvinCompletedAnswer: View {
    @ObservedObject var state: AppState
    let message: Message
    let speech: KelvinAnswerSpeech
    var branch: (() -> Void)? = nil
    var retry: ((Bool) -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if message.alternativeOfID != nil { Text("Alternative answer").font(.caption).foregroundStyle(.secondary) }
            KelvinAnswer(text: message.text, checklistState: message.checklistState ?? [:], onChecklist: { key, checked in
                Task { await state.setAnswerState(message.id, checklistKey: key, checked: checked) }
            }, onCopyCode: { code in
                Task { @MainActor in
                    do { let safe = try await state.answerTextForExport(message, plainText: code); UIPasteboard.general.setItems([[UTType.plainText.identifier: safe]], options: [.localOnly: true]) }
                    catch { state.status = KelvinLanguage.text("Protected content cannot be exported.") }
                }
            }).disabled(state.busy)
            KelvinAnswerActions(state: state, message: message, speech: speech, branch: branch, retry: retry)
        }
    }
}
@MainActor private struct KelvinSimpleChat: View {
    @ObservedObject var state: AppState
    @Binding var focused: Bool
    let keyboardChanged: (Bool) -> Void
    let formaActive: Bool
    let openVault: () -> Void
    let openMenu: () -> Void
    @ObservedObject private var account = PassSIWCAccount.shared
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @AppStorage("kelvin.context.memory") private var useMemory = false
    @AppStorage("kelvin.context.relatedHistory") private var useRelatedHistory = false
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ""
    @State private var visibleCount = ConversationPolicy.pageSize
    @State private var pagingReady = false
    @State private var attachments: [ComposerAttachment] = []
    @State private var modelIndex = 0
    @State private var connection = false
    @State private var formaSettings = false
    @State private var formaCollection = KelvinFormaCollection()
    @Environment(\.accessibilityReduceTransparency) private var reduceHeaderTransparency
    @State private var pending: String?
    @State private var notice = ""
    @State private var recentReply: UUID?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var live = KelvinLiveReply()
    @StateObject private var speech = KelvinAnswerSpeech()
    @State private var retrying = false
    @State private var followLive = true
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
    @State private var filePicker = false
    private var model: String? { account.status().confirmedModel }
    private var config: ComposerConfiguration {
        var c = ComposerConfiguration(); c.placeholder = KelvinLanguage.text(secretMode ? "Enter protected value" : hasStaged ? "Describe this password" : "Message Kelvin", locale: locale); c.secureEntry = secretMode; c.privateInput = secretMode; c.inlineAttachmentMenu = true; c.dismissKeyboardOnSend = false; c.accent = KelvinDesign.accent(accent); c.sendForeground = KelvinDesign.accentLabel(accent); c.useLiquidGlass = true; c.showCamera = false; c.showPhotos = true; c.photoTitle = KelvinLanguage.text("Protected photo", locale: locale); c.hasProtectedAttachment = hasStaged; c.useStableChatDock = true; c.showFiles = !hasStaged && !secretMode; c.fileTitle = KelvinLanguage.text("Attach file", locale: locale); c.attachmentTitle = KelvinLanguage.text("Attachments", locale: locale); c.closeTitle = KelvinLanguage.text("Close", locale: locale); c.showPlugins = false; c.showPassword = true; c.passwordTitle = KelvinLanguage.text("Password", locale: locale); c.showMicrophone = !secretMode && !hasStaged && formaActive && !formaSettings && !connection; c.showModel = false; c.builtInDictation = true; c.builtInRecording = false; c.dictationLocale = Locale(identifier: KelvinLanguage.supportedSpeechLocale(locale.identifier, supported: SFSpeechRecognizer.supportedLocales().map(\.identifier)) ?? KelvinLanguage.descriptor(locale.identifier).speechLocale); c.localize = { KelvinLanguage.text($0, locale: locale) }; c.voiceTitle = KelvinLanguage.text("Dictation", locale: locale); c.dictationTitle = c.voiceTitle; c.dictationRevealTitle = KelvinLanguage.text("Show transcript", locale: locale); c.dictationHideTitle = KelvinLanguage.text("Hide transcript", locale: locale); c.dictationFinishTitle = KelvinLanguage.text("Finish dictation", locale: locale); c.dictationWaitingTitle = KelvinLanguage.text("Recognizing speech…", locale: locale); c.allowsNetworkDictation = false; c.haptics = true; c.dictationContextID = [String(describing: state.session.account.id), state.workspace?.uuidString ?? "", state.conversation?.uuidString ?? "", state.chatResetGeneration.uuidString, c.dictationLocale.identifier, formaActive && !formaSettings && !connection ? "visible" : "hidden", secretMode ? "secret" : hasStaged ? "protected" : "chat"].joined(separator: "|"); c.clearOnSend = false; c.inputLocked = state.busy || photoJob != nil || state.workspace == nil || state.chatReadOnly || state.reachedChatLimit; c.sendTitle = KelvinLanguage.text("Send", locale: locale); c.stopTitle = KelvinLanguage.text("Stop", locale: locale); return c
    }
    private var headerFormaState: KelvinFormaState {
        if !notice.isEmpty { return .alert }
        if speech.speaking != nil { return .speaking }
        if hasStaged && job != nil { return .working }
        if pending != nil || job != nil || state.busy { return .thinking }
        if let last = state.messages.last, recentReply == last.id {
            return KelvinFormaState.answer(tone: last.voiceTone, fresh: true)
        }
        return .idle
    }
    private let formaHeaderHeight: CGFloat = 144
    private func showFormaSettings() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.55)
        focused = false; formaSettings = true
    }
    private var formaHeader: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                KelvinIconButton(symbol: "line.3.horizontal", label: "Menu", haptics: false, action: openMenu)
                Spacer(minLength: 8)
                VStack(spacing: 2) {
                    Button(action: showFormaSettings) {
                        KelvinFormaAvatar(state: headerFormaState, size: 84, active: formaActive && !connection && !formaSettings, character: formaCollection.selected)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Customize Kelvin")
                    Button(action: showFormaSettings) {
                        Text(formaCollection.selected.name).font(.headline).lineLimit(1).padding(.horizontal, 15).padding(.vertical, 7)
                    }.buttonStyle(.plain).overlayGlassCapsule().accessibilityLabel("Character name")
                    Menu {
                        if account.connected {
                            ForEach(account.status().models, id: \.self) { item in
                                Button { UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.45); account.selectModel(item) } label: {
                                    if item == model { Label(String(item.dropFirst(7)), systemImage: "checkmark") }
                                    else { Text(String(item.dropFirst(7))) }
                                }.disabled(account.isRestoring)
                            }
                            Divider()
                            Button { Task { await account.restoreConnection(force: true) } } label: { Label("Refresh models", systemImage: "arrow.clockwise") }.disabled(account.isRestoring)
                        }
                        Button { focused = false; connection = true } label: { Label(LocalizedStringKey(account.connected ? "Connection settings" : "Connect ChatGPT"), systemImage: "gearshape") }
                    } label: {
                        HStack(spacing: 4) {
                            Circle().fill(model == nil ? Color.orange : Color.green).frame(width: 5, height: 5)
                            Text(model.map { String($0.dropFirst(7)) } ?? "ChatGPT").font(.caption2).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                        }.foregroundStyle(.secondary).padding(.top, 3)
                    }.disabled(state.busy || job != nil)
                }.frame(maxWidth: 200)
                Spacer(minLength: 8)
                KelvinIconButton(symbol: "square.and.pencil", label: "New chat") { focused = false; state.newChat() }.disabled(state.busy)
            }.padding(.horizontal, 20).padding(.top, 4)
            Spacer(minLength: 0)
        }
        .frame(height: formaHeaderHeight, alignment: .top)
        .background(alignment: .top) {
            // Public SwiftUI material with a gradient alpha mask: scroll content remains underneath.
            Rectangle().fill(.regularMaterial)
                .overlay { if reduceHeaderTransparency { KelvinDesign.background } }
                .mask(alignment: .top) {
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.35), .init(color: .black.opacity(0.8), location: 0.62), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                }
                .frame(height: formaHeaderHeight + 28)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
    }
    var body: some View {
        NativeComposerHost(focused: focused, keyboardVisibilityChanged: keyboardChanged) {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                ScrollView { LazyVStack(alignment: .leading, spacing: 18) {
                    if state.workspace == nil { Text(LocalizedStringKey(state.cloudStatus)).foregroundStyle(.secondary); Button("Retry sync") { Task { await state.syncCloud() } }.disabled(state.busy) }
                    if state.messages.isEmpty && pending == nil && notice.isEmpty {
                        VStack(spacing: 12) {
                            Text("How can I help?").font(.title.weight(.semibold)).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity).padding(.vertical, 52)
                    }
                    if state.chatReadOnly { Text("This conversation is read-only.").foregroundStyle(.secondary) }
                    if state.messages.count > visibleCount {
                        Button("Load older messages") { loadOlder(proxy) }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 8)
                            .onAppear { if pagingReady { let previous = visibleCount; DispatchQueue.main.async { if visibleCount == previous { loadOlder(proxy) } } } }
                    }
                    ForEach(Array(state.messages.suffix(visibleCount))) { message in
                        VStack(alignment: .leading, spacing: 8) {
                        if !message.text.isEmpty {
                            if message.role == .user { bubble(message.text) }
                            else {
                                VStack(alignment: .leading, spacing: 8) {
                                    KelvinCompletedAnswer(state: state, message: message, speech: speech,
                                        branch: state.chatReadOnly ? nil : { focused = false; speech.stop(); Task { await state.continueChat(through: message.id) } },
                                        retry: state.retryInput(for: message) == nil ? nil : { web in regenerate(message, web: web) })
                                }
                            }
                        }
                        ForEach(message.attachments ?? []) { item in KelvinAttachmentRow(item: item, account: state.session.account.id) }
                        SecureVaultMessageCards(state: state, message: message)
                        }.id(message.id)
                    }
                    if state.reachedChatLimit && !state.chatReadOnly {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Conversation limit reached").font(.headline)
                            Text("Continue in a new chat. The previous conversation stays available.").font(.subheadline).foregroundStyle(.secondary)
                            Button("Continue in new chat") { focused = false; Task { await state.continueChat() } }.buttonStyle(.borderedProminent).disabled(state.busy || job != nil)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20))
                    } else if state.messages.count >= ConversationPolicy.warning && !state.chatReadOnly {
                        Text("This conversation is approaching its message limit.").font(.caption).foregroundStyle(.secondary)
                    }
                    if hasStaged && job != nil { HStack(spacing: 8) { Text("Organizing protected card…") }.foregroundStyle(.secondary) }
                    if let pending { bubble(pending) }
                    if (pending != nil || retrying) && job != nil { KelvinLiveReplyRow(live: live, onUpdate: { if followLive { proxy.scrollTo("end", anchor: .bottom) } }) }
                    if !notice.isEmpty {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(notice).font(.caption).textSelection(.enabled)
                                Button("Copy diagnostics") { UIPasteboard.general.string = notice }
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity) }.contentMargins(.top, formaHeaderHeight, for: .scrollContent).scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
                .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in if job != nil { followLive = false } })
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height < 80
                } action: { _, nearBottom in if nearBottom { followLive = true } }
                .onChange(of: state.messages.last?.id) { _, _ in if followLive { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } } }
                .onChange(of: pending) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
                .task(id: state.conversation) {
                    pagingReady = false; visibleCount = ConversationPolicy.pageSize
                    await Task.yield(); guard !Task.isCancelled else { return }; proxy.scrollTo("end", anchor: .bottom)
                    try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled { pagingReady = true }
                }
                }
            }.overlay(alignment: .top) { formaHeader }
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
                    guard state.workspace != nil, !state.busy, photoJob == nil, job == nil, !state.chatReadOnly, !state.reachedChatLimit, submission.attachments.isEmpty else { return false }
                    if secretMode { return !submission.text.isEmpty && submission.text.utf8.count <= 8192 }
                    if hasStaged { return (!submission.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !secureHint.isEmpty) && submission.text.utf8.count <= 2500 }
                    return !submission.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && submission.text.utf8.count <= 2500 && model != nil
                }).padding(.vertical, 6)

            }
        } bottomBar: { EmptyView() }
        .sheet(isPresented: $formaSettings) {
            KelvinFormaSettings(collection: formaCollection) { updated in
                updated.save(account: state.session.account.id)
                formaCollection = updated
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
        .onChange(of: state.chatResetGeneration) { _, _ in stop(); draft = ""; attachments = []; notice = ""; recentReply = nil; clearStaging() }
        .onChange(of: state.secureComposerRequest) { _, _ in handleSecureRequest() }
        .onAppear { handleSecureRequest(); formaCollection = KelvinFormaCollection.load(account: state.session.account.id) }
        .onChange(of: formaActive) { _, active in if active { handleSecureRequest() } }
        .onChange(of: state.busy) { _, busy in if !busy { handleSecureRequest() } }
        .task(id: recentReply) {
            guard let reply = recentReply else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled && recentReply == reply { recentReply = nil }
        }
        .onChange(of: state.workspace) { _, _ in stop(); draft = ""; notice = ""; recentReply = nil; attachments = []; clearStaging() }
        .onChange(of: state.conversation) { old, new in
            if old != nil || new == nil { speech.stop(); clearStaging(); if job == nil { draft = "" } }
            if job == nil { notice = ""; recentReply = nil }
        }
        .onChange(of: locale.identifier) { _, _ in speech.stop() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { speech.stop(); if hasStaged || secretMode { stop(); draft = "" }; clearStaging() } }
        .onDisappear { focused = false; keyboardChanged(false); stop(); clearStaging() }
    }
    private func loadOlder(_ proxy: ScrollViewProxy) {
        guard state.messages.count > visibleCount, let first = state.messages.suffix(visibleCount).first?.id else { return }
        visibleCount += ConversationPolicy.pageSize
        DispatchQueue.main.async { proxy.scrollTo(first, anchor: .top) }
    }
    private func bubble(_ text: String) -> some View { HStack { Spacer(minLength: 36); Text(text).textSelection(.enabled).padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20)).contextMenu { Button("Copy message") { UIPasteboard.general.string = text } } } }
    private func stop() { generation = UUID(); live.reset(); retrying = false; speech.stop(); job?.cancel(); job = nil; if let pending { draft = pending }; pending = nil }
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
        guard let workspace = state.workspace, hasStaged else { return }
        let id = UUID(); generation = id; focused = false; notice = ""
        job = Task { @MainActor in
            defer { if generation == id { job = nil } }
            do {
                var fields = try sealedFields.map { try JSONDecoder().decode(VaultSecretField.self, from: AES.GCM.open(AES.GCM.SealedBox(combined: $0), using: stageKey)) }
                let metadata = try await state.classifyVaultCard(description: text, hint: secureHint, labels: fields.map(\.label), stagedValues: fields.map(\.value), workspace: workspace, model: nil)
                try Task.checkCancellation(); guard generation == id, state.workspace == workspace else { return }
                if let question = metadata.question, !question.isEmpty {
                    try await state.appendVaultClarification(text, question: question, count: fields.count, stagedValues: fields.map(\.value), workspace: workspace)
                    draft = ""; refocus(); return
                }
                guard let labels = metadata.fieldLabels, labels.count == fields.count else { throw KelvinError.invalidResponse }
                for index in fields.indices { fields[index].label = labels[index] }
                _ = try await state.saveVaultCard(workspace: workspace, metadata: metadata, fields: fields, description: text)
                guard !Task.isCancelled, generation == id else { return }
                clearStaging(); draft = ""
            } catch { if generation == id && !Task.isCancelled { notice = KelvinLanguage.text("Unable to save protected attachment. Retry.") } }
        }
    }
    private func regenerate(_ message: Message, web: Bool) {
        guard job == nil, !state.busy, !hasStaged, !secretMode, let model, let input = state.retryInput(for: message) else { return }
        let id = UUID(); generation = id; notice = ""; retrying = true; followLive = true; focused = false; speech.stop(); live.begin(id)
        job = Task { @MainActor in
            defer { if generation == id { job = nil; retrying = false; live.reset() } }
            do {
                try await state.reply(input, model: model, useMemory: useMemory, useRelatedHistory: useRelatedHistory, retryOf: message.id, webSearch: web, onEvent: { event in Task { @MainActor in live.receive(event, id: id) } }, onContext: { live.context(id) })
            } catch is CancellationError {} catch { if generation == id { notice = KelvinLanguage.text(web ? "Web search unavailable or failed." : "Request blocked or failed. Check your text and connection.") } }
        }
    }
    private func send(_ input: String) {
        guard job == nil, !state.busy, !state.chatReadOnly, !state.reachedChatLimit else { return }
        if secretMode {
            do { try appendProtected(.init(value: input)); secretDraft = ""; secretMode = false; notice = ""; refocus() }
            catch { notice = KelvinLanguage.text("Unable to save protected attachment. Retry.") }
            return
        }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasStaged { saveProtected(text); return }
        guard !text.isEmpty else { return }
        guard let model else { notice = KelvinLanguage.text("Connect ChatGPT to send messages."); return }
        let id = UUID(); generation = id; draft = ""; focused = false; pending = text; notice = ""; recentReply = nil; followLive = true; speech.stop(); live.begin(id)
        job = Task { @MainActor in
            defer { if generation == id { job = nil; pending = nil; live.reset() } }
            do {
                let route = try await state.vaultRoute(text, model: model)
                try Task.checkCancellation(); guard generation == id else { return }
                switch route.action {
                case .chat: try await state.reply(text, model: model, useMemory: useMemory, useRelatedHistory: useRelatedHistory, onEvent: { event in Task { @MainActor in live.receive(event, id: id) } }, onContext: { live.context(id) }, onSaved: { if generation == id { pending = nil; live.reset() } })
                case .search: openVault(); return
                case .correct: openVault(); return
                case .capture:
                    job = nil; pending = nil; beginSecureInput(); return
                case .document, .note: openVault(); return
                }
                if generation == id, let reply = state.messages.last, reply.role == .assistant { recentReply = reply.id }
            }
            catch is CancellationError { }
            catch { if generation == id { notice = KelvinLanguage.text("Request blocked or failed. Check your text and connection."); draft = text } }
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
    @AppStorage(KelvinLanguage.preferenceKey) private var language = KelvinLanguage.system
    @AppStorage("kelvin.context.memory") private var useMemory = false
    @AppStorage("kelvin.context.suggestions") private var suggestMemory = false
    @AppStorage("kelvin.context.relatedHistory") private var useRelatedHistory = false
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
                    if !state.session.isLocal {
                        link("Kelvin Cloud", "icloud.fill", .cyan) { cloudPage }
                        link("Devices", "iphone.and.arrow.forward", .orange) { KelvinAccountSessionsPage(token: state.session.token) }
                    }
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
                    link("Language", "globe", .purple, value: KelvinLanguage.available().first(where: { $0.id == language })?.nativeName ?? KelvinLanguage.text("System Default", locale: locale)) { languagePage }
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
                if !state.session.isLocal {
                Button { spyderAccountSheet = true } label: { KelvinSettingsRow(title: "Spyder ID", symbol: "fingerprint", color: .gray) }
                NavigationLink { KelvinAccountSessionsPage(token: state.session.token) } label: { KelvinSettingsRow(title: "Active sessions", symbol: "iphone.and.arrow.forward", color: .orange) }
                }
                if !identity.error.isEmpty { Text(identity.error).font(.caption).foregroundStyle(.red) }
            }
            KelvinLegalLinks()
            Section {
                Button("Sign out", role: .destructive) { logoutDialog = true }.disabled(state.busy || state.vaultCloudBusy || identity.working)
                Button(LocalizedStringKey(state.session.isLocal ? "Delete local profile" : "Delete Kelvin Cloud account"), role: .destructive) { deleteAccountDialog = true }.disabled(state.busy || state.vaultCloudBusy || identity.working)
            }
        }.kelvinSettingsList().kelvinSettingsPage("My profile")
        .sheet(isPresented: $spyderAccountSheet) { KelvinSpyderSheet(identity: identity, linking: true) }
        .confirmationDialog(LocalizedStringKey(state.session.isLocal ? "Delete local profile?" : "Delete Kelvin Cloud account?"), isPresented: $deleteAccountDialog, titleVisibility: .visible) {
            Button("Permanently delete Kelvin account", role: .destructive) { Task { await state.manageAccount(identity: identity, delete: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(LocalizedStringKey(state.session.isLocal ? "Permanently deletes this device-only profile and its Vault. Exported copies are unchanged." : "Deletes your Kelvin account, cloud data, Vault and all Kelvin sessions. Confirm your identity to continue. Independent Spyder ID and exported files are unchanged.")) }
        .confirmationDialog("Sign out?", isPresented: $logoutDialog, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await state.manageAccount(identity: identity, delete: false) } }.disabled(state.busy || state.vaultCloudBusy || identity.working)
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
                Toggle(isOn: Binding(get: { state.vaultFaceIDEnabled }, set: { enabled in
                    vaultProtectionChanging = true
                    Task { @MainActor in
                        defer { vaultProtectionChanging = false }
                        do { try await state.setVaultFaceID(enabled) }
                        catch { state.status = KelvinLanguage.text("Authentication was not completed.") }
                    }
                })) { Label("Face ID at app entry", systemImage: "faceid") }.disabled(vaultProtectionChanging)
                if vaultProtectionChanging { ProgressView() }
            } header: { Text("Vault protection") } footer: { Text("Off by default. When enabled, unlock once on entry or return from background. Cards do not require another prompt during the session.") }
            Section {
                Toggle("Organize file metadata on device", isOn: Binding(get: { state.documentIntelligenceEnabled }, set: { state.setDocumentIntelligence($0) }))
            } footer: { Text("File names, titles, descriptions and search queries are processed on your device, never by external AI.") }
            Section {
                KelvinSettingsToggle(title: "Use approved memory in ChatGPT", isOn: $useMemory).disabled(state.busy)
                HStack { Text("Current chat context"); Spacer(); Text("Always on").foregroundStyle(.secondary) }
                KelvinSettingsToggle(title: "Use other chats in this workspace", isOn: $useRelatedHistory).disabled(state.busy)
                KelvinSettingsToggle(title: "Suggest memories from chats", isOn: $suggestMemory).disabled(state.busy || !useMemory)
            } header: { Text("Memory and context") } footer: { Text("Previous safe messages in this chat are sent to the connected model to understand follow-up questions. Other chats and approved memory are optional and limited to this workspace. Private Vault chats and protected attachments are excluded from ordinary chat context.") }
            Section {
                if !state.session.isLocal { NavigationLink { KelvinVaultCloudSettings(state: state).toolbar(.hidden, for: .tabBar) } label: { KelvinSettingsRow(title: "Encrypted Vault", symbol: "lock.icloud", color: .gray) } }
                NavigationLink { accountPage } label: { KelvinSettingsRow(title: "Account details", symbol: "person.crop.circle.fill", color: .red) }
            }
            KelvinLegalLinks()
        }.kelvinSettingsList().kelvinSettingsPage("Privacy")
        .onChange(of: useMemory) { _, _ in if !state.busy { state.scheduleCloudSync() } }
        .onChange(of: useRelatedHistory) { _, _ in if !state.busy { state.scheduleCloudSync() } }
        .onChange(of: suggestMemory) { _, _ in if !state.busy { state.scheduleCloudSync() } }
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
                languageOption(KelvinLanguage.system, title: KelvinLanguage.text("System Default", locale: locale))
                ForEach(KelvinLanguage.available()) { option in
                    languageOption(option.id, title: option.nativeName)
                }
            } footer: { Text("Language is saved on this device.") }
        }.kelvinSettingsList().kelvinSettingsPage("Language")
    }
    private func languageOption(_ code: String, title: String) -> some View {
        let activeSelection = KelvinLanguage.available().contains { $0.id == language } ? language : KelvinLanguage.system
        let selected = activeSelection == code
        return Button { language = code } label: {
            HStack {
                Text(verbatim: title).foregroundStyle(.primary)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }.frame(minHeight: 52).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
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
                    KelvinMemoryOverview(records: visibleRecords.filter { $0.confirmed && $0.isCurrent }, personal: personal)
                    Section {
                        if visibleRecords.contains(where: { !$0.confirmed && $0.isCurrent }) {
                            NavigationLink { KelvinMemoryManagePage(state: state, context: context, suggestionsOnly: true) } label: { KelvinSettingsRow(title: "Review memory suggestions", symbol: "sparkles", color: .orange) }
                        }
                        NavigationLink { KelvinMemoryEditor(state: state, context: context, original: nil) } label: { KelvinSettingsRow(title: "Add memory", symbol: "plus", color: .green) }.disabled(state.busy)
                        NavigationLink { KelvinMemoryManagePage(state: state, context: context) } label: { KelvinSettingsRow(title: "Edit overview", symbol: "square.and.pencil", color: .blue) }
                        NavigationLink { KelvinMemoryHistoryPage(state: state, context: context) } label: { KelvinSettingsRow(title: "Memory history", symbol: "clock.fill", color: .orange) }
                        NavigationLink { KelvinChatGPTImportPage(state: state, context: context) } label: { KelvinSettingsRow(title: "Import ChatGPT history", symbol: "square.and.arrow.down", color: .blue) }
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
@MainActor private struct KelvinChatGPTImportPage: View {
    @Environment(\.kelvinRegionalLocale) private var regionalLocale
    @ObservedObject var state: AppState
    let context: Workspace
    @State private var picking = false
    @State private var plan: ChatGPTImportPlan?
    @State private var selected = Set<UUID>()
    @State private var consent = false
    @State private var notice = ""
    @State private var working = false
    @State private var completed: Int?
    @State private var limit = 30
    @State private var importedIDs: [UUID] = []
    @State private var analyzed: Int?
    @AppStorage("kelvin.context.memory") private var useMemory = false
    var body: some View {
        List {
            Section {
                KelvinSettingsHeader(symbol: "square.and.arrow.down", color: .blue, title: "Import ChatGPT history", detail: "Import selected conversations into Kelvin.")
                LabeledContent("Context", value: context.name)
                Link("How to export ChatGPT data", destination: URL(string: "https://help.openai.com/en/articles/7260999-how-do-i-export-my-chatgpt-history-and-data")!)
                Text("Extract the official export ZIP in Files, then select conversations.json. Files and hidden messages are not imported.").font(.footnote).foregroundStyle(.secondary)
                Button("Select conversations.json") { picking = true }.disabled(working || state.busy)
                if working { ProgressView() }
                if let completed { LabeledContent("Imported conversations", value: KelvinLanguage.displayNumber(completed, locale: regionalLocale)) }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                if !importedIDs.isEmpty {
                    Text("Optionally send up to six recent imported user messages to the connected ChatGPT model to suggest memories. Suggestions require approval.").font(.footnote).foregroundStyle(.secondary)
                    if state.workspace != context.id || !useMemory { Text("Activate this context and enable approved memory before analysis.").font(.footnote).foregroundStyle(.secondary) }
                    Button("Analyze recent imported messages") { analyze() }.disabled(working || state.busy || !useMemory || state.workspace != context.id)
                    if let analyzed { LabeledContent("Analyzed messages", value: KelvinLanguage.displayNumber(analyzed, locale: regionalLocale)) }
                }
            }
            if let plan {
                Section {
                    LabeledContent("Available conversations", value: KelvinLanguage.displayNumber(plan.conversations.count, locale: regionalLocale))
                    LabeledContent("Available messages", value: KelvinLanguage.displayNumber(plan.messageCount, locale: regionalLocale))
                    LabeledContent("Skipped conversations", value: KelvinLanguage.displayNumber(plan.skipped, locale: regionalLocale))
                    Text("Review each conversation before selecting it. Automatic secret detection is incomplete. Selected text syncs to Kelvin Cloud and may be used as context if enabled.").font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(plan.conversations.prefix(limit)) { chat in
                        NavigationLink {
                            List {
                                Section {
                                    Toggle("Include in import", isOn: Binding(get: { selected.contains(chat.id) }, set: { enabled in if enabled { selected.insert(chat.id) } else { selected.remove(chat.id) }; consent = false }))
                                }
                                ForEach(chat.messages) { message in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(message.role == .user ? "User" : "Assistant").font(.caption).foregroundStyle(.secondary)
                                        KelvinLocalizedDate(date: message.date).font(.caption2).foregroundStyle(.secondary)
                                        Text(message.text).textSelection(.disabled)
                                    }
                                }
                            }.navigationTitle(chat.title).navigationBarTitleDisplayMode(.inline)
                        } label: {
                            HStack { Image(systemName: selected.contains(chat.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(.secondary); VStack(alignment: .leading) { Text(chat.title).lineLimit(2); Text(KelvinLanguage.displayNumber(chat.messages.count, locale: regionalLocale)).font(.caption).foregroundStyle(.secondary) } }
                        }
                    }
                    if limit < plan.conversations.count { Button("Load more") { limit += 30 } }
                } header: { Text("Review conversations") }
                Section {
                    Toggle("I reviewed the selected text and approve cloud sync", isOn: $consent)
                    Button { commit(plan) } label: { HStack { Text("Import selected conversations"); Spacer(); Text(KelvinLanguage.displayNumber(selected.count, locale: regionalLocale)) } }.disabled(!consent || selected.isEmpty || working || state.busy)
                }
            }
        }.kelvinSettingsList().kelvinSettingsPage("Import ChatGPT history")
        .fileImporter(isPresented: $picking, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): if let url = urls.first { load(url) }
            case .failure: notice = KelvinLanguage.text("Unable to read export")
            }
        }
    }
    private func load(_ url: URL) {
        working = true; notice = ""; completed = nil; importedIDs = []; analyzed = nil; plan = nil; selected = []; consent = false; limit = 30
        Task {
            defer { working = false }
            do { plan = try await state.previewChatGPTExport(url, in: context.id) }
            catch { notice = KelvinLanguage.text("Unable to read export") }
        }
    }
    private func commit(_ plan: ChatGPTImportPlan) {
        let chats = plan.conversations.filter { selected.contains($0.id) }
        working = true; notice = ""
        Task {
            defer { working = false }
            do { completed = try await state.commitChatGPTImport(chats, in: context.id); importedIDs = chats.map(\.id); self.plan = nil; selected = []; consent = false }
            catch { notice = KelvinLanguage.text("Import not completed. Check cloud capacity and sync status.") }
        }
    }
    private func analyze() {
        working = true; notice = ""; analyzed = nil
        Task {
            defer { working = false }
            do { analyzed = try await state.analyzeImportedChats(importedIDs, in: context.id) }
            catch { notice = KelvinLanguage.text("Analysis interrupted. Previously saved suggestions remain available.") }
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
                    HStack { Text("Last updated"); Spacer(); KelvinLocalizedDate(date: updated) }.font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 8)
        } header: { Text(LocalizedStringKey(personal ? "What Kelvin knows about you" : "Saved knowledge")) }
        footer: { Text("This overview updates from saved memory. It does not include unsaved conversations or Vault secrets.") }
    }
}
@MainActor private struct KelvinMemoryManagePage: View {
    @ObservedObject var state: AppState
    let context: Workspace
    var suggestionsOnly = false
    @State private var records: [MemoryRecord] = []
    @State private var notice = ""
    @State private var loading = true
    var body: some View {
        List {
            Section {
                if loading { ProgressView() }
                if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
                if !loading && notice.isEmpty && records.isEmpty { Text("No memories yet.").foregroundStyle(.secondary) }
                ForEach(records.filter { $0.isCurrent && (!suggestionsOnly || !$0.confirmed) }) { record in
                    NavigationLink { KelvinMemoryEditor(state: state, context: context, original: record) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(LocalizedStringKey(record.category.settingsTitle)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(record.text).foregroundStyle(.primary).lineLimit(4)
                            Text(LocalizedStringKey(!record.confirmed ? "Needs confirmation" : (record.shareWithModels ? "Approved for ChatGPT" : "Not shared with ChatGPT"))).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }.disabled(state.busy)
                }
                NavigationLink { KelvinMemoryEditor(state: state, context: context, original: nil) } label: { Label("Add memory", systemImage: "plus.circle.fill") }.disabled(state.busy)
            } footer: { Text("Edit or delete individual memories. Sharing is controlled for each record.") }
        }.kelvinSettingsList().kelvinSettingsPage(suggestionsOnly ? "Review memory suggestions" : "Manage memory")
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
    @State private var replacement: MemoryRecord?
    @State private var evidence: String?
    init(state: AppState, context: Workspace, original: MemoryRecord?) {
        self.state = state; self.context = context; self.original = original
        _draft = State(initialValue: original?.text ?? "")
        _share = State(initialValue: original.map { $0.confirmed && $0.shareWithModels } ?? false)
        _category = State(initialValue: original?.category ?? .preferences)
    }
    var body: some View {
        List {
            if let original, !original.confirmed, original.source == "model-suggestion" {
                Section {
                    Text("Review this suggestion before saving. It is not used in answers until approved.")
                    if let evidence { Text(evidence).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                    if let replacement { Text("Replaces existing memory").font(.caption).foregroundStyle(.secondary); Text(replacement.text).textSelection(.enabled) }
                    else if original.supersedesID != nil { Text("The previous memory is unavailable or changed. Delete this suggestion and try again.").foregroundStyle(.orange) }
                    KelvinLocalizedDate(date: original.createdAt).font(.caption).foregroundStyle(.secondary)
                } header: { Text("Memory suggestion") }
            }
            Section {
                if original == nil {
                    NavigationLink { KelvinMemoryCategoryPage(selection: $category) } label: { HStack { Text("Category"); Spacer(); Text(LocalizedStringKey(category.settingsTitle)).foregroundStyle(.secondary) } }
                } else { LabeledContent { Text(LocalizedStringKey(category.settingsTitle)) } label: { Text("Category") } }
                TextEditor(text: $draft).frame(minHeight: 180).privacySensitive().disabled(original?.isCurrent == false)
                KelvinSettingsToggle(title: "Allow use in ChatGPT", isOn: $share).disabled(original?.isCurrent == false)
            } footer: { Text("Keep passwords, keys and recovery phrases in the Vault, not memory.") }
            if !notice.isEmpty { Section { Text(notice).foregroundStyle(.red) } }
            if original != nil { Section { Button("Delete", role: .destructive) { deleting = true } } }
        }.kelvinSettingsList().kelvinSettingsPage(original == nil ? "Add memory" : "Edit memory")
        .task {
            guard let original, original.source == "model-suggestion", !original.confirmed else { return }
            if let target = original.supersedesID, let all = try? await state.memoryRecords(in: context.id) {
                replacement = all.first { $0.id == target && $0.isCurrent && $0.updatedAt == original.replacementUpdatedAt }
            }
            evidence = await state.memoryEvidence(original, in: context.id)
        }
        .disabled(saving).navigationBarBackButtonHidden(saving)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(LocalizedStringKey(original?.confirmed == false ? "Approve" : "Save")) { save() }.disabled(saving || state.busy || original?.isCurrent == false || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.utf8.count > 100_000) } }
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
            if !loading && notice.isEmpty && records.allSatisfy({ $0.revisions.isEmpty && $0.isCurrent }) { Text("No previous revisions.").foregroundStyle(.secondary) }
            ForEach(records.filter { !$0.revisions.isEmpty || !$0.isCurrent }) { record in
                Section(LocalizedStringKey(record.category.settingsTitle)) {
                    if !record.isCurrent { NavigationLink { KelvinMemoryEditor(state: state, context: context, original: record) } label: { VStack(alignment: .leading) { Text("Superseded memory").font(.caption).foregroundStyle(.secondary); Text(record.text) } } }
                    ForEach(record.revisions.indices.reversed(), id: \.self) { index in
                        let revision = record.revisions[index]
                        VStack(alignment: .leading, spacing: 6) {
                            KelvinLocalizedDate(date: revision.date).font(.caption).foregroundStyle(.secondary)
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
                                Text(LocalizedStringKey(option.0)).font(.caption2).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.center)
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
    let id: String, method: String, issued_at: Int
    let expires: Int?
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
                            if row.issued_at > 0 { KelvinLocalizedDate(date: Date(timeIntervalSince1970: TimeInterval(row.issued_at))).font(.caption).foregroundStyle(.secondary) }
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
