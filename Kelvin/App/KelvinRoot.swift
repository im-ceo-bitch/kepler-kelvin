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
    private enum Page: Hashable { case chat, activity, vault, you }
    @StateObject private var state: AppState
    @ObservedObject var identity: KelvinIdentity
    @Environment(\.scenePhase) private var scenePhase
    @Binding var incomingDocument: KelvinExternalPass?
    init(session: KelvinSession, identity: KelvinIdentity, incomingDocument: Binding<KelvinExternalPass?>) {
        _state = StateObject(wrappedValue: KelvinQuickRuntime.shared.state(for: session)); self.identity = identity
        _incomingDocument = incomingDocument
    }
    @State private var page: Page = .chat
    // Only a route identifier crosses tabs. Text stays inside the protected Activity tree.
    @State private var draftRoute: KelvinActivityDraftRoute?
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
    @AppStorage("kelvin.ui.accent") private var accent = KelvinDesign.defaultAccent
    @AppStorage("kelvin.ui.appearance") private var appearance = "System"
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    private var drawerConfig: OverlayConfiguration {
        var config = OverlayConfiguration.kelvinReference
        config.edgeWidth = 24
        config.edgeSwipeEnabled = visibleRoots.contains(page) && !focused && !keyboard && !systemKeyboard && !launch && (!passNavigationBlocked || state.readingDuringReply) && quickMode == nil && draftRoute == nil
        config.hapticsEnabled = true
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
                    navigationBlocked: { passNavigationBlocked = $0 },
                    newTaskDraft: beginDraft
                )
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        menuButton
                    }
                },
                page: .chat
            )
        }
        .toolbar(keyboard || systemKeyboard || focused ? .hidden : .visible, for: .tabBar)
        .tabItem { Label("Kelvin", systemImage: "message.fill") }
        .tag(Page.chat)
    }

    private func beginDraft() {
        guard page == .chat, scenePhase == .active, !passNavigationBlocked,
              state.vaultAuthorized, !state.sessionExpired, !state.retired,
              let workspace = state.workspace, state.store != nil, incomingDocument == nil else { return }
        focused = false
        draftRoute = KelvinActivityDraftRoute(workspace: workspace, epoch: state.vaultAuthorizationEpoch)
        page = .activity
    }

    private var activityTab: some View {
        NavigationStack {
            rootChrome(
                KelvinActivityHome(state: state, active: page == .activity, route: $draftRoute)
                    .navigationTitle("Activity")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { menuButton } }
                    .privacySensitive(),
                page: .activity
            )
        }
        .tabItem { Label("Activity", systemImage: "waveform.path.ecg") }
        .tag(Page.activity)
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

    private var selectedTab: Binding<Page> {
        Binding(get: { page }, set: { requested in
            guard requested != page else { return }
            // Leaving a protected composer tears down its working state.
            guard draftRoute == nil, page != .chat || !passNavigationBlocked else {
                if draftRoute == nil { state.status = KelvinLanguage.text("Finish or close the current entry first.") }
                return
            }
            KelvinHaptics.selection()
            page = requested
        })
    }

    private var tabs: some View {
        TabView(selection: selectedTab) {
            chatTab
            activityTab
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
                await Task.yield()
                guard !Task.isCancelled, page == .you else { return }
                identityMountReady = true; return
            }
            guard page == .vault, !vaultMountReady else { return }
            // First mount only. Returning tabs retain navigation identity;
            // rootActive still hides protected content and tears down local tasks.
            // A quick switch away never installs the protected tree.
            await Task.yield()
            guard !Task.isCancelled, page == .vault else { return }
            vaultMountReady = true
        }
        .onChange(of: state.workspace) { _, _ in draftRoute = nil; resetVaultSearch() }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in draftRoute = nil }
        .onChange(of: state.vaultAuthorized) { _, allowed in
            if !allowed { draftRoute = nil; resetVaultSearch() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { draftRoute = nil; resetVaultSearch() }
        }
    }

    private var drawerMenu: some View {
        KelvinConversationMenu(state: state, searchPresented: $sidebarSearch, chatSelected: page == .chat,
            navigationBlocked: passNavigationBlocked,
            onDismiss: { menu = false },
            onOpen: { page = .chat; menu = false },
            onHome: { page = .chat; menu = false },
            onActivity: { page = .activity; menu = false },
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
                guard pendingMenuOpen else { return }
                pendingMenuOpen = false
                guard scenePhase == .active, incomingDocument == nil, !focused,
                      quickMode == nil, (!passNavigationBlocked || state.readingDuringReply), draftRoute == nil else { return }
                menu = true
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
                .transition(reducedMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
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
            .allowsHitTesting(!launch)
            .accessibilityHidden(launch)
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
        guard !Task.isCancelled else { return }
        withAnimation(KelvinMotion.feedback(reducedMotion)) { launch = false }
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
            KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear()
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
        KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear()
    }

    private var protectedSurface: some View {
        lifecycleSurface
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in protectedDataAvailable() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in protectedDataUnavailable() }
            .onChange(of: state.sessionExpired) { _, expired in
                if expired && identity.session == state.session && !identity.working { identity.expired() }
            }
            .onDisappear {
                state.suspendScheduledSync(clearBaseline: true)
                KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear()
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
        guard !passNavigationBlocked, draftRoute == nil, quickMode == nil, !state.sessionExpired else {
            state.status = KelvinLanguage.text("Finish or close the current entry first."); return
        }
        openQuickAccess(mode)
    }
    private func openQuickAccess(_ mode: KelvinQuickMode) {
        guard !launch, !passNavigationBlocked, draftRoute == nil, state.workspace != nil, incomingDocument == nil, quickMode == nil, !state.sessionExpired else { return }
        focused = false; menu = false; pendingMenuOpen = false; sidebarSearch = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if mode == .chat { page = .chat; state.jumpToPassLatest(); return }
        withAnimation(KelvinMotion.presentation(reducedMotion)) { quickMode = mode }
    }
    private func dismissQuickAccess() {
        guard quickMode != nil else { return }
        withAnimation(KelvinMotion.dismissal(reducedMotion)) { quickMode = nil }
    }
    private var menuButton: some View {
        // System toolbar provides the glass surround; do not nest another glass circle.
        Button {
            guard !pendingMenuOpen, !menu, draftRoute == nil, !passNavigationBlocked || state.readingDuringReply else { return }
            KelvinHaptics.selection()
            focused = false
            if systemKeyboard || keyboard {
                pendingMenuOpen = true
                let resigned = UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                // A detached or hardware keyboard may have no responder and no didHide.
                if !resigned { pendingMenuOpen = false; menu = true }
            } else { menu = true }
        } label: {
            Image(systemName: "line.3.horizontal").font(.system(size: 22, weight: .medium))
        }.accessibilityLabel("Menu")
            .accessibilityIdentifier("kelvin.sidebar.open")
            .disabled((passNavigationBlocked && !state.readingDuringReply) || draftRoute != nil)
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
    let onActivity: () -> Void
    let onVault: () -> Void
    let onAccount: () -> Void
    @State private var query = ""
    @State private var results: [PassTopic] = []
    @State private var limit = ConversationPolicy.pageSize
    @State private var searching = false
    private var unlocked: Bool { state.vaultAuthorized && !state.sessionExpired && phase == .active && UIApplication.shared.isProtectedDataAvailable }
    private var blocked: Bool { (state.busy || navigationBlocked) && !state.readingDuringReply }
    private var filtering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var matches: [PassTopic] { filtering ? results : state.passConversations }
    private struct SearchKey: Equatable { let query: String; let revision: UUID; let enabled: Bool }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            KelvinWordmark(width: 112).padding(.horizontal, 22).padding(.vertical, 20)
            HStack(spacing: 8) {
                KelvinGlassSearch(prompt: KelvinLanguage.text("Search discussions", locale: locale), text: $query, autoFocus: searchPresented, onBeginEditing: { searchPresented = true })
                    .accessibilityIdentifier("kelvin.sidebar.search")
                if searchPresented {
                    Button { KelvinHaptics.selection(); searchPresented = false; query = "" } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.buttonStyle(.plain)
                        .accessibilityLabel("Cancel").accessibilityIdentifier("kelvin.sidebar.cancelSearch")
                }
            }.padding(.horizontal, 18).disabled(!unlocked)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if !filtering {
                        OverlaySidebarRow("Kelvin", systemImage: "message", style: .primary) { state.jumpToPassLatest(); onHome() }.disabled(blocked)
                        OverlaySidebarRow("Activity", systemImage: "waveform.path.ecg", style: .primary, action: onActivity).disabled(navigationBlocked)
                        OverlaySidebarRow("Vault", systemImage: "lock.shield", style: .primary, action: onVault).disabled(navigationBlocked)
                        OverlaySidebarRow("Kelvin ID", systemImage: "person.crop.circle", style: .primary, action: onAccount).disabled(navigationBlocked)
                    }
                    if unlocked {
                        Text("Discussions").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 18).padding(.bottom, 4)
                        ForEach(Array(matches.prefix(limit))) { topic in
                            Button {
                                Task { if await state.openPassChat(topic.id) { KelvinHaptics.selection(); onOpen() } }
                            } label: {
                                HStack(spacing: 10) {
                                    Text(topic.title == "Previous discussions" ? KelvinLanguage.text("Previous discussions", locale: locale) : topic.title).font(.body).lineLimit(2).foregroundStyle(.primary)
                                    Spacer(minLength: 4)
                                    Image(systemName: "arrow.turn.down.right").font(.caption).foregroundStyle(.tertiary)
                                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 8).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(blocked)
                            .accessibilityIdentifier("kelvin.topic." + topic.id.uuidString)
                        }
                        if matches.isEmpty && !searching { Text(filtering ? "No matching records." : "No discussions yet").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12) }
                        if matches.count > limit { Button("Load older discussions") { limit += ConversationPolicy.pageSize }.font(.footnote).frame(minHeight: 44) }
                        if searching { ProgressView().frame(maxWidth: .infinity).padding(10) }
                    } else {
                        Button("Unlock Vault") { Task { try? await state.authorizeVaultAccess() } }.buttonStyle(.bordered).disabled(blocked)
                    }
                }.padding(.horizontal, 20).padding(.vertical, 12)
            }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
            Divider()
            Button(action: onAccount) {
                Label("Kelvin ID", systemImage: "person.crop.circle").frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            }.buttonStyle(.plain).padding(.horizontal, 24).disabled(navigationBlocked)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
        .task(id: SearchKey(query: query, revision: state.passHistoryRevision, enabled: unlocked)) {
            let requested = query
            guard unlocked, filtering else { results = []; searching = false; return }
            searching = true
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            let found = await state.findPassChats(requested)
            guard !Task.isCancelled, unlocked, query == requested else { return }
            results = found; searching = false
        }
        .onChange(of: query) { _, _ in limit = ConversationPolicy.pageSize; results = []; searching = filtering }
        .accessibilityAction(.escape) {
            if searchPresented { searchPresented = false; query = "" } else { onDismiss() }
        }
        .onChange(of: unlocked) { _, allowed in if !allowed { query = ""; results = []; searchPresented = false } }
        .onChange(of: state.workspace) { _, _ in query = ""; results = []; limit = ConversationPolicy.pageSize }
        .onChange(of: searchPresented) { _, visible in if !visible { query = ""; results = [] } }
    }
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
    func cachedDocument(_ text: String) -> MarkdownDocumentModel? {
        lock.lock(); defer { lock.unlock() }; return cache.object(forKey: text as NSString)?.document
    }
    func revision() -> UUID { lock.lock(); defer { lock.unlock() }; return generation }
    func document(_ text: String, expected: UUID? = nil) -> MarkdownDocumentModel {
        let key = text as NSString
        lock.lock(); let epoch = expected ?? generation; let existing = generation == epoch ? cache.object(forKey: key) : nil; lock.unlock()
        if let existing { return existing.document }
        let doc = MarkdownDocumentModel(source: text)
        lock.lock(); if generation == epoch, text.utf8.count <= 256 * 1024 { cache.setObject(Entry(doc), forKey: key, cost: max(1, text.utf8.count * 4)) }; lock.unlock()
        return doc
    }
    func warm(_ texts: [String]) async {
        let epoch = revision()
        let task = Task.detached(priority: .userInitiated) { [self] in
            var budget = 240 * 1024
            for text in texts.prefix(40) {
                guard !Task.isCancelled, revision() == epoch else { break }
                let bytes = text.utf8.count
                guard bytes <= budget else { continue }
                budget -= bytes; _ = document(text, expected: epoch)
            }
        }
        await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
    }
}
// One appearance and one content renderer for streamed and committed answers.
struct KelvinAnswerRender: View {
    let document: MarkdownDocumentModel
    var interactive = true
    var checklistState: [String: Bool] = [:]
    var onChecklist: ((String, Bool) -> Void)? = nil
    var onCopyCode: (@MainActor (String) async -> Bool)? = nil
    @AppStorage("kelvin.ui.accent") private var accent = KelvinDesign.defaultAccent
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale
    private func safeImageURL(_ image: MarkdownImage) -> URL? {
        guard image.source.utf8.count <= 2048, let url = URL(string: image.source),
              url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return url
    }
    // Never automatically contact a URL suggested by a model: this is a
    // private Vault. Local file previews use authenticated record IDs separately.
    private func imageContent(_ image: MarkdownImage) -> AnyView {
        AnyView(Button {
            if interactive, let url = safeImageURL(image) { openURL(url) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "photo").font(.title2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(image.alt.isEmpty ? KelvinLanguage.text("Photo") : image.alt).lineLimit(3)
                    if let host = safeImageURL(image)?.host { Text(host).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 4)
                if safeImageURL(image) != nil { Image(systemName: "arrow.up.right").font(.caption) }
            }.padding(12).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).disabled(!interactive || safeImageURL(image) == nil).privacySensitive())
    }
    var body: some View {
        KelvinRichResponseView(document: document, theme: theme, imageContent: imageContent,
            interactive: interactive, checklistState: checklistState,
            onChecklist: interactive ? onChecklist : nil, allowsLocalChecklistEdits: false, copyCode: interactive ? onCopyCode : nil) { action in
            guard interactive else { return }
            switch action {
            case .openLink(let url):
                if ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil, url.user == nil, url.password == nil { openURL(url) }
            case .image(let image): if let url = safeImageURL(image) { openURL(url) }
            default: break
            }
        }.privacySensitive()
    }
    private var theme: KelvinRichResponseTheme {
        var t = KelvinRichResponseTheme()
        t.localize = { KelvinLanguage.text($0, locale: locale) }
        t.foreground = KelvinDesign.foreground; t.link = KelvinDesign.accent(accent)
        t.codeBackground = KelvinDesign.surface; t.rule = KelvinDesign.line
        return t
    }
}

struct KelvinAnswer: View {
    let text: String
    var interactive = true
    var checklistState: [String: Bool] = [:]
    var onChecklist: ((String, Bool) -> Void)? = nil
    var onCopyCode: (@MainActor (String) async -> Bool)? = nil
    @State private var parsed: MarkdownDocumentModel?
    var body: some View {
        Group {
            if let document = (parsed?.source == text ? parsed : nil) ?? KelvinMarkdownCache.shared.cachedDocument(text) {
                KelvinAnswerRender(document: document, interactive: interactive, checklistState: checklistState, onChecklist: onChecklist, onCopyCode: onCopyCode)
            } else {
                // Reserve the rough text height without flashing raw syntax.
                Text(verbatim: text).font(.body).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                    .hidden().accessibilityHidden(true).overlay(alignment: .topLeading) { ProgressView().controlSize(.small).padding(.top, 4) }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.task(id: text) {
            let source = text
            if let hit = KelvinMarkdownCache.shared.cachedDocument(source) { parsed = hit; return }
            let epoch = KelvinMarkdownCache.shared.revision()
            let worker = Task.detached(priority: .userInitiated) { KelvinMarkdownCache.shared.document(source, expected: epoch) }
            let document = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            if !Task.isCancelled { var transaction = Transaction(); transaction.disablesAnimations = true; withTransaction(transaction) { parsed = document } }
        }.privacySensitive()
    }
}

// Only the trailing live row observes streaming state. At most one parse is
// running; newer snapshots replace pending work instead of queueing per token.
@MainActor final class KelvinLiveReply: ObservableObject {
    @Published private(set) var document: MarkdownDocumentModel?
    @Published private(set) var phase = "Thinking…"
    private var token = UUID()
    private var latest = ""
    private var presented = ""
    private var worker: Task<Void, Never>?
    func begin(_ id: UUID) { reset(); token = id }
    func reset() {
        worker?.cancel()
        worker = nil
        token = UUID()
        latest = ""
        presented = ""
        if document != nil { document = nil }
        if phase != "Thinking…" { phase = "Thinking…" }
    }
    func context(_ id: UUID) { if token == id && latest.isEmpty { phase = "Restoring context…" } }
    func receive(_ event: PassResponseEvent, id: UUID) {
        guard token == id else { return }
        switch event {
        case .text(let snapshot):
            guard !snapshot.isEmpty, snapshot != latest else { return }
            latest = snapshot; schedule(id)
        case .thinking: if latest.isEmpty && phase != "Thinking…" { phase = "Thinking…" }
        case .webSearch: if latest.isEmpty && phase != "Searching the web…" { phase = "Searching the web…" }
        case .completed: break
        }
    }
    private func schedule(_ id: UUID) {
        guard worker == nil else { return }
        worker = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.token == id { self.worker = nil } }
            while self.token == id, !Task.isCancelled, self.presented != self.latest {
                let snapshot = self.latest
                let previous = self.document?.source
                let parsed: MarkdownDocumentModel?
                do {
                    parsed = try await KelvinBackground.run {
                        let visible = KelvinMarkdownStream.visibleSource(snapshot)
                        try Task.checkCancellation()
                        guard visible != previous else { return nil }
                        return MarkdownDocumentModel(source: visible)
                    }
                } catch { return }
                guard !Task.isCancelled, self.token == id else { return }
                self.presented = snapshot
                if let parsed {
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { self.document = parsed }
                }
                // Transport already coalesces deltas. Coalesce only if the parser
                // is falling behind. Never sleep after the last visible snapshot.
                if self.presented != self.latest { await Task.yield() }
            }
        }
    }
}
@MainActor struct KelvinLiveReplyRow: View {
    @ObservedObject var live: KelvinLiveReply
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let document = live.document, !document.blocks.isEmpty {
                KelvinAnswerRender(document: document, interactive: false)
                    .allowsHitTesting(false)
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(LocalizedStringKey(live.phase)).foregroundStyle(.secondary) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("kelvin.liveReply")
    }
}
@MainActor final class KelvinAnswerSpeech: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    private lazy var synthesizer: AVSpeechSynthesizer = {
        let value = AVSpeechSynthesizer()
        value.delegate = self
        return value
    }()
    @Published private(set) var speaking: UUID?
    private var utterance: AVSpeechUtterance?
    func stop() {
        guard utterance != nil else { return }
        utterance = nil; speaking = nil; synthesizer.stopSpeaking(at: .immediate)
    }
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
                let revision = KelvinMarkdownCache.shared.revision()
                let plain = try await KelvinBackground.run { KelvinMarkdownCache.shared.document(raw, expected: revision).plainText }
                try Task.checkCancellation()
                let text = try await state.answerTextForExport(message, plainText: plain)
                try Task.checkCancellation()
                switch operation {
                case .copy: UIPasteboard.general.setItems([[UTType.plainText.identifier: text]], options: [.localOnly: true]); copied = true; KelvinHaptics.soft()
                case .speech: if !speech.play(text, id: message.id, language: locale.identifier) { state.status = KelvinLanguage.text("Read-aloud voice unavailable for this language.", locale: locale) }
                case .share: share = SharePayload(text: text)
                }
            } catch is CancellationError {} catch { state.status = KelvinLanguage.text("Protected content cannot be exported.") }
        }
    }
    private func icon(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 16, weight: .medium)).frame(width: 44, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(Text(label))
    }
    private var controls: some View {
        HStack(spacing: 0) {
            icon(copied ? "checkmark" : "doc.on.doc", copied ? "Copied" : "Copy message") { export(.copy) }
            icon(message.feedback == 1 ? "hand.thumbsup.fill" : "hand.thumbsup", "Good answer") { Task { await state.setAnswerState(message.id, feedback: message.feedback == 1 ? 0 : 1) } }.disabled(state.busy)
                .accessibilityAddTraits(message.feedback == 1 ? .isSelected : [])
            icon(message.feedback == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown", "Bad answer") { Task { await state.setAnswerState(message.id, feedback: message.feedback == -1 ? 0 : -1) } }.disabled(state.busy)
                .accessibilityAddTraits(message.feedback == -1 ? .isSelected : [])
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
            } label: { Image(systemName: "ellipsis").font(.system(size: 16, weight: .medium)).frame(width: 44, height: 44) }.accessibilityLabel("More actions")
        }.fixedSize(horizontal: true, vertical: false)
    }
    @ViewBuilder private var sourceButton: some View {
        if !(message.answerSources ?? []).isEmpty {
            Button { sources = true } label: {
                Label("Sources", systemImage: "globe").font(.caption.weight(.medium)).frame(minHeight: 44)
            }.buttonStyle(.plain)
        }
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { controls; sourceButton }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 0) { controls; sourceButton }
                .fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal) { HStack(spacing: 4) { controls; sourceButton } }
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
            .onChange(of: state.vaultAuthorizationEpoch) { _, _ in
                actionJob?.cancel(); share = nil; sources = false; copied = false; speech.stop()
            }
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
            KelvinAnswer(text: message.text, interactive: state.vaultAuthorized && !state.retired && !state.sessionExpired,
                         checklistState: message.checklistState ?? [:], onChecklist: state.busy ? nil : { key, checked in
                Task { await state.setAnswerState(message.id, checklistKey: key, checked: checked) }
            }, onCopyCode: { code in
                do {
                    let safe = try await state.answerTextForExport(message, plainText: code)
                    try Task.checkCancellation()
                    UIPasteboard.general.setItems([[UTType.plainText.identifier: safe]], options: [.localOnly: true])
                    KelvinHaptics.soft()
                    return true
                } catch is CancellationError { return false }
                catch {
                    if !Task.isCancelled { state.status = KelvinLanguage.text("Protected content cannot be exported.") }
                    return false
                }
            })
            KelvinAnswerActions(state: state, message: message, speech: speech, branch: branch, retry: retry)
        }
    }
}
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
                    rootLink("iCloud", "icloud", .gray, route: .iCloud)
                    rootDivider
                    rootLink("Kelvin Pass", "lock.doc", Color.accentColor, value: ".kelvinpass", route: .transfer)
                    rootDivider
                    rootLink("Devices", "iphone.and.arrow.forward", .gray, route: .devices)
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
                    rootLink("Kelvin Technologies", "square.stack.3d.up", Color.accentColor, route: .technologies)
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
            Label("Kelvin Intelligence", systemImage: "fingerprint").font(.headline).foregroundStyle(Color.accentColor)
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
                link("Connections", "link", .accentColor, value: account.connected ? "ChatGPT" : nil, route: .connections)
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
                KelvinSettingsRow(title: "Contexts", symbol: "square.stack.fill", color: .accentColor)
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
                    ScrollView { KelvinDirectSIWCCard(enabled: state.canManageProvider, select: { _ in }, autoSelect: false).padding(16) }.kelvinSettingsPage("ChatGPT")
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
                NavigationLink(value: KelvinIDRoute.connections) { KelvinSettingsRow(title: "Connections", symbol: "link", color: .accentColor) }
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
            } header: { Text(verbatim: russian ? "Проект следующей редакции" : "Proposed next revision") } footer: { Text(verbatim: russian ? "Проект не вступил в силу и не изменяет ранее принятое согласие." : "The proposal is not in effect and does not change prior acceptance.") }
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
                        if personal { NavigationLink(value: KelvinIDRoute.contexts) { KelvinSettingsRow(title: "Contexts", symbol: "square.stack.fill", color: .accentColor) } }
                    }
                }
            } else { Section { Text("No context available yet.").foregroundStyle(.secondary); NavigationLink(value: KelvinIDRoute.contexts) { KelvinSettingsRow(title: "Contexts", symbol: "square.stack.fill", color: .accentColor) } } }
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
        } header: { Text(LocalizedStringKey(personal ? "What Kelvin knows about you" : "Saved knowledge")) } footer: { Text("This overview updates from saved memory. It does not include unsaved conversations or Vault secrets.") }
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
    @AppStorage("kelvin.ui.accent") private var accent = KelvinDesign.defaultAccent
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
                                Circle().fill(KelvinDesign.accentFill(option.0)).frame(width: 38, height: 38)
                                    .overlay { if accent == option.0 { Image(systemName: "checkmark").foregroundStyle(KelvinDesign.accentLabel(option.0)) } }
                                Text(LocalizedStringKey(option.0)).font(.caption2).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.center)
                            }.frame(maxWidth: .infinity, minHeight: 60)
                        }.buttonStyle(.plain).accessibilityAddTraits(accent == option.0 ? .isSelected : [])
                    }
                }.padding(.vertical, 8)
            }
            Section("Preview") {
                HStack { Text("Message Kelvin").foregroundStyle(.secondary); Spacer(); Image(systemName: "arrow.up").font(.headline).foregroundStyle(KelvinDesign.accentLabel(accent)).frame(width: 34, height: 34).background(KelvinDesign.accentFill(accent), in: Circle()) }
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
            HStack { Spacer(); RoundedRectangle(cornerRadius: 6).fill(KelvinDesign.accentFill(accent)).frame(width: 30, height: 14) }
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
                    Button(LocalizedStringKey(editing ? "Done" : "Edit")) { withAnimation(KelvinMotion.selection(reduceMotion)) { editing.toggle() } }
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
        } header: { Text("This device") } footer: { Text(LocalizedStringKey(token == nil ? "A local profile has no remote sessions." : "Sign out on all devices except this one.")) }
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
        } header: { Text("Active sessions") } footer: { Text("Revoking a session ends its Kelvin Cloud access, not copies already stored on the device.") }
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
        let detail = ["Kelvin", platform, version].filter { !$0.isEmpty }.joined(separator: " · ")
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
                KelvinSettingsHeader(symbol: "lock.doc.fill", color: Color.accentColor, title: "Kelvin Pass", detail: ".kelvinpass · 1.0")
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
                    KelvinSettingsHeader(symbol: "lock.doc.fill", color: Color.accentColor, title: "Kelvin Technologies", detail: "Engineered by Kelvin")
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
