import SwiftUI
import KelvinPassKit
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
    @Binding var incomingDocument: KelvinExternalPass?
    init(session: KelvinSession, identity: KelvinIdentity, incomingDocument: Binding<KelvinExternalPass?>) {
        _state = StateObject(wrappedValue: KelvinQuickRuntime.shared.state(for: session)); self.identity = identity
        _incomingDocument = incomingDocument
    }
    @State private var page: Page = .chat
    @ObservedObject private var quickRouter = KelvinQuickAccessRouter.shared
    @State private var quickMode: KelvinQuickMode?
    @State private var vaultSearch = ""
    @State private var vaultSearchPresented = false
    // The heavyweight protected view is mounted only after the selected tab settles.
    @State private var vaultMountReady = false
    @State private var identityMountReady = false
    @State private var menu = false
    @State private var sidebarSearch = false
    @State private var passNavigationBlocked = false
    @State private var pendingMenuOpen = false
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
        config.edgeWidth = 24
        config.edgeSwipeEnabled = visibleRoots.contains(page) && !focused && !keyboard && !systemKeyboard && !launch && !passNavigationBlocked && quickMode == nil
        config.hapticsEnabled = false
        config.closingSwipeEnabled = !systemKeyboard && !keyboard
        return config
    }
    private func rootChrome<V: View>(_ view: V, page root: Page) -> some View {
        view.onAppear { visibleRoots.insert(root) }
            .onDisappear { visibleRoots.remove(root) }
    }
    // Keep independent opaque view types at each composition boundary. The
    // Release compiler must not infer the tabs, overlays, notifications and
    // async lifecycle handlers as one enormous SwiftUI expression.
    private var chatTab: some View {
        NavigationStack {
            rootChrome(
                KelvinVaultChat(
                    state: state,
                    focused: $focused,
                    rootActive: page == .chat,
                    keyboardVisibilityChanged: { keyboard = $0 },
                    openStorage: { _ in page = .vault },
                    navigationBlocked: { passNavigationBlocked = $0 }
                )
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        menuButton
                        quickAccessButton
                    }
                },
                page: .chat
            )
        }
        .toolbar(keyboard || systemKeyboard || focused ? .hidden : .visible, for: .tabBar)
        .tabItem { Label("Kelvin Pass", systemImage: "message") }
        .tag(Page.chat)
    }

    private var vaultPlaceholder: some View {
        VStack(spacing: 14) {
            if state.bootstrapPhase == .idle || state.bootstrapPhase == .opening || state.bootstrapPhase == .restoring {
                ProgressView()
                if !state.session.isLocal {
                    Text("Restoring Kelvin Cloud…").foregroundStyle(.secondary)
                }
            } else {
                Text(LocalizedStringKey(state.store == nil ? "Unable to open local memory" : "Not synced"))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Retry") { Task { await state.start() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.foregroundBusy)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
    }

    @ViewBuilder private var vaultContent: some View {
        if vaultMountReady {
            if let w = state.workspace {
                // The Vault owns its list and presentation boundaries; keep the tab typed.
                VaultItemSections(state: state, workspace: w, search: $vaultSearch, rootDashboard: true, rootActive: page == .vault)
                    .id(w)
                    .searchable(text: $vaultSearch, isPresented: $vaultSearchPresented, placement: .automatic, prompt: Text("Search Vault"))
                    .searchToolbarBehavior(.minimize)
            } else {
                vaultPlaceholder
            }
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityHidden(true)
        }
    }

    private var vaultTab: some View {
        NavigationStack {
            rootChrome(
                vaultContent
                    .navigationTitle("Kelvin.passwords")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { menuButton }
                        ToolbarItem(placement: .principal) {
                            VStack(alignment: .leading, spacing: 0) {
                                KelvinWordmark(width: 72)
                                Text("passwords").font(.system(size: 12, weight: .bold)).foregroundStyle(.primary)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Kelvin passwords")
                        }
                    }
                    .privacySensitive(),
                page: .vault
            )
        }
        // Let the system coordinate search and keyboard chrome on this tab.
        // Do not change UITabBar visibility during a native search transition.
        .tabItem { Label("Vault", systemImage: "lock.shield.fill") }
        .tag(Page.vault)
    }

    @ViewBuilder private var identityContent: some View {
        if identityMountReady { KelvinSimpleSettings(state: state, identity: identity) }
        else { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityHidden(true) }
    }

    private var identityTab: some View {
        NavigationStack {
            rootChrome(
                identityContent
                    .navigationTitle("Kelvin ID")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { menuButton } },
                page: .you
            )
        }
        .tabItem { Label("Kelvin ID", systemImage: "person.crop.circle.fill") }
        .tag(Page.you)
    }

    private func resetVaultSearch() {
        if vaultSearchPresented { vaultSearchPresented = false }
        if !vaultSearch.isEmpty { vaultSearch = "" }
    }

    private var tabs: some View {
        TabView(selection: $page) {
            chatTab
            vaultTab
            identityTab
        }
        .onChange(of: page) { _, _ in
            focused = false
            keyboard = false
            pendingMenuOpen = false
            resetVaultSearch()
        }
        .task(id: page) {
            if page == .you, !identityMountReady {
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                guard !Task.isCancelled, page == .you else { return }
                identityMountReady = true; return
            }
            guard page == .vault, !vaultMountReady else { return }
            // First mount only. Returning tabs retain navigation identity;
            // rootActive still hides protected content and tears down local tasks.
            // A quick switch away never installs the protected tree.
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            guard !Task.isCancelled, page == .vault else { return }
            vaultMountReady = true
        }
        .onChange(of: state.workspace) { _, _ in resetVaultSearch() }
        .onChange(of: state.vaultAuthorized) { _, allowed in
            if !allowed { resetVaultSearch() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { resetVaultSearch() }
        }
    }

    private var drawerMenu: some View {
        KelvinConversationMenu(state: state, searchPresented: $sidebarSearch, chatSelected: page == .chat,
            navigationBlocked: passNavigationBlocked,
            onDismiss: { menu = false },
            onOpen: { page = .chat; menu = false },
            onHome: { page = .chat; menu = false },
            onVault: { page = .vault; menu = false },
            onAccount: { page = .you; menu = false })
    }

    private var drawerSurface: some View {
        NavigationOverlay(isPresented: $menu, configuration: drawerConfig, onClosed: { sidebarSearch = false }) {
            tabs
        } menu: {
            drawerMenu
        } closedControls: { EmptyView() } openControls: { EmptyView() }
    }

    private var keyboardSurface: some View {
        drawerSurface
            .onChange(of: menu) { _, opened in
                if !opened && sidebarSearch && systemKeyboard {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in systemKeyboard = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in systemKeyboard = false }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                if pendingMenuOpen { pendingMenuOpen = false; menu = true }
            }
    }

    private func restoreProviderIfOnline() async {
        guard !Task.isCancelled, !state.passOfflineMode else { return }
        await PassSIWCAccount.shared.restoreConnection()
    }

    private func providerSceneChanged(_ phase: ScenePhase) {
        if phase == ScenePhase.background {
            PassSIWCAccount.shared.suspendNetwork(owner: state.session.account.id)
        } else if phase == ScenePhase.active && !state.passOfflineMode {
            Task { await restoreProviderIfOnline() }
        }
    }

    private var providerSurface: some View {
        keyboardSurface
            .task { await restoreProviderIfOnline() }
            .onChange(of: scenePhase) { _, phase in providerSceneChanged(phase) }
            .onChange(of: state.passOfflineMode) { _, offline in
                if !offline && scenePhase == ScenePhase.active {
                    Task { await restoreProviderIfOnline() }
                }
            }
    }

    private var preferredScheme: ColorScheme? {
        if appearance == "Dark" { return .dark }
        if appearance == "Light" { return .light }
        return nil
    }

    @ViewBuilder private var quickOverlay: some View {
        if let mode = quickMode {
            KelvinAmbientExperience(state: state, initialMode: mode, close: { dismissQuickAccess() }, continueChat: { page = .chat; dismissQuickAccess() })
                .transition(.opacity.combined(with: .move(edge: .top)))
                .zIndex(2)
        }
    }

    private var presentationSurface: some View {
        providerSurface
            .background(KelvinDesign.dashboardBackground.ignoresSafeArea())
            .tint(KelvinDesign.accent(accent))
            .preferredColorScheme(preferredScheme)
            .accessibilityHidden(quickMode != nil)
            .allowsHitTesting(quickMode == nil)
            .overlay { quickOverlay }
            .overlay { if launch { KelvinLaunchMark().transition(.opacity) } }
    }

    private var quickAccessSurface: some View {
        presentationSurface
            .onChange(of: quickRouter.pending?.id) { _, _ in receiveQuickAccess() }
            .onChange(of: launch) { _, _ in receiveQuickAccess() }
            .onChange(of: state.workspace) { _, _ in
                KelvinQuickRuntime.rememberWorkspace(state)
                KelvinQuickRuntime.shared.invalidate()
                receiveQuickAccess()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == ScenePhase.active { receiveQuickAccess() }
            }
            .onChange(of: incomingDocument != nil) { _, present in
                if present { dismissQuickAccess() } else { receiveQuickAccess() }
            }
            .onAppear { receiveQuickAccess() }
    }

    private func bootstrapHost() async {
        await state.start()
        if !reducedMotion {
            do { try await Task.sleep(for: .milliseconds(700)) }
            catch { return }
        }
        guard !Task.isCancelled else { return }
        withAnimation(reducedMotion ? nil : .easeOut(duration: 0.22)) { launch = false }
    }

    // A view's long-lived task may capture an old ScenePhase value. Consult
    // the current application state; the sync coordinator still owns all
    // protected-data, offline, identity and single-flight gates.
    private func runPeriodicSync() async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(45)) }
            catch { return }
            guard !Task.isCancelled else { return }
            let applicationState: UIApplication.State = UIApplication.shared.applicationState
            if applicationState == UIApplication.State.active {
                state.requestAllSync()
            }
        }
    }

    private func resumeHost() async {
        guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }
        if state.workspace == nil && state.bootstrapPhase != .restoring {
            await state.start()
        }
        guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }
        state.resumeScheduledSync()
    }

    private func hostSceneChanged(_ phase: ScenePhase) {
        if phase == ScenePhase.background {
            pendingMenuOpen = false
            menu = false
            sidebarSearch = false
            state.suspendScheduledSync(clearBaseline: true)
            state.lockVaultAccess()
            KelvinMarkdownCache.shared.clear()
        } else if phase == ScenePhase.active {
            Task { await resumeHost() }
        }
    }

    private var lifecycleSurface: some View {
        quickAccessSurface
            .task { await bootstrapHost() }
            .task { await runPeriodicSync() }
            .onChange(of: scenePhase) { _, phase in hostSceneChanged(phase) }
    }

    private func protectedDataAvailable() {
        if scenePhase == ScenePhase.active {
            Task { await resumeHost() }
        }
    }

    private func protectedDataUnavailable() {
        pendingMenuOpen = false
        menu = false
        sidebarSearch = false
        resetVaultSearch()
        state.suspendScheduledSync(clearBaseline: true)
        state.lockVaultAccess()
        PassSIWCAccount.shared.suspendNetwork(owner: state.session.account.id)
        KelvinQuickRuntime.shared.invalidate()
        KelvinMarkdownCache.shared.clear()
    }

    private var protectedSurface: some View {
        lifecycleSurface
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in KelvinMarkdownCache.shared.clear() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in protectedDataAvailable() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in protectedDataUnavailable() }
            .onChange(of: state.sessionExpired) { _, expired in
                if expired && identity.session == state.session && !identity.working { identity.expired() }
            }
            .onDisappear {
                state.suspendScheduledSync(clearBaseline: true)
                KelvinMarkdownCache.shared.clear()
            }
    }

    private var statusPresented: Binding<Bool> {
        Binding(get: { !state.status.isEmpty }, set: { if !$0 { state.status = "" } })
    }

    var body: some View {
        protectedSurface
            .fullScreenCover(item: $incomingDocument) { incoming in
                KelvinExternalDocumentSheet(state: state, incoming: incoming)
            }
            .alert("Kelvin", isPresented: statusPresented) {
                Button("OK") { state.status = "" }
            } message: {
                Text(state.status)
            }
    }

    private var quickAccessButton: some View {
        Button { openQuickAccess(.chat) } label: {
            Image(systemName: "sparkles").font(.system(size: 19, weight: .medium))
        }.accessibilityLabel("Kelvin Quick Access")
            .disabled(launch || state.workspace == nil || passNavigationBlocked || state.busy || incomingDocument != nil || quickMode != nil)
    }
    private func receiveQuickAccess() {
        guard scenePhase == .active, !launch, state.workspace != nil, incomingDocument == nil, quickRouter.pending != nil else { return }
        guard let mode = quickRouter.consume(account: state.session.account.id) else { return }
        guard !passNavigationBlocked, quickMode == nil, !state.sessionExpired else {
            state.status = KelvinLanguage.text("Finish or close the current entry first."); return
        }
        openQuickAccess(mode)
    }
    private func openQuickAccess(_ mode: KelvinQuickMode) {
        guard !launch, !passNavigationBlocked, state.workspace != nil, incomingDocument == nil, quickMode == nil, !state.sessionExpired else { return }
        focused = false; menu = false; pendingMenuOpen = false; sidebarSearch = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        withAnimation(reducedMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86)) { quickMode = mode }
    }
    private func dismissQuickAccess() {
        guard quickMode != nil else { return }
        withAnimation(reducedMotion ? nil : .easeInOut(duration: 0.24)) { quickMode = nil }
    }
    private var menuButton: some View {
        // System toolbar provides the glass surround; do not nest another glass circle.
        Button {
            focused = false
            if systemKeyboard || keyboard {
                pendingMenuOpen = true
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            } else { menu = true }
        } label: {
            Image(systemName: "line.3.horizontal").font(.system(size: 22, weight: .medium))
        }.accessibilityLabel("Menu")
    }
}

/// The external file remains an encrypted transient copy until the user explicitly opens it.
/// The existing viewer performs password/recovery and import authorization independently.
@MainActor private struct KelvinExternalDocumentSheet: View {
    @ObservedObject var state: AppState
    let incoming: KelvinExternalPass
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var viewer: VaultDocument?
    @State private var job: Task<Void, Never>?
    @State private var failure = false
    var body: some View {
        Group {
            if let viewer {
                KelvinVaultProtectedPassViewer(state: state, document: viewer)
            } else {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            VStack(alignment: .leading, spacing: 12) {
                                Image("KelvinPassDocumentMark").resizable().scaledToFit().frame(width: 76, height: 88).accessibilityHidden(true)
                                Text(verbatim: incoming.filename).font(.title2.bold()).lineLimit(3)
                                Text("Encrypted document").foregroundStyle(.secondary)
                                KelvinLocalizedByteCount(bytes: Int64(incoming.bytes.count)).font(.caption).foregroundStyle(.secondary)
                            }.kelvinCard()
                            Text("Open document").font(.headline)
                            Text("Your information is not imported until you confirm.").font(.subheadline).foregroundStyle(.secondary)
                            if state.workspace == nil || job != nil { ProgressView().frame(maxWidth: .infinity) }
                            if failure { Text("Operation not authorized or unavailable").font(.footnote).foregroundStyle(.red) }
                            KelvinPrimaryButton(title: "Open document") { open() }
                                .disabled(state.workspace == nil || state.busy || state.sessionExpired || job != nil || phase != .active)
                        }.padding(KelvinDesign.pageInset)
                    }.background(KelvinDesign.dashboardBackground)
                        .navigationTitle("Kelvin Document").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { close() } } }
                }
            }
        }.privacySensitive()

            .onChange(of: phase) { _, value in if value == .background { close() } }
            .onChange(of: state.sessionExpired) { _, expired in if expired { close() } }
            .onChange(of: state.workspace) { previous, next in if previous != nil && previous != next { close() } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in close() }
            .onDisappear { job?.cancel(); job = nil }
    }
    private func open() {
        guard let workspace = state.workspace, phase == .active, job == nil, !state.sessionExpired else { return }
        failure = false
        job = Task { @MainActor in
            defer { job = nil }
            do {
                try await state.authorizeVaultAccess()
                try Task.checkCancellation()
                guard phase == .active, state.workspace == workspace,
                      state.kelvinDocumentAuthorizationToken(workspace: workspace) != nil else { throw KelvinError.denied }
                viewer = try VaultDocument(workspace: workspace, title: incoming.filename, mediaType: KelvinVaultProjection.mimeType, bytes: incoming.bytes)
            } catch { if !Task.isCancelled { failure = true } }
        }
    }
    private func close() { job?.cancel(); job = nil; viewer = nil; dismiss() }
}

// Sidebar owns paging/search state; changing a query never changes the active transcript.
// Only encrypted Pass thread metadata is shown; search never changes the active thread.
@MainActor private struct KelvinConversationMenu: View {
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @ObservedObject var state: AppState
    @Binding var searchPresented: Bool
    let chatSelected: Bool
    let navigationBlocked: Bool
    let onDismiss: () -> Void
    let onOpen: () -> Void
    let onHome: () -> Void
    let onVault: () -> Void
    let onAccount: () -> Void
    @State private var query = ""
    @State private var results: [ConversationSummary] = []
    @State private var cards: [VaultItemSummary] = []
    @State private var limit = ConversationPolicy.pageSize
    @State private var pinnedExpanded = false
    @State private var archivedExpanded = false
    @State private var renameTarget: ConversationSummary?
    @State private var renameText = ""
    @State private var deleteTarget: ConversationSummary?
    @State private var selectedCard: VaultItemSummary?
    @State private var searching = false
    private var unlocked: Bool { state.vaultAuthorized && !state.sessionExpired && phase == .active && UIApplication.shared.isProtectedDataAvailable }
    private var blocked: Bool { state.busy || navigationBlocked }
    private var filtering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var matches: [ConversationSummary] { filtering ? results : state.passConversations }
    private struct SearchKey: Equatable { let query: String; let revision: UUID; let vaultRevision: Int; let enabled: Bool }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { viewport in
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    header
                    OverlaySidebarRow("Kelvin Pass", systemImage: "house", style: .primary, action: onHome).disabled(navigationBlocked)
                    OverlaySidebarRow("Vault", systemImage: "lock.shield", style: .primary, action: onVault).disabled(navigationBlocked)
                    OverlaySidebarRow("Kelvin ID", systemImage: "person.crop.circle", style: .primary, action: onAccount).disabled(navigationBlocked)
                    if unlocked {
                        if !filtering {
                            let pinned = matches.filter { $0.pinned && !$0.archived }
                            if pinned.count > 2 { section("Pinned", expanded: $pinnedExpanded) } else { sectionTitle("Pinned") }
                            if pinned.isEmpty { empty("No pinned chats") }
                            ForEach(pinnedExpanded ? pinned : Array(pinned.prefix(2))) { chatRow($0) }
                        }
                        sectionTitle("Chats").id("sidebar-results")
                        let recent = matches.filter { filtering || (!$0.pinned && !$0.archived) }
                        if recent.isEmpty && !searching { empty(filtering ? "No matching records." : "No chats yet") }
                        ForEach(Array(recent.prefix(limit))) { chatRow($0) }
                        if recent.count > limit {
                            Button("Load older chats") { limit += ConversationPolicy.pageSize }
                                .font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain).frame(minHeight: 44)
                        }
                        if !filtering && matches.contains(where: { $0.archived }) {
                            section("Archived chats", expanded: $archivedExpanded)
                            if archivedExpanded { ForEach(matches.filter(\.archived)) { chatRow($0) } }
                        }
                        if filtering && !cards.isEmpty {
                            sectionTitle("Vault")
                            ForEach(cards) { item in
                                Button { selectedCard = item } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: item.kind == .password ? "lock.fill" : "key.fill").foregroundStyle(.secondary)
                                        Text(item.title).lineLimit(2)
                                    }.frame(minHeight: 46, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(blocked)
                            }
                        }
                        if searching { ProgressView().frame(maxWidth: .infinity).padding(8) }
                    } else {
                        Button { Task { try? await state.authorizeVaultAccess() } } label: {
                            Label("Unlock Vault", systemImage: "lock.shield").frame(minHeight: 48)
                        }.buttonStyle(.bordered).padding(.top, 18).disabled(state.busy)
                    }
                }.padding(.horizontal, 22).padding(.bottom, 16)
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .topLeading)
                    // Behind the actual compact buttons: unused row tails and the
                    // remaining viewport dismiss, without selecting a conversation.
                    .background { dismissSurface }
            }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
            .onChange(of: searchPresented) { _, shown in if shown { proxy.scrollTo("sidebar-results", anchor: .top) } }
            }
            }
            footer
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
        .onChange(of: searchPresented) { _, visible in if !visible { clearSearch() } }
        .onChange(of: unlocked) { _, allowed in if !allowed { clearSearch(); searchPresented = false; selectedCard = nil; renameTarget = nil; renameText = ""; deleteTarget = nil } }
        .onChange(of: state.workspace) { _, _ in clearSearch(); selectedCard = nil; renameTarget = nil; renameText = ""; deleteTarget = nil }
        .task(id: SearchKey(query: query, revision: state.passHistoryRevision, vaultRevision: state.vaultCloudGeneration, enabled: unlocked && searchPresented)) {
            let requested = query
            guard unlocked, searchPresented, filtering else { results = []; cards = []; searching = false; return }
            searching = true
            try? await Task.sleep(for: .milliseconds(180)); guard !Task.isCancelled else { return }
            let found = await state.findPassChats(requested)
            let records = await state.findPassCards(requested)
            guard !Task.isCancelled, query == requested, unlocked else { return }
            results = found; cards = records; searching = false
        }
        .onChange(of: query) { _, _ in limit = ConversationPolicy.pageSize; results = []; cards = [] }
        .alert("Rename chat", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil; renameText = "" } })) {
            TextField("Chat title", text: $renameText)
            Button("Cancel", role: .cancel) { renameTarget = nil; renameText = "" }
            Button("Save") { if let id = renameTarget?.id { let title = renameText; renameTarget = nil; renameText = ""; Task { await state.editPassChat(id, title: title) } } }
        }
        .confirmationDialog("Delete conversation?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), titleVisibility: .visible) {
            Button("Delete chat only", role: .destructive) { if let id = deleteTarget?.id { deleteTarget = nil; Task { await state.deletePassChat(id) } } }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        } message: { Text("Saved passwords and documents remain in Vault.") }
        .sheet(item: $selectedCard) { item in
            NavigationStack {
                ScrollView { if unlocked { SecureVaultNativeCard(state: state, item: item).padding(20) } }
                    .navigationTitle("Vault").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { selectedCard = nil } } }
            }.privacySensitive().overlay { if !unlocked { KelvinDesign.background.ignoresSafeArea() } }
        }
    }
    private var dismissSurface: some View {
        Color.clear.contentShape(Rectangle()).onTapGesture(perform: onDismiss).accessibilityHidden(true)
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            KelvinWordmark(width: 132).padding(.top, 18).padding(.bottom, 4)
            Label("Secured by Kelvin Pass", systemImage: "checkmark.shield").font(.subheadline.weight(.semibold))
            Text("Passwords, access keys and file contents are protected in your Vault. External AI does not receive protected values or file contents.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading)
    }
    private var footer: some View {
        HStack(spacing: 10) {
            if searchPresented && unlocked {
                KelvinGlassSearch(prompt: KelvinLanguage.text("Search on device", locale: locale), text: $query, autoFocus: true)
            } else {
                Button { state.newPassChat(); onOpen() } label: {
                    Label("New chat", systemImage: "square.and.pencil").font(.subheadline.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity, minHeight: 46)
                        .foregroundStyle(.white).background(Color(red: 121.0/255, green: 72.0/255, blue: 197.0/255), in: Capsule())
                }.buttonStyle(.plain).disabled(blocked || !unlocked).opacity(blocked || !unlocked ? 0.55 : 1)
            }
            Button { if searchPresented { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }; searchPresented.toggle() } label: {
                Image(systemName: searchPresented ? "xmark" : "magnifyingglass").font(.system(size: 19, weight: .medium)).frame(width: 46, height: 46)
            }.buttonStyle(.plain).overlayGlassCapsule().accessibilityLabel(Text(searchPresented ? "Close" : "Search on device")).disabled(!unlocked)
            if !searchPresented {
                Button(action: onAccount) {
                    Image(systemName: "person.crop.circle.fill").font(.system(size: 29)).foregroundStyle(Color(red: 121.0/255, green: 72.0/255, blue: 197.0/255)).frame(width: 44, height: 46)
                }.buttonStyle(.plain).accessibilityLabel("Kelvin ID").disabled(navigationBlocked)
            }
        }.padding(.horizontal, 20).padding(.top, 9).padding(.bottom, 8)
        .background { dismissSurface }
        .background(alignment: .top) { Divider().allowsHitTesting(false) }
    }
    private func empty(_ text: String) -> some View { Text(LocalizedStringKey(text)).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8) }
    private func sectionTitle(_ title: String) -> some View {
        Text(LocalizedStringKey(title)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader).padding(.top, 18).padding(.bottom, 5)
    }
    private func section(_ title: String, expanded: Binding<Bool>) -> some View {
        Button { expanded.wrappedValue.toggle() } label: {
            HStack(spacing: 8) { sectionTitle(title); Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 12) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func chatRow(_ chat: ConversationSummary) -> some View {
        let active = chatSelected && chat.id == state.passConversation
        return Button { Task { if await state.openPassChat(chat.id) { onOpen() } } } label: {
            HStack(spacing: 9) {
                if chat.pinned || chat.archived {
                    Image(systemName: chat.pinned ? "pin.fill" : "archivebox").font(.system(size: 15)).foregroundStyle(.secondary).frame(width: 20)
                }
                Text(chat.title == "Vault" ? KelvinLanguage.text("Previous discussions", locale: locale) : chat.title).font(.body).lineLimit(2)
                if active { Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor) }
            }.padding(.horizontal, 8).padding(.vertical, 5).frame(minHeight: 46, alignment: .leading)
                .background(active ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 13))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(blocked).accessibilityAddTraits(active ? .isSelected : [])
        .contextMenu {
            if !chat.archived { Button { Task { await state.editPassChat(chat.id, pinned: !chat.pinned) } } label: { Label(LocalizedStringKey(chat.pinned ? "Unpin chat" : "Pin chat"), systemImage: chat.pinned ? "pin.slash" : "pin") } }
            Button { renameText = chat.title; renameTarget = chat } label: { Label("Rename chat", systemImage: "pencil") }
            Button { Task { await state.editPassChat(chat.id, archived: !chat.archived) } } label: { Label(LocalizedStringKey(chat.archived ? "Unarchive chat" : "Archive chat"), systemImage: "archivebox") }
            Button(role: .destructive) { deleteTarget = chat } label: { Label("Delete", systemImage: "trash") }
        } preview: {
            VStack(alignment: .leading, spacing: 12) {
                Label(chat.title, systemImage: "lock.shield").font(.headline)
                Text("Secured by Kelvin Pass").font(.caption).foregroundStyle(.secondary)
            }.padding(24).frame(width: 250, alignment: .leading).privacySensitive()
        }
    }
    private func clearSearch() { query = ""; results = []; cards = []; searching = false; limit = ConversationPolicy.pageSize }
}
private struct KelvinChatShareSheet: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [text], applicationActivities: nil) }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

final class KelvinMarkdownCache: NSObject, @unchecked Sendable {
    private final class Entry: NSObject { let document: MarkdownDocumentModel; init(_ document: MarkdownDocumentModel) { self.document = document } }
    static let shared = KelvinMarkdownCache()
    private let cache = NSCache<NSString, Entry>()
    private override init() {
        super.init()
        cache.countLimit = 90; cache.totalCostLimit = 8 * 1024 * 1024
        NotificationCenter.default.addObserver(self, selector: #selector(memoryWarning(_:)), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }
    @objc private func memoryWarning(_ notification: Notification) { clear() }
    private let lock = NSLock()
    private var generation = UUID()
    func clear() { lock.lock(); generation = UUID(); cache.removeAllObjects(); lock.unlock() }
    func document(_ text: String) -> MarkdownDocumentModel {
        let key = text as NSString
        lock.lock(); let epoch = generation; let existing = cache.object(forKey: key); lock.unlock()
        if let existing { return existing.document }
        let doc = MarkdownDocumentModel(source: text)
        lock.lock(); if generation == epoch, text.utf8.count <= 256 * 1024 { cache.setObject(Entry(doc), forKey: key, cost: max(1, text.utf8.count * 4)) }; lock.unlock()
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
        case .text(let snapshot): if !snapshot.isEmpty && snapshot != text { text = snapshot }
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
    private var model: String? { state.passOfflineMode || state.sessionExpired ? nil : account.status().confirmedModel }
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
                                }.disabled(account.isManaging || account.isInferring)
                            }
                            Divider()
                            Button { Task { await account.restoreConnection(force: true) } } label: { Label("Refresh models", systemImage: "arrow.clockwise") }.disabled(account.isManaging || account.isInferring)
                        }
                        Button { focused = false; connection = true } label: { Label(LocalizedStringKey(account.connected ? "Connection settings" : "Connect ChatGPT"), systemImage: "gearshape") }
                    } label: {
                        HStack(spacing: 4) {
                            Circle().fill(model != nil && account.inferenceTested ? Color.green : Color.orange).frame(width: 5, height: 5)
                            Text(model.map { String($0.dropFirst(7)) } ?? "ChatGPT").font(.caption2).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                        }.foregroundStyle(.secondary).padding(.top, 3)
                    }.disabled(!state.canManageProvider || job != nil || pending != nil)
                }.frame(maxWidth: 200)
                Spacer(minLength: 8)
                KelvinIconButton(symbol: "square.and.pencil", label: "New chat") { focused = false; state.newChat() }.disabled(state.busy)
            }.padding(.horizontal, 20).padding(.top, 4)
            Spacer(minLength: 0)
        }
        .frame(height: formaHeaderHeight, alignment: .top)
        .background(KelvinDesign.background)
    }
    var body: some View {
        NativeComposerHost(focused: focused, keyboardVisibilityChanged: keyboardChanged) {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                ScrollView { LazyVStack(alignment: .leading, spacing: 18) {
                    if state.workspace == nil { Text(LocalizedStringKey(state.cloudStatus)).foregroundStyle(.secondary); Button("Retry sync") { Task { await state.syncCloud() } }.disabled(state.busy || state.memorySyncBusy || state.passOfflineMode) }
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
                    KelvinDirectSIWCCard(enabled: state.canManageProvider, offline: state.passOfflineMode, enableOnline: { state.setPassOfflineMode(false) }, select: { _ in connection = false }, autoSelect: true).padding(KelvinDesign.pageInset)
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
                guard let photo = try await item.loadTransferable(type: KelvinPrivatePhoto.self) else { throw KelvinError.invalidInput }
                let output = try await KelvinBackground.run { try SecureScreenshot.read(photo.bytes) }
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

// Kelvin ID Wallet is presentation only. It never loads secret values or recovery material.
private struct KelvinIDWalletCard: View {
    let account: KelvinAccount
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                KelvinBrandWordmark(width: 122)
                Spacer(minLength: 12)
                Image(systemName: "lock.fill")
                    .font(.system(size: 25, weight: .medium)).foregroundStyle(.white)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 20)
            Text("Kelvin ID").font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.66))
            Text("Personal Account").font(.title2.weight(.semibold)).foregroundStyle(.white)
            Text(verbatim: account.email ?? (account.provider == "local" ? KelvinLanguage.text("Local profile") : account.id))
                .font(.subheadline).foregroundStyle(.white.opacity(0.74))
                .lineLimit(2).truncationMode(.middle)
            Spacer(minLength: 12)
            Rectangle().fill(Color.white.opacity(0.16)).frame(height: 1)
            Text(verbatim: "Kelvin Passwords Wallet")
                .font(.subheadline.weight(.medium)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 224)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .accessibilityElement(children: .combine)
        .privacySensitive()
    }
}

// Value-only settings routes. Memory and Contexts share this router to avoid
// recursive destination construction and unbounded generic view expansion.
private enum KelvinIDRoute: Hashable {
    case profile, iCloud, transfer, devices, privacy, appearance, language, more
    case technologies, about, blog, privacyPolicy, terms, legalHistory, mail
    case cloud, memory, contexts, connections, notifications, help, encryptedVault
    case context(UUID)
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
    @State private var walletMode: KelvinWalletMode?
    @AppStorage(KelvinLanguage.preferenceKey) private var language = KelvinLanguage.system
    @AppStorage("kelvin.context.memory") private var useMemory = false
    @AppStorage("kelvin.context.suggestions") private var suggestMemory = false
    @AppStorage("kelvin.context.relatedHistory") private var useRelatedHistory = false
    @Environment(\.locale) private var locale
    private var contextTitle: String? { state.workspaces.first { $0.id == state.workspace }?.name }
    private var personalContext: Workspace? { state.workspaces.first { $0.name.caseInsensitiveCompare("Personal") == .orderedSame } }
    private func link(_ title: String, _ symbol: String, _ color: Color, value: String? = nil, route: KelvinIDRoute) -> some View {
        NavigationLink(value: route) { KelvinSettingsRow(title: title, symbol: symbol, value: value, color: color) }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
    }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                rootCard {
                    rootLink("My profile", "person.crop.circle.fill", .gray, value: state.session.account.email, route: .profile)
                }
                KelvinIDWalletCard(account: state.session.account)
                walletActions
                connectedMailSettings
                rootCard {
                    rootLink("iCloud", "icloud", .cyan, route: .iCloud)
                    rootDivider
                    rootLink("Kelvin Pass", "lock.doc", KelvinDesign.amethyst, value: ".kelvinpass", route: .transfer)
                    rootDivider
                    rootLink("Devices", "iphone.and.arrow.forward", .blue, route: .devices)
                }
                rootCard {
                    rootLink("Privacy", "lock.shield.fill", .gray, route: .privacy)
                }
                rootCard {
                    rootLink("Appearance", "circle.lefthalf.filled", .gray, route: .appearance)
                    rootDivider
                    rootLink("Language", "globe", .gray, route: .language)
                    rootDivider
                    rootLink("More settings", "slider.horizontal.3", .gray, route: .more)
                }
                rootCard {
                    rootLink("Kelvin Technologies", "square.stack.3d.up", KelvinDesign.amethyst, route: .technologies)
                    rootDivider
                    rootLink("About Kelvin", "info.circle", .gray, route: .about)
                    rootDivider
                    rootLink("Blog", "newspaper", .gray, route: .blog)
                    rootDivider
                    rootLink("Privacy Policy", "hand.raised", .gray, route: .privacyPolicy)
                    rootDivider
                    rootLink("Terms of Use", "doc.text", .gray, route: .terms)
                    rootDivider
                    rootLink("Legal history", "clock.arrow.circlepath", .gray, route: .legalHistory)
                }
            }.padding(.horizontal, KelvinDesign.pageInset).padding(.vertical, 16)
                .frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollEdgeEffectHidden(true, for: .all)
        .background(KelvinDesign.dashboardBackground.ignoresSafeArea())
        .privacySensitive()
        .navigationDestination(for: KelvinIDRoute.self) { route in
            destination(for: route)
        }
        .sheet(item: $walletMode) { mode in
            NavigationStack { KelvinWalletTransferPage(state: state, mode: mode, modal: true) }
        }
    }
    // Only the selected route constructs its destination. Do not put destination
    // view values into every link in the ID dashboard's view graph.
    private func destination(for route: KelvinIDRoute) -> AnyView {
        switch route {
        case .profile: return AnyView(accountPage)
        case .iCloud: return AnyView(iCloudPage)
        case .transfer: return AnyView(transferPage)
        case .devices: return AnyView(devicesPage)
        case .privacy: return AnyView(privacyPage)
        case .appearance: return AnyView(KelvinAppearancePage(state: state))
        case .language: return AnyView(languagePage)
        case .more: return AnyView(moreSettingsPage)
        case .technologies: return AnyView(KelvinTechnologiesPage())
        case .about: return AnyView(aboutPage)
        case .blog: return AnyView(blogPage)
        case .privacyPolicy: return AnyView(KelvinLegalPage(document: .privacy))
        case .terms: return AnyView(KelvinLegalPage(document: .terms))
        case .legalHistory: return AnyView(legalHistoryPage)
        case .mail: return AnyView(KelvinConnectedMailPage(state: state))
        case .cloud: return AnyView(cloudPage)
        case .memory: return AnyView(KelvinMemoryPage(state: state, context: personalContext, personal: true))
        case .contexts: return AnyView(KelvinContextsPage(state: state))
        case .connections: return AnyView(connectionPage)
        case .notifications: return AnyView(KelvinNotificationsPage())
        case .help: return AnyView(helpPage)
        case .encryptedVault: return AnyView(KelvinVaultCloudSettings(state: state).toolbar(.hidden, for: .tabBar))
        case .context(let id):
            return AnyView(KelvinMemoryPage(state: state, context: state.workspaces.first { $0.id == id }, personal: false))
        }
    }
    private func rootCard<Content: View>(@ViewBuilder content: () -> Content) -> AnyView {
        AnyView(VStack(spacing: 0, content: content)
            .padding(.horizontal, 16).padding(.vertical, 4)
            .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous)))
    }
    private var rootDivider: some View { Divider().padding(.leading, 44) }
    private func rootLink(_ title: String, _ symbol: String, _ color: Color, value: String? = nil, route: KelvinIDRoute) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 10) {
                KelvinSettingsIcon(symbol: symbol, color: color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalizedStringKey(title)).font(.body).fixedSize(horizontal: false, vertical: true)
                    if let value { Text(verbatim: value).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle) }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }.foregroundStyle(.primary).frame(minHeight: 52).padding(.vertical, 4).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("kelvin.id." + title)
    }
    private var walletActions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            walletCapsule("Download wallet", symbol: "arrow.down.to.line", prominent: true, mode: .export)
            walletCapsule("Import wallet", symbol: "arrow.up.from.line", prominent: false, mode: .importFile)
        }
    }
    private func walletCapsule(_ title: String, symbol: String, prominent: Bool, mode: KelvinWalletMode) -> some View {
        Button { walletMode = mode } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.subheadline.weight(.semibold)).fixedSize().accessibilityHidden(true)
                Text(LocalizedStringKey(title)).font(.subheadline.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.65).allowsTightening(true)
            }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 52)
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .background(prominent ? Color.black : KelvinDesign.surface, in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain)
            .disabled(state.busy || state.workspace == nil)
    }
    private var connectedMailSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Kelvin Intelligence", systemImage: "fingerprint").font(.headline).foregroundStyle(KelvinDesign.amethyst)
            Text("Private mail connections").font(.subheadline).foregroundStyle(.secondary)
            NavigationLink(value: KelvinIDRoute.mail) {
                Text("Connect mail").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color(red: 121.0/255, green: 72.0/255, blue: 197.0/255), in: Capsule())
                    .contentShape(Capsule())
            }.buttonStyle(.plain).accessibilityIdentifier("kelvin.connectedMail.entry")
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous))
    }
    private var iCloudPage: some View { KelvinPrivateFileSyncPage(state: state) }
    private var transferPage: some View { KelvinPassCenterPage(state: state) }
    private var devicesPage: some View {
        KelvinAccountSessionsPage(token: state.session.isLocal ? nil : state.session.token)
    }
    private var moreSettingsPage: some View {
        List {
            if !state.session.isLocal { KelvinSettingsGroup { link("Kelvin Cloud", "icloud.fill", .cyan, route: .cloud) } }
            KelvinSettingsGroup {
                link("Memory", "brain", .green, route: .memory)
                link("Contexts", "square.stack.fill", .blue, value: contextTitle, route: .contexts)
                link("Connections", "link", .purple, value: account.connected ? "ChatGPT" : nil, route: .connections)
            }
            KelvinSettingsGroup {
                link("Notifications and sounds", "bell.fill", .red, route: .notifications)
                link("Help", "questionmark.circle", .orange, route: .help)
            }
        }.kelvinSettingsList().kelvinSettingsPage("More settings")
    }
    private var blogPage: some View { KelvinEditorialBlogPage() }
    private var legalHistoryPage: some View { KelvinLegalHistoryPage(accountID: state.session.account.id) }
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
                NavigationLink(value: KelvinIDRoute.devices) { KelvinSettingsRow(title: "Active sessions", symbol: "iphone.and.arrow.forward", color: .orange) }
                }
                if !identity.error.isEmpty { Text(identity.error).font(.caption).foregroundStyle(.red) }
            }
            KelvinLegalLinks()
            Section {
                Button("Sign out", role: .destructive) { logoutDialog = true }.disabled(state.busy || identity.working)
                Button(LocalizedStringKey(state.session.isLocal ? "Delete local profile" : "Delete Kelvin Cloud account"), role: .destructive) { deleteAccountDialog = true }.disabled(state.busy || identity.working)
            }
        }.kelvinSettingsList().kelvinSettingsPage("My profile")
        .sheet(isPresented: $spyderAccountSheet) { KelvinSpyderSheet(identity: identity, linking: true) }
        .confirmationDialog(LocalizedStringKey(state.session.isLocal ? "Delete local profile?" : "Delete Kelvin Cloud account?"), isPresented: $deleteAccountDialog, titleVisibility: .visible) {
            Button("Permanently delete Kelvin account", role: .destructive) { Task { await state.manageAccount(identity: identity, delete: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(LocalizedStringKey(state.session.isLocal ? "Permanently deletes this device-only profile and its Vault. Exported copies are unchanged." : "Deletes your Kelvin account, cloud data, Vault and all Kelvin sessions. Confirm your identity to continue. Independent Spyder ID and exported files are unchanged.")) }
        .confirmationDialog("Sign out?", isPresented: $logoutDialog, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await state.manageAccount(identity: identity, delete: false) } }.disabled(state.busy || identity.working)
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
                Button("Sync now") { Task { await state.syncCloud() } }.disabled(state.busy || state.memorySyncBusy || state.passOfflineMode || state.cloudConflict)
                if state.memorySyncBusy { ProgressView().controlSize(.small) }
                if state.cloudConflict { Button("Resolve sync conflict") { conflictDialog = true }.disabled(state.passOfflineMode || state.memorySyncBusy || state.busy) }
            } footer: { Text("Chats, memory and preferences sync with Kelvin Cloud. Save attachments to your private iCloud from their chat cards. Files are never stored by Kelvin Cloud.") }
            Section {
                NavigationLink(value: KelvinIDRoute.encryptedVault) { KelvinSettingsRow(title: "Encrypted Vault", symbol: "lock.icloud", color: .gray) }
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
            } header: { Text("Memory and context") } footer: { Text("In Kelvin Pass, direct chat is optional. Only ordinary messages approved for context after enabling direct chat are eligible. Protected cards, local searches, older messages and other conversations are excluded. A protected card description is sent only when you send it in connected mode; its values and field labels stay local.") }
            Section {
                if !state.session.isLocal { NavigationLink(value: KelvinIDRoute.encryptedVault) { KelvinSettingsRow(title: "Encrypted Vault", symbol: "lock.icloud", color: .gray) } }
                NavigationLink(value: KelvinIDRoute.profile) { KelvinSettingsRow(title: "Account details", symbol: "person.crop.circle.fill", color: .red) }
            }
            KelvinLegalLinks()
        }.kelvinSettingsList().kelvinSettingsPage("Privacy")
        .onChange(of: useMemory) { _, _ in state.scheduleCloudSync() }
        .onChange(of: useRelatedHistory) { _, _ in state.scheduleCloudSync() }
        .onChange(of: suggestMemory) { _, _ in state.scheduleCloudSync() }
    }
    private var connectionPage: some View {
        List {
            Section("Artificial intelligence") {
                NavigationLink {
                    ScrollView { KelvinDirectSIWCCard(enabled: state.canManageProvider, offline: state.passOfflineMode, enableOnline: { state.setPassOfflineMode(false) }, select: { _ in }, autoSelect: false).padding(16) }.kelvinSettingsPage("ChatGPT")
                } label: { KelvinSettingsRow(title: "ChatGPT", symbol: "sparkles", value: KelvinLanguage.text(account.connected ? (account.inferenceTested ? "Connected" : "Account saved") : "Not connected", locale: locale), color: .gray) }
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
        return Button { language = code; state.scheduleCloudSync() } label: {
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
                NavigationLink(value: KelvinIDRoute.cloud) { KelvinSettingsRow(title: "Kelvin Cloud", symbol: "icloud.fill", color: .cyan) }
                NavigationLink(value: KelvinIDRoute.privacy) { KelvinSettingsRow(title: "Privacy", symbol: "lock.shield.fill", color: .gray) }
                NavigationLink(value: KelvinIDRoute.connections) { KelvinSettingsRow(title: "Connections", symbol: "link", color: .purple) }
            }
        }.kelvinSettingsList().kelvinSettingsPage("Help")
    }
    private var aboutPage: some View { KelvinEditorialAboutPage() }
}

// MARK: - Offline project information, editorial guides and legal history
// Public editorial text is independent of the Vault, account token and external AI.
private struct KelvinEditorialLanguagePicker: View {
    @Binding var russian: Bool
    var body: some View {
        Picker("Language", selection: $russian) {
            Text(verbatim: "English").tag(false)
            Text(verbatim: "Русский").tag(true)
        }.pickerStyle(.segmented)
    }
}

private struct KelvinEditorialHero: View {
    let headline: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            KelvinBrandWordmark(width: 170)
            Spacer(minLength: 16)
            Text(verbatim: headline).font(.title2.weight(.semibold))
                .foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: detail).font(.subheadline).foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .leading)
        .padding(22).background(Color.black, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

private enum KelvinEditorialArticle: String, CaseIterable, Identifiable {
    case wallet, iCloud, sessions, privateChat
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .wallet: return "lock.doc"
        case .iCloud: return "icloud"
        case .sessions: return "iphone.and.arrow.forward"
        case .privateChat: return "bubble.left.and.bubble.right"
        }
    }
    func title(_ ru: Bool) -> String {
        switch self {
        case .wallet: return ru ? "Ваш переносимый кошелёк" : "Your portable wallet"
        case .iCloud: return ru ? "Файлы и iCloud" : "Files and iCloud"
        case .sessions: return ru ? "Управляйте своими устройствами" : "Manage your devices"
        case .privateChat: return ru ? "Приватность в диалоге" : "Privacy in conversation"
        }
    }
    func category(_ ru: Bool) -> String {
        switch self {
        case .wallet, .iCloud: return ru ? "ХРАНИЛИЩЕ" : "VAULT"
        case .sessions: return ru ? "БЕЗОПАСНОСТЬ" : "SECURITY"
        case .privateChat: return ru ? "ПРИВАТНОСТЬ" : "PRIVACY"
        }
    }
    func summary(_ ru: Bool) -> String {
        switch self {
        case .wallet: return ru ? "Как перенести пароли и защищённые записи с помощью .kelvinpass." : "Move passwords and protected records with .kelvinpass."
        case .iCloud: return ru ? "Отдельная синхронизация документов, фотографий и архивов." : "Separate synchronization for documents, photos and archives."
        case .sessions: return ru ? "Как проверить доступ к аккаунту и завершить ненужный сеанс." : "Review account access and end a session you no longer need."
        case .privateChat: return ru ? "Чем локальный поиск отличается от запроса внешней модели." : "How local search differs from a request to an external model."
        }
    }
    func paragraphs(_ ru: Bool) -> [String] {
        switch self {
        case .wallet: return ru ? [
            "Откройте Kelvin ID и нажмите «Скачать». Подтвердите личность, создайте пароль архива длиной не менее 12 символов и выберите место сохранения файла. Архив содержит защищённые текстовые записи, но не фотографии и документы.",
            "На другом устройстве нажмите «Импортировать», выберите файл .kelvinpass (или старый .pass) и введите пароль архива. Совпадающие записи сохраняются, конфликтующие записи не заменяются автоматически. Записи из отсутствующих контекстов переносятся в выбранный контекст.",
            "Храните пароль архива отдельно. Kelvin не может восстановить забытый пароль. Не отправляйте его вместе с файлом."] : [
            "Open Kelvin ID and tap Download. Authenticate, create an archive password of at least 12 characters, and choose where to save the file. The archive contains protected text records, not photos or documents.",
            "On another device, tap Import, select the .kelvinpass file (or a legacy .pass file) and enter its archive password. Matching records are retained and conflicting records are not automatically replaced. Records from missing contexts are imported into the selected context.",
            "Keep the archive password separately. Kelvin cannot recover a forgotten password. Do not send it together with the file."]
        case .iCloud: return ru ? [
            "В Kelvin ID откройте iCloud. Для синхронизации нужны аккаунт Kelvin, доступный iCloud и подключение к сети. При настройке создайте и сохраните код восстановления или введите существующий код.",
            "Документы из сейфа шифруются перед загрузкой. Используйте те же аккаунты Kelvin и iCloud и тот же код восстановления на другом устройстве. Синхронизация работает при открытом приложении, разблокированном сейфе и выключенном офлайн-режиме.",
            "Проверяйте статус синхронизации. Если возник конфликт, не удаляйте локальные копии. Отключение синхронизации приостанавливает обмен, но не удаляет ранее загруженные данные."] : [
            "Open iCloud in Kelvin ID. Sync requires a Kelvin account, available iCloud and a network connection. Create and save a recovery code during setup or enter an existing code.",
            "Vault documents are encrypted before upload. Use the same Kelvin and iCloud accounts and recovery code on another device. Sync runs while the app is open, the Vault is unlocked and offline mode is off.",
            "Check the sync status. If a conflict occurs, keep your local copies. Pausing synchronization stops further exchange but does not erase previously uploaded data."]
        case .sessions: return ru ? [
            "Откройте Kelvin ID → Устройства. Текущий сеанс отделён от других действующих сеансов. Если сервер не знает модель или время активности, Kelvin показывает, что сведения неизвестны.",
            "Выберите ненужное устройство или используйте режим редактирования. Подтвердите завершение сеанса. Чтобы отозвать все остальные сеансы, используйте соответствующую красную кнопку в карточке текущего устройства.",
            "Отзыв токена прекращает облачный доступ. Он не стирает сохранённые на другом устройстве локальные данные. Локальный профиль не имеет удалённых сеансов."] : [
            "Open Kelvin ID → Devices. The current session is separate from other active sessions. If the server does not know a model or activity time, Kelvin shows that the information is unknown.",
            "Select a device you no longer need or use Edit. Confirm the session termination. To revoke all other sessions, use the red action in the current device card.",
            "Revoking a token ends cloud access. It does not erase local data already stored on another device. A device-only profile has no remote sessions."]
        case .privateChat: return ru ? [
            "Kelvin Pass поддерживает локальные команды сохранения и поиска. Например, запрос «Найди пароль от Google» ищет запись в сейфе. Секретные значения не нужны внешней модели для этого поиска.",
            "Если включено подключение ChatGPT, обычный внешний запрос проходит отдельную проверку перед отправкой. Не включайте конфиденциальные данные в текст, который подтверждаете для передачи.",
            "Раскрывайте секреты только при необходимости. Завершив работу, закройте карточку или заблокируйте устройство."] : [
            "Kelvin Pass supports local save and search commands. For example, Find my Google password searches the Vault. An external model does not need secret values for this search.",
            "If ChatGPT is connected, an ordinary external request goes through a separate review before sending. Do not include confidential information in text you approve for transmission.",
            "Reveal secrets only when needed. Close the card or lock your device when finished."]
        }
    }
}

private struct KelvinEditorialBlogPage: View {
    @State private var russian = KelvinLanguage.code == "ru"
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                KelvinEditorialHero(headline: "Kelvin Blog", detail: russian ? "Руководства по возможностям этой версии и цифровой приватности." : "Guides to this build and digital privacy.")
                KelvinEditorialLanguagePicker(russian: $russian)
                Text(verbatim: russian ? "Руководства" : "Guides").font(.title3.weight(.semibold))
                ForEach(KelvinEditorialArticle.allCases) { article in
                    NavigationLink { KelvinEditorialArticlePage(article: article, russian: russian) } label: {
                        articleRow(article)
                    }.buttonStyle(.plain)
                }
                Text(verbatim: russian ? "Материалы входят в приложение и доступны без сети. Это не лента онлайн-новостей." : "These articles are bundled and available offline. This is not a live news feed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 680).frame(maxWidth: .infinity)
        }.background(KelvinDesign.dashboardBackground.ignoresSafeArea()).kelvinSettingsPage("Blog")
    }
    private func articleRow(_ article: KelvinEditorialArticle) -> some View {
        HStack(alignment: .top, spacing: 14) {
            KelvinSettingsIcon(symbol: article.symbol, color: .gray, size: 42)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: article.category(russian)).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: article.title(russian)).font(.headline).foregroundStyle(.primary)
                Text(verbatim: article.summary(russian)).font(.subheadline).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }.padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .accessibilityElement(children: .combine)
    }
}

private struct KelvinEditorialArticlePage: View {
    let article: KelvinEditorialArticle
    @State var russian: Bool
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                KelvinEditorialHero(headline: article.title(russian), detail: article.summary(russian))
                KelvinEditorialLanguagePicker(russian: $russian)
                ForEach(Array(article.paragraphs(russian).enumerated()), id: \.offset) { entry in
                    Text(verbatim: entry.element).font(.body).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(20).frame(maxWidth: 680).frame(maxWidth: .infinity, alignment: .center)
                .textSelection(.enabled)
        }.background(KelvinDesign.dashboardBackground.ignoresSafeArea()).kelvinSettingsPage("Blog")
    }
}

private struct KelvinEditorialAboutPage: View {
    @State private var russian = KelvinLanguage.code == "ru"
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—" }
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—" }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                KelvinEditorialHero(headline: russian ? "Ваши данные. Ваш контроль." : "Your data. Your control.", detail: russian ? "Kelvin Passwords — защищённое хранилище и персональный интерфейс для работы с данными." : "Kelvin Passwords — a protected Vault and personal interface for your information.")
                KelvinEditorialLanguagePicker(russian: $russian)
                story(russian ? "Миссия" : "Mission", russian ? "Сделать управление паролями, ключами, документами и личными записями простым и понятным, не вынуждая передавать секреты внешнему ИИ." : "Make passwords, keys, documents and private records easier to manage without requiring secrets to be sent to external AI.")
                story(russian ? "Принципы" : "Principles", russian ? "Локальные операции с сейфом, явное управление облачной синхронизацией и отдельное согласие на внешние запросы. Пользователь выбирает, что сохранять, экспортировать и отправлять." : "Local Vault operations, explicit control of cloud synchronization and separate review for external requests. You choose what to save, export and share.")
                story(russian ? "Развитие продукта" : "Product development", russian ? "Kelvin Pass объединяет чат и защищённые записи. Kelvin ID добавляет переносимый кошелёк, управление файлами и сеансами. Подробности доступны в руководствах этой версии." : "Kelvin Pass brings conversation and protected records together. Kelvin ID adds wallet transfer, file management and sessions. See the bundled guides for details.")
                VStack(spacing: 12) {
                    LabeledContent("Version", value: version)
                    Divider()
                    LabeledContent("Build", value: build)
                }.padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 22))
                NavigationLink { KelvinEditorialBlogPage() } label: { KelvinSettingsRow(title: "Blog", symbol: "newspaper", color: .gray) }
                NavigationLink { KelvinLegalPage(document: .privacy) } label: { KelvinSettingsRow(title: "Privacy Policy", symbol: "hand.raised", color: .gray) }
            }.padding(20).frame(maxWidth: 680).frame(maxWidth: .infinity)
        }.background(KelvinDesign.dashboardBackground.ignoresSafeArea()).kelvinSettingsPage("About Kelvin")
    }
    private func story(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).font(.title3.weight(.semibold))
            Text(verbatim: body).font(.body).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct KelvinLegalHistoryPage: View {
    let accountID: String
    @State private var russian = KelvinLanguage.code == "ru"
    private var receipt: [String: String]? {
        UserDefaults.standard.dictionary(forKey: "kelvin.legal.acceptance." + accountID) as? [String: String]
    }
    var body: some View {
        List {
            Section {
                KelvinEditorialLanguagePicker(russian: $russian)
                Text(verbatim: russian ? "В приложении доступна текущая редакция и проект следующей. Даты вступления в силу не подтверждены." : "The current bundled revision and a proposed revision are available. Effective dates have not been confirmed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                NavigationLink { KelvinLegalPage(document: .privacy, russian: russian) } label: { revisionLabel(.privacy, revision: .bundled) }
                NavigationLink { KelvinLegalPage(document: .terms, russian: russian) } label: { revisionLabel(.terms, revision: .bundled) }
            } header: { Text(verbatim: russian ? "Текущая редакция в приложении" : "Current bundled revision") }
            Section {
                NavigationLink { KelvinLegalPage(document: .privacy, revision: .proposed, russian: russian) } label: { revisionLabel(.privacy, revision: .proposed) }
                NavigationLink { KelvinLegalPage(document: .terms, revision: .proposed, russian: russian) } label: { revisionLabel(.terms, revision: .proposed) }
            } header: { Text(verbatim: russian ? "Проект следующей редакции" : "Proposed next revision") }
            footer: { Text(verbatim: russian ? "Проект не вступил в силу и не изменяет ранее принятое согласие." : "The proposal is not in effect and does not change prior acceptance.") }
            Section {
                if let receipt, let privacy = receipt["privacyVersion"], let terms = receipt["termsVersion"] {
                    LabeledContent("Privacy Policy", value: privacy)
                    LabeledContent("Terms of Use", value: terms)
                    if let raw = receipt["acceptedAt"], let date = ISO8601DateFormatter().date(from: raw) {
                        LabeledContent { KelvinLocalizedDate(date: date) } label: { Text(verbatim: russian ? "Дата согласия" : "Acceptance date") }
                    }
                } else {
                    Text(verbatim: russian ? "На этом устройстве нет записи о согласии." : "No acceptance receipt on this device.").foregroundStyle(.secondary)
                }
            } header: { Text(verbatim: russian ? "Ваше согласие на этом устройстве" : "Your acceptance on this device") }
        }.kelvinSettingsList().kelvinSettingsPage("Legal history").privacySensitive()
    }
    private func revisionLabel(_ document: KelvinLegalDocument, revision: KelvinLegalRevision) -> some View {
        HStack(spacing: 12) {
            KelvinSettingsIcon(symbol: document.symbol, color: .gray, size: 30)
            Text(LocalizedStringKey(document.title))
            Spacer(minLength: 8)
            Text(verbatim: revision.version).font(.subheadline).foregroundStyle(.secondary)
        }.frame(minHeight: 44)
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
                    NavigationLink(value: KelvinIDRoute.context(context.id)) {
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
                        if personal { NavigationLink(value: KelvinIDRoute.contexts) { KelvinSettingsRow(title: "Contexts", symbol: "square.stack.fill", color: .purple) } }
                    }
                }
            } else { Section { Text("No context available yet.").foregroundStyle(.secondary); NavigationLink(value: KelvinIDRoute.contexts) { KelvinSettingsRow(title: "Contexts", symbol: "square.stack.fill", color: .purple) } } }
        }.kelvinSettingsList().navigationTitle(personal ? Text("Memory") : Text(context?.name ?? KelvinLanguage.text("Context")))
        .navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
        .task(id: state.memoryRevision.uuidString + (context?.id.uuidString ?? "")) { await reload() }
        .onChange(of: useMemory) { _, _ in state.scheduleCloudSync() }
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

// MARK: - Kelvin ID / devices (Telegram-style grouped native rows)
private struct KelvinAccountSessionRow: Decodable, Identifiable {
    let id: String, method: String, issued_at: Int
    let expires: Int?
    let device_key: String?
    let current: Bool
    let device_model: String?
    let platform: String?
    let app_version: String?
    let last_seen_at: Int?
    var symbol: String {
        let value = (device_model ?? "") + " " + (platform ?? "")
        if value.localizedCaseInsensitiveContains("iPad") { return "ipad" }
        if value.localizedCaseInsensitiveContains("Mac") { return "laptopcomputer" }
        if value.localizedCaseInsensitiveContains("Windows") || value.localizedCaseInsensitiveContains("Web") { return "desktopcomputer" }
        if value.localizedCaseInsensitiveContains("iPhone") || value.localizedCaseInsensitiveContains("iOS") || value.localizedCaseInsensitiveContains("Android") { return "iphone" }
        return "desktopcomputer.and.arrow.down"
    }
    var iconColor: Color { (platform ?? "").localizedCaseInsensitiveContains("Android") ? .green : .blue }
}
private struct KelvinAccountSessionsResponse: Decodable { let sessions: [KelvinAccountSessionRow] }
@MainActor private struct KelvinAccountSessionsPage: View {
    let token: String?
    @Environment(\.scenePhase) private var phase
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rows: [KelvinAccountSessionRow] = []
    @State private var loading = false
    @State private var loaded = false
    @State private var editing = false
    @State private var notice = ""
    @State private var selected: KelvinAccountSessionRow?
    @State private var confirmation = false
    @State private var allConfirmation = false
    private var otherRows: [KelvinAccountSessionRow] { rows.filter { !$0.current } }
    private var current: KelvinAccountSessionRow? { rows.first { $0.current } }
    var body: some View {
        List {
            currentSection
            if token != nil { otherSection }
            if loading || !notice.isEmpty { statusSection }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(30)
        .scrollIndicators(.hidden)
        .kelvinSettingsPage("Devices")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if token != nil {
                    Button(LocalizedStringKey(editing ? "Done" : "Edit")) { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { editing.toggle() } }
                        .disabled(loading || otherRows.isEmpty)
                }
            }
        }
        .refreshable { await refresh() }
        .task { await refresh() }
        .onChange(of: phase) { _, next in if next == .active { Task { await refresh() } } }
        .confirmationDialog("End this session?", isPresented: $confirmation, titleVisibility: .visible) {
            Button("Sign out session", role: .destructive) { if let row = selected { Task { await revoke(row.id) } } }
            Button("Cancel", role: .cancel) { selected = nil }
        }
        .confirmationDialog("Terminate other sessions?", isPresented: $allConfirmation, titleVisibility: .visible) {
            Button("Terminate other sessions", role: .destructive) { Task { await revoke(nil) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Sign out on all devices except this one.") }
        .privacySensitive()
    }
    private var currentSection: some View {
        Section {
            deviceRow(current, thisDevice: true)
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            if token != nil {
                Button(role: .destructive) { allConfirmation = true } label: {
                    HStack(spacing: 13) {
                        Image(systemName: "hand.raised").font(.system(size: 24)).frame(width: 32)
                        Text("Terminate other sessions").font(.body)
                    }.foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                }.disabled(loading || !loaded || otherRows.isEmpty)
            }
        } header: { Text("This device") }
        footer: { Text(LocalizedStringKey(token == nil ? "A local profile has no remote sessions." : "Sign out on all devices except this one.")) }
    }
    private var otherSection: some View {
        Section {
            if loaded && otherRows.isEmpty { Text("No other active sessions").foregroundStyle(.secondary) }
            ForEach(otherRows) { row in
                HStack(spacing: 10) {
                    if editing {
                        Button(role: .destructive) { choose(row) } label: { Image(systemName: "minus.circle.fill").font(.title2).foregroundStyle(.red) }
                            .buttonStyle(.borderless).accessibilityLabel("Sign out session")
                    }
                    Button { choose(row) } label: { deviceRow(row, thisDevice: false) }.buttonStyle(.plain)
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { Button("Sign out session", role: .destructive) { choose(row) } }
                .disabled(loading)
            }
        } header: { Text("Active sessions") }
        footer: { Text("Revoking a session ends its Kelvin Cloud access, not copies already stored on the device.") }
    }
    private var statusSection: some View {
        Section {
            if loading { HStack { ProgressView(); Text("Checking…") } }
            if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary); Button("Refresh") { Task { await refresh() } }.disabled(loading) }
        }
    }
    private func deviceRow(_ row: KelvinAccountSessionRow?, thisDevice: Bool) -> some View {
        let model = thisDevice ? KelvinDeviceMetadata.model() : (row?.device_model ?? KelvinLanguage.text("Unknown device"))
        let platform = thisDevice ? KelvinDeviceMetadata.platform() : (row?.platform ?? "")
        let version = thisDevice ? KelvinDeviceMetadata.version : (row?.app_version ?? "")
        let detail = ["Kelvin Passwords", platform, version].filter { !$0.isEmpty }.joined(separator: " · ")
        let localSymbol = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let symbol = thisDevice ? localSymbol : (row?.symbol ?? "iphone")
        let color: Color = thisDevice ? .blue : (row?.iconColor ?? .blue)
        return HStack(alignment: .center, spacing: 13) {
            KelvinSettingsIcon(symbol: symbol, color: color, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: model).font(.body.weight(.semibold)).foregroundStyle(.primary)
                Text(verbatim: detail).font(.subheadline).foregroundStyle(.primary)
                if thisDevice && current != nil && loaded && notice.isEmpty {
                    Text("This session").font(.subheadline).foregroundStyle(.secondary)
                } else if thisDevice && token == nil {
                    Text("Stored on this device").font(.subheadline).foregroundStyle(.secondary)
                } else if let seen = row?.last_seen_at, seen > 0 {
                    Text(verbatim: activity(seen)).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("Last activity unknown").font(.subheadline).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxWidth: .infinity, minHeight: 60, alignment: .leading).contentShape(Rectangle())
    }
    private func activity(_ seconds: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        if Date().timeIntervalSince(date) >= 7 * 24 * 60 * 60 {
            return KelvinLanguage.displayDate(date, locale: locale)
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale; formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }
    private func choose(_ row: KelvinAccountSessionRow) { guard !loading, !row.current else { return }; selected = row; confirmation = true }
    private func refresh() async {
        guard let token, !loading else { return }
        loading = true; notice = ""; defer { loading = false }
        do {
            let result: KelvinAccountSessionsResponse = try await KelvinCloudAPI.request("sessions", token: token)
            guard result.sessions.filter({ $0.current }).count == 1 else { throw KelvinError.invalidResponse }
            rows = result.sessions; loaded = true
            if otherRows.isEmpty { editing = false }
        } catch { loaded = false; rows = []; editing = false; selected = nil; notice = KelvinLanguage.text("Unable to load sessions. Retry.") }
    }
    private func revoke(_ id: String?) async {
        guard let token, !loading else { return }
        loading = true; notice = ""
        do {
            try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
            guard phase == .active else { throw KelvinError.denied }
            let result: KelvinCloudAPI.ResultOK
            if let id { result = try await KelvinCloudAPI.post("sessions/revoke", ["id": id], token: token) }
            else { result = try await KelvinCloudAPI.post("sessions/revoke-others", KelvinCloudAPI.Empty(), token: token) }
            guard result.ok else { throw KelvinError.invalidResponse }
            loading = false; selected = nil; editing = false
            await refresh()
        } catch {
            // A lost reply can follow a successful revoke. Do not keep actionable stale sessions.
            loading = false; loaded = false; rows = []; selected = nil; editing = false
            notice = KelvinLanguage.text("Unable to end sessions. Retry.")
        }
    }
}

// Shared document actions use the same authenticated request and viewer as the chat.
@MainActor private struct KelvinPassCenterPage: View {
    @ObservedObject var state: AppState
    @Environment(\.scenePhase) private var phase
    @State private var request: KelvinPrivateDocumentRequest?
    @State private var authorizationJob: Task<Void, Never>?
    @State private var failed = false
    private var unavailable: Bool {
        phase != .active || state.workspace == nil || state.sessionExpired || state.busy || authorizationJob != nil || request != nil
    }
    var body: some View {
        List {
            Section {
                KelvinSettingsHeader(symbol: "lock.doc.fill", color: KelvinDesign.adaptive(0x7948C5, 0xB99AE8), title: "Kelvin Pass", detail: ".kelvinpass · 1.0")
            }
            Section {
                Button { launch(.create(.choose)) } label: { Label("Create Kelvin Pass", systemImage: "doc.badge.plus") }
                Button { launch(.open(query: "")) } label: { Label("Open document", systemImage: "folder") }
            }.disabled(unavailable)
            Section {
                NavigationLink { KelvinWalletTransferPage(state: state, mode: .export) } label: { Label("Download wallet", systemImage: "arrow.down.to.line") }
                NavigationLink { KelvinWalletTransferPage(state: state, mode: .importFile) } label: { Label("Import wallet", systemImage: "arrow.up.from.line") }
            } footer: { Text("Passwords, keys and private text only. No files or photos.") }
            .disabled(unavailable)
            Section {
                NavigationLink { KelvinTransferHistoryPage(state: state) } label: { Label("Transfer history", systemImage: "clock.arrow.circlepath") }
                Button { launch(.open(query: ""), recovery: true) } label: { Label("Recover document", systemImage: "key.horizontal") }.disabled(unavailable)
            } footer: { Text("Recovery requires the original file and its separately saved key.") }
            Section {
                NavigationLink { KelvinTechnologiesPage() } label: { Label("About format", systemImage: "info.circle") }
            }
            if authorizationJob != nil { Section { ProgressView().frame(maxWidth: .infinity) } }
            if failed { Section { Text("Operation not authorized or unavailable").foregroundStyle(.secondary) } }
        }
        .kelvinSettingsList().kelvinSettingsPage("Kelvin Pass")
        .sheet(item: $request) { value in KelvinPrivateDocumentActionSheet(state: state, request: value) }
        .privacySensitive()

        .onChange(of: phase) { _, value in if value == .background { reset() } }
        .onChange(of: state.workspace) { _, _ in reset() }
        .onChange(of: state.sessionExpired) { _, expired in if expired { reset() } }
        .onChange(of: state.vaultAuthorized) { _, allowed in if !allowed { reset() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in reset() }
        .onDisappear { authorizationJob?.cancel() }
    }
    private func reset() { authorizationJob?.cancel(); request = nil; failed = false }
    private func launch(_ intent: KelvinPrivateDocumentIntent, recovery: Bool = false) {
        guard !unavailable, let workspace = state.workspace else { return }
        failed = false
        authorizationJob = Task { @MainActor in
            defer { authorizationJob = nil }
            do {
                try await state.authorizeVaultAccess()
                try Task.checkCancellation()
                guard phase == .active, !state.busy, state.workspace == workspace,
                      let token = state.kelvinDocumentAuthorizationToken(workspace: workspace) else { throw KelvinError.denied }
                request = .init(workspace: workspace, authorization: token, intent: intent, prefersRecovery: recovery)
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

@MainActor private struct KelvinTransferHistoryPage: View {
    @ObservedObject var state: AppState
    @Environment(\.scenePhase) private var phase
    var body: some View {
        List {
            Section { KelvinSettingsHeader(symbol: "clock.arrow.circlepath", color: .gray, title: "Transfer history", detail: "On this device") }
            if phase == .active && !state.sessionExpired {
                KelvinTransferHistoryRows(events: state.kelvinTransferHistory, showEmpty: true)
            }
            Section { Text("History contains dates and operation types only, not secrets or file names.").font(.footnote).foregroundStyle(.secondary) }
        }.kelvinSettingsList().kelvinSettingsPage("Transfer history")
            .privacySensitive()
            .overlay { if state.sessionExpired { KelvinPrivacyShield(compact: true).transaction { $0.disablesAnimations = true } } }
    }
}

@MainActor private struct KelvinTransferHistoryRows: View {
    let events: [AppState.KelvinTransferEvent]
    var showEmpty = false
    var body: some View {
        if !events.isEmpty || showEmpty {
            Section("Transfer history") {
                if events.isEmpty { Text("No transfers yet").foregroundStyle(.secondary) }
                ForEach(events) { event in
                    HStack {
                        Label(LocalizedStringKey(event.kind.title), systemImage: event.kind.symbol)
                        Spacer()
                        Text(event.date, format: .dateTime.year().month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine)
                }
            }
        }
    }
}

@MainActor private struct KelvinTechnologiesPage: View {
    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    Image("KelvinPassDocumentMark").resizable().scaledToFit().frame(width: 88, height: 104).accessibilityHidden(true)
                    KelvinSettingsHeader(symbol: "lock.doc.fill", color: KelvinDesign.adaptive(0x7948C5, 0xB99AE8), title: "Kelvin Technologies", detail: "Engineered by Kelvin")
                }.frame(maxWidth: .infinity)
            }
            Section("Kelvin Pass Format") {
                LabeledContent("Version", value: "1.0")
                LabeledContent("File extension", value: ".kelvinpass")
                LabeledContent("Encryption", value: "AES-256-GCM")
                Text("Renaming the file does not decrypt its contents.")
                Text("Document data and interface are encrypted together.")
            }
            Section("Kelvin Document UI") {
                Text("Kelvin renders the interface locally after unlocking the document.")
                Text("The document cannot execute arbitrary code.")
            }
            Section("Recovery") {
                Text("Recovery requires the original file and its separately saved key.")
                Text("If both the password and recovery key are lost, Kelvin cannot restore the document.")
                Text("Passwords, keys and private text only. No files or photos.")
            }
        }.kelvinSettingsList().kelvinSettingsPage("Kelvin Technologies")
    }
}

enum KelvinWalletMode: String, Identifiable {
    case export, importFile
    var id: String { rawValue }
}
private extension UTType {
    static var kelvinPass: UTType { UTType(exportedAs: "com.kelvin.ac.pass", conformingTo: .data) }
    static var kelvinInteractivePass: UTType { UTType(exportedAs: "com.kelvin.ac.kelvinpass", conformingTo: .data) }
}
private struct KelvinPassFile: FileDocument {
    static var readableContentTypes: [UTType] { [.kelvinInteractivePass] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents, bytes.count <= VaultDocument.maximumBytes else { throw KelvinError.invalidInput }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
@MainActor struct KelvinWalletTransferPage: View {
    @ObservedObject var state: AppState
    let mode: KelvinWalletMode
    var modal = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var password = ""
    @State private var confirmation = ""
    @State private var data: Data?
    @State private var file: KelvinPassFile?
    @State private var fileName = ""
    @State private var importer = false
    @State private var exporter = false
    @State private var working = false
    @State private var importJob: Task<Void, Never>?
    @State private var importGeneration = UUID()
    @State private var notice = ""
    @State private var recoveryKey = ""
    @State private var recoverySaved = false
    @State private var viewer: VaultDocument?
    private var isInteractiveFile: Bool { data.map { KelvinVaultProjection.claims($0) } ?? false }
    private var exporting: Bool { mode == .export }
    private var ready: Bool {
        !working && importJob == nil && !state.busy && state.workspace != nil && phase == .active && (exporting ? password.count >= 12 && password.utf8.count <= 1024 && password == confirmation && (recoveryKey.isEmpty || recoverySaved) : data != nil && (isInteractiveFile || !password.isEmpty))
    }
    var body: some View {
        List {
            Section { KelvinSettingsHeader(symbol: "lock.doc", color: .gray, title: exporting ? "Download wallet" : "Import wallet", detail: "Kelvin Passwords Wallet") }
            if !exporting { fileSection }
            if exporting || !isInteractiveFile { passwordSection }
            actionSection
            historySection
        }
        .kelvinSettingsList().kelvinSettingsPage(exporting ? "Download wallet" : "Import wallet")
        .toolbar { if modal { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(working) } } }
        .fileImporter(isPresented: $importer, allowedContentTypes: [.kelvinInteractivePass, .kelvinPass, .data]) { result in selectFile(result) }
        .fileExporter(isPresented: $exporter, document: file, contentType: .kelvinInteractivePass, defaultFilename: "Kelvin") { result in
            file = nil
            if case .success = result { state.recordKelvinTransfer(.export); notice = KelvinLanguage.text("Encrypted wallet exported.") }
            else if case .failure = result { notice = KelvinLanguage.text("Wallet export was not completed.") }
        }
        .sheet(item: $viewer) { document in KelvinVaultProtectedPassViewer(state: state, document: document) }
        .onChange(of: phase) { _, value in if value == .background { cancelFileRead(); password = ""; confirmation = ""; recoveryKey = ""; recoverySaved = false } }
        .onDisappear { cancelFileRead(); password = ""; confirmation = ""; recoveryKey = ""; recoverySaved = false; data = nil; if !exporter { file = nil } }
        .privacySensitive()

    }
    private var historySection: some View { KelvinTransferHistoryRows(events: state.kelvinTransferHistory) }
    private var fileSection: some View {
        Section {
            Button { importer = true } label: { Label("Choose Kelvin Pass file", systemImage: "folder") }.disabled(working)
            if importJob != nil { ProgressView() }
            if !fileName.isEmpty { Text(verbatim: fileName).font(.subheadline).foregroundStyle(.secondary) }
        } footer: { Text("Matching records are kept. Records from missing contexts are imported into the selected context.") }
    }
    private var passwordSection: some View {
        Section {
            SecureField("Archive password", text: $password).textContentType(exporting ? .newPassword : .password).textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            if exporting {
                SecureField("Confirm archive password", text: $confirmation).textContentType(.newPassword).privacySensitive()
                if recoveryKey.isEmpty {
                    Button("Generate recovery key") { do { recoveryKey = try KelvinPassSecurityEngine.generateRecoveryKey(); recoverySaved = false } catch { notice = KelvinLanguage.text("Wallet export failed.") } }
                } else {
                    Text(verbatim: recoveryKey).font(.system(.footnote, design: .monospaced)).privacySensitive()
                            Button("Copy") { UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: recoveryKey]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(30)]) }
                    Toggle("I saved the recovery key separately", isOn: $recoverySaved)
                    Button("Remove recovery key", role: .destructive) { recoveryKey = ""; recoverySaved = false }
                }
            }
        } footer: { Text(LocalizedStringKey(exporting ? "Use at least 12 characters. Kelvin cannot recover this password." : "Enter the password used when this file was created.")) }
        .disabled(working)
    }
    private var actionSection: some View {
        Section {
            KelvinPrimaryButton(title: exporting ? "Create encrypted wallet" : (isInteractiveFile ? "Open document" : "Restore protected records")) { Task { await run() } }.disabled(!ready)
            if working { ProgressView().frame(maxWidth: .infinity) }
            if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
        } footer: { Text("Passwords, keys and private text only. No files or photos.") }
    }
    private func cancelFileRead() {
        importGeneration = UUID(); importJob?.cancel(); importJob = nil
    }
    private func selectFile(_ result: Result<URL, Error>) {
        cancelFileRead(); data = nil; fileName = ""; notice = ""
        guard !working else { return }
        let url: URL
        do { url = try result.get() } catch { notice = KelvinLanguage.text("Unable to open Kelvin.pass."); return }
        let generation = importGeneration
        importJob = Task { @MainActor in
            defer { if generation == importGeneration { importJob = nil } }
            do {
                let bytes = try await KelvinBackground.run {
                    let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                    var coordinationError: NSError?
                    var loaded: Result<Data, Error>?
                    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
                        loaded = Result {
                            let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                            guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= VaultDocument.maximumBytes else { throw KelvinError.invalidInput }
                            let bytes = try KelvinBoundedFile.read(source, expected: size, limit: VaultDocument.maximumBytes)
                            if KelvinVaultProjection.claims(bytes) { _ = try KelvinPassEnvelope.decode(bytes) }
                            else { guard KelvinLegacyArchive.recognizes(bytes), bytes.count <= KelvinLegacyArchive.maximumBytes else { throw KelvinError.invalidInput } }
                            try Task.checkCancellation()
                            return bytes
                        }
                    }
                    if let coordinationError { throw coordinationError }
                    guard let loaded else { throw KelvinError.invalidInput }
                    return try loaded.get()
                }
                guard !Task.isCancelled, generation == importGeneration, phase == .active else { return }
                data = bytes; fileName = url.lastPathComponent
            } catch { if !Task.isCancelled, generation == importGeneration { notice = KelvinLanguage.text("Unable to open Kelvin.pass.") } }
        }
    }
    private func run() async {
        guard ready else { return }
        working = true; notice = ""; defer { working = false; password = ""; confirmation = ""; recoveryKey = ""; recoverySaved = false }
        let secret = password
        let recovery = recoveryKey.isEmpty ? nil : recoveryKey
        do {
            if exporting {
                let bytes = try await state.exportWallet(password: secret, recoveryKey: recovery)
                guard phase == .active else { throw KelvinError.denied }
                file = KelvinPassFile(data: bytes); exporter = true
            } else if let bytes = data, isInteractiveFile, let workspace = state.workspace {
                let name = try KelvinVaultProjection.filename((fileName as NSString).deletingPathExtension)
                viewer = try VaultDocument(workspace: workspace, title: name, mediaType: KelvinVaultProjection.mimeType, bytes: bytes)
                data = nil; fileName = ""
            } else if let bytes = data {
                let count = try await state.importWallet(data: bytes, password: secret)
                data = nil; fileName = ""; notice = KelvinLanguage.format("Imported records: %lld.", Int64(count))
            }
        } catch { notice = KelvinLanguage.text(exporting ? "Wallet export failed." : "Import failed. Check the password or conflicting records.") }
    }
}

@MainActor private struct KelvinPrivateFileSyncPage: View {
    @ObservedObject var state: AppState
    @Environment(\.scenePhase) private var phase
    @State private var setup = false
    @State private var creating = false
    @State private var recovery = ""
    @State private var acknowledged = false
    @State private var working = false
    @State private var notice = ""
    var body: some View {
        List {
            Section { KelvinSettingsHeader(symbol: "icloud", color: .cyan, title: "iCloud", detail: "Documents and photos") }
            if state.session.isLocal { Section { Text("Sign in to the same Kelvin account on your devices to sync encrypted files.") } }
            else { settingsSection; categories; statusSection }
        }
        .kelvinSettingsList().kelvinSettingsPage("iCloud")
        .sheet(isPresented: $setup) { NavigationStack { setupPage } }
        .onChange(of: phase) { _, value in if value == .background { recovery = ""; acknowledged = false } }
        .privacySensitive()
    }
    private var settingsSection: some View {
        Section {
            Toggle("iCloud file sync", isOn: Binding(get: { state.privateFileSyncEnabled }, set: { value in
                if value { enableOrResume() } else { state.disablePrivateFileSync() }
            })).disabled(working || state.busy || state.privateFileSyncBusy || state.passOfflineMode)
            if state.privateFileSyncEnabled {
                KelvinPrimaryButton(title: "Sync now") { Task { await state.syncPrivateFiles(interactive: true) } }
                    .disabled(state.busy || state.privateFileSyncBusy || state.passOfflineMode || state.workspace == nil)
            } else { Button("Set up encrypted sync") { enableOrResume() }.disabled(state.passOfflineMode || working || state.busy) }
            if !notice.isEmpty && !setup { Text(notice).font(.footnote).foregroundStyle(.secondary) }
        } footer: { Text("Files are encrypted before upload. Use the same iCloud and Kelvin account on each device. Passwords are not included.") }
    }
    private var categories: some View {
        Section {
            Label("Documents", systemImage: "doc.text")
            Label("Photos", systemImage: "photo")
            Label("Archives", systemImage: "doc.zipper")
            Label("Other files", systemImage: "folder")
        } footer: { Text("Only Vault files in your available contexts are included. Deleted files stop appearing on other devices after sync; encrypted old cloud assets may remain.") }
    }
    private var statusSection: some View {
        Section {
            if state.privateFileSyncBusy { HStack { ProgressView(); Text("Syncing encrypted files…") } }
            LabeledContent { Text(LocalizedStringKey(state.privateFileSyncStatus)) } label: { Text("Status") }
            if let date = state.privateFileSyncLast { LabeledContent { KelvinLocalizedDate(date: date) } label: { Text("Last synchronization") } }
            if let count = state.privateFileSyncCount { LabeledContent("Files", value: String(count)) }
        } footer: { Text("Automatic sync runs while Kelvin is open, the Vault is unlocked and offline mode is off.") }
    }
    private var setupPage: some View {
        List {
            Section {
                Button("Create recovery code") { creating = true; recovery = KelvinVaultCrypto.recoveryCode(); acknowledged = false; notice = "" }.disabled(working)
                Button("Use existing recovery code") { creating = false; recovery = ""; acknowledged = false; notice = "" }.disabled(working)
            }
            Section {
                if creating {
                    Text(verbatim: recovery).font(.body.monospaced()).textSelection(.enabled).privacySensitive()
                    Toggle("I saved this recovery code", isOn: $acknowledged)
                } else { SecureField("Recovery code", text: $recovery).textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive() }
                KelvinPrimaryButton(title: "Enable encrypted sync") { Task { await configure() } }.disabled(working || state.busy || recovery.isEmpty || (creating && !acknowledged))
                if working { ProgressView() }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            } footer: { Text("Keep this code somewhere safe. It is separate from your wallet export password and is required on a new device.") }
        }
        .kelvinSettingsList().kelvinSettingsPage("iCloud")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { setup = false; recovery = "" }.disabled(working) } }
        .onDisappear { recovery = ""; creating = false; acknowledged = false }
        .privacySensitive()
    }
    private func enableOrResume() {
        guard !working, !state.busy else { return }
        if state.privateFileSyncHasKey {
            working = true; notice = ""
            Task {
                defer { working = false }
                do { try await state.resumePrivateFileSync(); await state.syncPrivateFiles(interactive: true) }
                catch { notice = KelvinLanguage.text("Unable to enable encrypted sync. Check iCloud and your recovery code.") }
            }
        } else { setup = true }
    }
    private func configure() async {
        working = true; notice = ""; defer { working = false }
        do {
            try await state.configurePrivateFileSync(code: recovery, create: creating)
            recovery = ""; setup = false
            await state.syncPrivateFiles(interactive: true)
        } catch { notice = KelvinLanguage.text("Unable to enable encrypted sync. Check iCloud and your recovery code.") }
    }
}
