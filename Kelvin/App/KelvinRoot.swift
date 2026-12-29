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
    @State private var resumeJob: Task<Void, Never>?
    @State private var resumeTicket: UUID?
    @StateObject private var passSession = KelvinPassSession()
    @ObservedObject var identity: KelvinIdentity
    @Environment(\.scenePhase) private var scenePhase
    @Binding var incomingDocument: KelvinExternalPass?
    init(session: KelvinSession, identity: KelvinIdentity, incomingDocument: Binding<KelvinExternalPass?>) {
        _state = StateObject(wrappedValue: KelvinQuickRuntime.shared.state(for: session)); self.identity = identity
        _incomingDocument = incomingDocument
    }
    @State private var page: Page = .chat
    // Activity is presented over the originating stack. No tabs or search state change.
    @State private var focusReturn = KelvinFocusReturn()
    @AccessibilityFocusState private var menuFocus: Page?
    @State private var activityPresented = false
    @State private var activityPending = false
    // SwiftUI clears a sheet's binding before its dismissal animation has ended.
    @State private var activitySheetOnScreen = false
    private var presentingActivity: Bool { activityPresented || activityPending || draftRoute != nil || activitySheetOnScreen }
    private var availableDocument: Binding<KelvinExternalPass?> {
        // A file arriving from another app must not discard unsaved Quick Access fields.
        if quickMode != nil || menu { return .constant(nil) }
        return presentingActivity ? .constant(nil) : $incomingDocument
    }
    private func activityDidDismiss() {
        activitySheetOnScreen = false
        restorePassFocus(.activity)
        restorePassFocus(.draft)
        receiveQuickAccess()
    }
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
    @State private var systemKeyboard = false
    @State private var launch = true
    @AppStorage("kelvin.ui.accent") private var accent = KelvinDesign.defaultAccent
    @AppStorage("kelvin.ui.appearance") private var appearance = "System"
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    private var drawerConfig: OverlayConfiguration {
        var config = OverlayConfiguration.kelvinReference
        config.edgeWidth = 24
        config.edgeSwipeEnabled = !presentingActivity && visibleRoots.contains(page) && !focused && !systemKeyboard && !launch && (!passNavigationBlocked || state.readingDuringReply) && quickMode == nil && draftRoute == nil
        config.hapticsEnabled = true
        config.closingSwipeEnabled = !systemKeyboard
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
                    state: state, session: passSession,
                    focused: $focused,
                    rootActive: page == .chat,
                    openStorage: { _ in changeSection(.vault) },
                    navigationBlocked: { passNavigationBlocked = $0 },
                    newTaskDraft: beginDraft
                )
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        menuButton.accessibilityFocused($menuFocus, equals: .chat)
                    }
                },
                page: .chat
            )
        }
        .toolbar(systemKeyboard || focused ? .hidden : .visible, for: .tabBar)
        .tabItem { Label("Kelvin Pass", systemImage: "message.fill") }
        .tag(Page.chat)
    }

    private func beginDraft() {
        guard page == .chat, scenePhase == .active, !passNavigationBlocked, !presentingActivity, quickMode == nil,
              state.vaultAuthorized, !state.sessionExpired, !state.retired,
              let workspace = state.workspace, state.store != nil, incomingDocument == nil else { return }
        focusReturn.capture(.draft, focused: focused, workspace: workspace, epoch: state.vaultAuthorizationEpoch)
        revokeVisibleSecret()
        focused = false
        draftRoute = KelvinActivityDraftRoute(workspace: workspace, epoch: state.vaultAuthorizationEpoch)
    }

    private func requestActivity() {
        guard menu, !presentingActivity, !passNavigationBlocked, quickMode == nil,
              incomingDocument == nil, scenePhase == .active, !state.sessionExpired, !state.retired else { return }
        focusReturn.transfer(.drawer, to: .activity)
        activityPending = true
        menu = false
    }

    private func drawerClosed() {
        sidebarSearch = false
        guard activityPending else {
            if !menu && incomingDocument == nil && quickMode == nil && scenePhase == .active {
                restorePassFocus(.drawer)
                if !focused { menuFocus = page }
                receiveQuickAccess()
            } else { focusReturn.cancel() }
            return
        }
        activityPending = false
        guard !menu, scenePhase == .active, !passNavigationBlocked, quickMode == nil,
              incomingDocument == nil, !state.sessionExpired, !state.retired else {
            focusReturn.cancel()
            return
        }
        activityPresented = true
    }

    private func closeActivity() {
        cancelMenuRequest()
        activityPending = false
        activityPresented = false
        draftRoute = nil
    }

    private var vaultPlaceholder: some View {
        Group {
            if state.bootstrapPhase == .idle || state.bootstrapPhase == .opening || state.bootstrapPhase == .restoring {
                KelvinStatePanel(title: state.session.isLocal ? "Preparing Kelvin" : "Restoring Kelvin Cloud…", loading: true)
            } else {
                KelvinStatePanel(title: state.store == nil ? "Unable to open local memory" : "Not synced",
                                 symbol: "exclamationmark.circle", actionTitle: "Retry") {
                    Task { await state.start() }
                }.disabled(state.foregroundBusy)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // Draw the actual title and surface on selection. A fast first mount needs no spinner.
    private var initialSurface: some View {
        KelvinDesign.background.overlay {
            KelvinDelayedIndicator()
        }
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
            initialSurface
        }
    }

    private var vaultTab: some View {
        NavigationStack {
            rootChrome(
                vaultContent
                    .navigationTitle("Vault")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { menuButton.accessibilityFocused($menuFocus, equals: .vault) } }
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
        else { initialSurface }
    }

    private var identityTab: some View {
        NavigationStack {
            rootChrome(
                identityContent
                    .navigationTitle("Kelvin ID")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { menuButton.accessibilityFocused($menuFocus, equals: .you) } },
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
            guard !presentingActivity, page != .chat || !passNavigationBlocked else {
                if draftRoute == nil { state.status = KelvinLanguage.text("Finish or close the current entry first.") }
                return
            }
            revokeVisibleSecret()
            cancelMenuRequest()
            page = requested
            KelvinHaptics.selection()
        })
    }

    private var tabs: some View {
        TabView(selection: selectedTab) {
            chatTab
            vaultTab
            identityTab
        }
        .onChange(of: page) { _, _ in
            focused = false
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
        .onChange(of: state.workspace) { _, _ in closeActivity(); resetVaultSearch() }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in cancelMenuRequest(); draftRoute = nil }
        .onChange(of: state.vaultAuthorized) { _, allowed in
            if !allowed { closeActivity(); resetVaultSearch() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { closeActivity(); resetVaultSearch() }
        }
    }

    private var drawerMenu: some View {
        KelvinConversationMenu(state: state, drawerPresented: $menu, searchPresented: $sidebarSearch, chatSelected: page == .chat,
            navigationBlocked: passNavigationBlocked,
            onDismiss: { menu = false },
            onOpen: { changeSection(.chat) },
            onHome: { changeSection(.chat) },
            onActivity: requestActivity,
            onVault: { changeSection(.vault) },
            onAccount: { changeSection(.you) })
    }

    private var drawerSurface: some View {
        NavigationOverlay(isPresented: $menu, configuration: drawerConfig, onOpening: revokeVisibleSecret, onClosed: drawerClosed) {
            tabs
        } menu: {
            drawerMenu
        } closedControls: { EmptyView() } openControls: { EmptyView() }
    }

    private func changeSection(_ destination: Page) {
        cancelMenuRequest()
        revokeVisibleSecret()
        if page != destination { KelvinHaptics.selection() }
        page = destination
        menu = false
    }
    private func revokeVisibleSecret() {
        guard state.vaultRevealOwner != nil else { return }
        KelvinMotion.conceal { state.revokeVaultReveal() }
    }
    private func cancelMenuRequest() {
        pendingMenuOpen = false
        focusReturn.cancel()
    }
    private func restorePassFocus(_ surface: KelvinFocusReturn.Surface) {
        let safe = page == .chat && visibleRoots.contains(.chat) && !menu && !pendingMenuOpen && !presentingActivity && scenePhase == .active
            && !launch && quickMode == nil && quickRouter.pending == nil && incomingDocument == nil
            && !passNavigationBlocked && state.vaultAuthorized && !state.retired && !state.sessionExpired
            && UIApplication.shared.isProtectedDataAvailable
        if focusReturn.consume(surface, workspace: state.workspace, epoch: state.vaultAuthorizationEpoch, permitted: safe) {
            focused = true
        }
    }
    private func finishKeyboardDismissal() {
        guard pendingMenuOpen else { return }
        pendingMenuOpen = false
        guard scenePhase == .active, incomingDocument == nil, !focused, !menu, !presentingActivity,
              quickMode == nil, (!passNavigationBlocked || state.readingDuringReply),
              !state.sessionExpired, !state.retired, visibleRoots.contains(page) else {
            focusReturn.cancel()
            return
        }
        menu = true
    }
    private var keyboardSurface: some View {
        drawerSurface
            .onChange(of: menu) { _, opened in
                if opened { activityPending = false; menuFocus = nil }
                if !opened && sidebarSearch {
                    sidebarSearch = false
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
            .onChange(of: focused) { _, editing in if editing && pendingMenuOpen { cancelMenuRequest() } }
            // Use the same window-local keyboard geometry as the composer. An
            // interactive willHide is reversible and cannot settle a menu request.
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
                if pendingMenuOpen, note.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool != false {
                    cancelMenuRequest()
                }
            }
            .kelvinDockedKeyboardChanged { docked in
                systemKeyboard = docked
                if !docked { finishKeyboardDismissal() }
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
                .transition(reducedMotion ? .identity :
                    .asymmetric(insertion: .opacity.combined(with: .offset(y: -12)), removal: .identity))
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
            .overlay { if launch { KelvinLaunchMark().transition(reducedMotion ? .identity : .opacity) } }
    }

    private var quickAccessSurface: some View {
        presentationSurface
            .onChange(of: quickMode == nil && !passNavigationBlocked) { _, ready in
                if ready { receiveQuickAccess() }
            }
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
                if present { cancelMenuRequest(); revokeVisibleSecret(); activityPending = false; menu = false }
                else { receiveQuickAccess() }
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
        guard !state.retired, !state.sessionExpired else { return }
        state.resumeScheduledSync()
    }

    // Foreground and protected-data notifications can describe the same unlock.
    // A cancelled task must not clear a newer task's handle on its way out.
    private func scheduleResume() {
        guard resumeJob == nil, !state.retired, !state.sessionExpired else { return }
        let ticket = UUID()
        resumeTicket = ticket
        resumeJob = Task { @MainActor in
            defer {
                if resumeTicket == ticket {
                    resumeJob = nil
                    resumeTicket = nil
                }
            }
            await Task.yield()
            guard resumeTicket == ticket, !Task.isCancelled, !state.retired, !state.sessionExpired else { return }
            await resumeHost()
        }
    }

    private func cancelResume() {
        resumeTicket = nil
        resumeJob?.cancel()
        resumeJob = nil
    }

    private func hostSceneChanged(_ phase: ScenePhase) {
        if phase == ScenePhase.background {
            cancelResume()
            DeviceLogins.forgetIndexReceipt()
            passSession.invalidate()
            pendingMenuOpen = false
            menu = false
            sidebarSearch = false
            state.suspendScheduledSync(clearBaseline: true)
            state.lockVaultAccess()
            KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear()
        } else if phase == ScenePhase.active {
            scheduleResume()
        }
    }

    private var lifecycleSurface: some View {
        quickAccessSurface
            .task { await bootstrapHost() }
            .task { await runPeriodicSync() }
            .onChange(of: scenePhase) { _, phase in hostSceneChanged(phase) }
            .onChange(of: state.vaultAuthorizationEpoch) { _, _ in passSession.invalidate(); state.vaultRecent.reset() }
            .onChange(of: state.workspace) { _, _ in passSession.invalidate() }
            .onChange(of: state.session.account.id) { _, _ in passSession.invalidate() }
            .onChange(of: state.vaultAuthorized && !state.sessionExpired && !state.retired) { _, safe in
                if !safe { passSession.invalidate() }
                if state.retired || state.sessionExpired { cancelResume() }
            }
            .onDisappear { if state.retired || state.sessionExpired { passSession.invalidate() } }
    }

    private func protectedDataAvailable() {
        if scenePhase == ScenePhase.active {
            scheduleResume()
        }
    }

    private func protectedDataUnavailable() {
        passSession.invalidate()
        cancelResume()
        DeviceLogins.forgetIndexReceipt()
        pendingMenuOpen = false
        menu = false
        sidebarSearch = false
        closeActivity()
        resetVaultSearch()
        state.suspendScheduledSync(clearBaseline: true)
        state.lockVaultAccess()
        PassSIWCAccount.shared.suspendNetwork(owner: state.session.account.id)
        KelvinQuickRuntime.shared.invalidate()
        KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear()
    }

    private var protectedSurface: some View {
        lifecycleSurface
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                KelvinMarkdownCache.shared.clear()
                KelvinThumbnailCache.shared.clear()
                state.vaultBrowseSnapshot?.discardSearchWords()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in protectedDataAvailable() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in protectedDataUnavailable() }
            .onChange(of: state.sessionExpired && !identity.working, initial: true) { _, expired in
                if expired && identity.session == state.session { identity.expired() }
            }
            .onDisappear {
                cancelResume()
                state.suspendScheduledSync(clearBaseline: true)
                KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear()
            }
    }

    private var statusPresented: Binding<Bool> {
        Binding(get: { !state.status.isEmpty }, set: { if !$0 { state.status = "" } })
    }

    var body: some View {
        protectedSurface
            .sheet(isPresented: $activityPresented, onDismiss: activityDidDismiss) {
                NavigationStack {
                    KelvinActivityHome(state: state, active: activityPresented)
                        .navigationTitle("Activity")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { activityPresented = false }
                                    .accessibilityIdentifier("kelvin.activity.close")
                            }
                        }
                }.privacySensitive().onAppear { activitySheetOnScreen = true }
            }
            .sheet(item: $draftRoute, onDismiss: activityDidDismiss) { request in
                KelvinNewTaskSheet(state: state, request: request)
                    .onAppear { activitySheetOnScreen = true }
            }
            .fullScreenCover(item: availableDocument) { incoming in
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
        guard !presentingActivity, scenePhase == .active, !launch, state.workspace != nil,
              incomingDocument == nil, quickRouter.pending != nil, !state.retired else { return }
        // Leave one request with the owner until a safe hand-off. consume
        // verifies its account and expiry, including after an interrupted sheet.
        guard !passNavigationBlocked, draftRoute == nil, quickMode == nil, !state.sessionExpired else { return }
        if menu { cancelMenuRequest(); menu = false; return }
        guard let mode = quickRouter.consume(account: state.session.account.id) else { return }
        openQuickAccess(mode)
    }
    private func openQuickAccess(_ mode: KelvinQuickMode) {
        guard !launch, !passNavigationBlocked, !presentingActivity, state.workspace != nil, incomingDocument == nil, quickMode == nil, !state.sessionExpired else { return }
        cancelMenuRequest(); revokeVisibleSecret()
        focused = false; menu = false; sidebarSearch = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if mode == .chat { page = .chat; state.jumpToPassLatest(); return }
        withAnimation(KelvinMotion.presentation(reducedMotion)) { quickMode = mode }
    }
    private func dismissQuickAccess() {
        guard quickMode != nil else { return }
        // Removing an authenticated screen must not retain its last frame.
        KelvinMotion.conceal { quickMode = nil }
    }
    private var menuButton: some View {
        // System toolbar provides the glass surround; do not nest another glass circle.
        Button {
            guard !menu, !presentingActivity, !passNavigationBlocked || state.readingDuringReply,
                  scenePhase == .active, incomingDocument == nil, quickMode == nil else { return }
            if pendingMenuOpen { cancelMenuRequest(); return }
            revokeVisibleSecret()
            focusReturn.capture(.drawer, focused: page == .chat && focused, workspace: state.workspace, epoch: state.vaultAuthorizationEpoch)
            focused = false
            if systemKeyboard {
                pendingMenuOpen = true
                let resigned = UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                // A detached or hardware keyboard may have no responder and no didHide.
                if !resigned { finishKeyboardDismissal() }
            } else { menu = true }
        } label: {
            Image(systemName: "line.3.horizontal").font(.system(size: 22, weight: .medium))
        }.accessibilityLabel("Menu")
            .accessibilityIdentifier("kelvin.sidebar.open")
            .disabled((passNavigationBlocked && !state.readingDuringReply) || presentingActivity)
    }
}

private struct KelvinDelayedIndicator: View {
    @State private var waiting = false
    var body: some View {
        Color.clear.overlay {
            if waiting { ProgressView("Preparing Kelvin") }
        }
        .task {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            if !Task.isCancelled { waiting = true }
        }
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
    @Binding var drawerPresented: Bool
    @Binding var searchPresented: Bool
    let chatSelected: Bool
    let navigationBlocked: Bool
    let onDismiss: () -> Void
    let onOpen: () -> Void
    let onHome: () -> Void
    let onActivity: () -> Void
    let onVault: () -> Void
    let onAccount: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                    Button { searchPresented = false; query = "" } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.buttonStyle(KelvinPressStyle())
                        .transition(KelvinMotion.indicator(reduceMotion))
                        .accessibilityLabel("Cancel").accessibilityIdentifier("kelvin.sidebar.cancelSearch")
                }
            }.padding(.horizontal, 18).disabled(!unlocked)
                .animation(KelvinMotion.search(reduceMotion), value: searchPresented)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    OverlaySidebarRow("Kelvin Pass", systemImage: "message", style: .secondary) { state.jumpToPassLatest(); onHome() }.disabled(blocked)
                    OverlaySidebarRow("Activity", systemImage: "waveform.path.ecg", action: onActivity)
                        .accessibilityIdentifier("kelvin.sidebar.activity")
                        .disabled(navigationBlocked)
                    OverlaySidebarRow("Vault", systemImage: "lock.shield", action: onVault).disabled(navigationBlocked)
                    if unlocked {
                        Text("Discussions").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 18).padding(.bottom, 4)
                        ForEach(Array(matches.prefix(limit))) { topic in
                            Button {
                                // Validate the session, then change the anchor and
                                // drawer selection in the same main-actor turn.
                                guard !blocked, unlocked, drawerPresented, state.openPassChat(topic.id) else { return }
                                onOpen()
                            } label: {
                                HStack(spacing: 10) {
                                    Text(topic.title == "Previous discussions" ? KelvinLanguage.text("Previous discussions", locale: locale) : topic.title).font(.body).lineLimit(2).foregroundStyle(.primary)
                                    Spacer(minLength: 4)
                                    Image(systemName: "arrow.turn.down.right").font(.caption).foregroundStyle(.tertiary)
                                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 8).contentShape(Rectangle())
                            }.buttonStyle(KelvinPressStyle(scales: false)).disabled(blocked)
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
            }.buttonStyle(KelvinPressStyle(scales: false)).padding(.horizontal, 24).accessibilityIdentifier("kelvin.sidebar.id").disabled(navigationBlocked)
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
        let key = text as NSString
        lock.lock(); let hit = cache.object(forKey: key)?.document; lock.unlock()
        // String equivalence is not byte identity. A decomposed code literal
        // must round-trip exactly even when the rendered glyphs look identical.
        guard let hit, hit.source.utf8.elementsEqual(text.utf8) else { return nil }
        return hit
    }
    func revision() -> UUID { lock.lock(); defer { lock.unlock() }; return generation }
    func document(_ text: String, expected: UUID? = nil) -> MarkdownDocumentModel {
        let key = text as NSString
        lock.lock(); let epoch = expected ?? generation; let existing = generation == epoch ? cache.object(forKey: key) : nil; lock.unlock()
        if let existing, existing.document.source.utf8.elementsEqual(text.utf8) { return existing.document }
        let doc = MarkdownDocumentModel(source: text)
        lock.lock(); if !Task.isCancelled, generation == epoch, text.utf8.count <= 256 * 1024 { cache.setObject(Entry(doc), forKey: key, cost: max(1, text.utf8.count * 4)) }; lock.unlock()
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
        let destination = safeImageURL(image)
        return AnyView(Button {
            if interactive, let destination { openURL(destination) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "photo").font(.title2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(image.alt.isEmpty ? KelvinLanguage.text("Photo") : image.alt).lineLimit(3)
                    if let host = destination?.host { Text(host).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 4)
                if destination != nil { Image(systemName: "arrow.up.right").font(.caption).accessibilityHidden(true) }
            }.padding(12).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).disabled(!interactive || destination == nil).privacySensitive())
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

private struct KelvinParsingIndicator: View {
    @State private var delayed = false
    var body: some View {
        Color.clear.overlay(alignment: .topLeading) {
            if delayed { ProgressView().controlSize(.small).padding(.top, 4) }
        }.task {
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            if !Task.isCancelled { delayed = true }
        }
    }
}

/// A change in literal UTF-8 must restart the parser, including NFC/NFD
/// changes that compare equal under Swift String's canonical equivalence.
private struct KelvinAnswerSource: Equatable {
    let text: String
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text.utf8.elementsEqual(rhs.text.utf8)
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
            if let document = (parsed?.source.utf8.elementsEqual(text.utf8) == true ? parsed : nil) ?? KelvinMarkdownCache.shared.cachedDocument(text) {
                KelvinAnswerRender(document: document, interactive: interactive, checklistState: checklistState, onChecklist: onChecklist, onCopyCode: onCopyCode)
            } else {
                // Reserve the rough text height without flashing raw syntax.
                Text(verbatim: text).font(.body).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                    .hidden().accessibilityHidden(true).overlay { KelvinParsingIndicator() }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.task(id: KelvinAnswerSource(text: text)) {
            let source = text
            if parsed?.source.utf8.elementsEqual(source.utf8) == true { return }
            if let hit = KelvinMarkdownCache.shared.cachedDocument(source) { parsed = hit; return }
            let epoch = KelvinMarkdownCache.shared.revision()
            let worker = Task.detached(priority: .userInitiated) { KelvinMarkdownCache.shared.document(source, expected: epoch) }
            let document = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            if !Task.isCancelled { var transaction = Transaction(); transaction.disablesAnimations = true; withTransaction(transaction) { parsed = document } }
        }.privacySensitive()
    }
}

// Events arrive on the provider's serial delegate queue. Only one wake-up is
// needed for a burst of cumulative snapshots, including the final delivery.
// The mutex protects the hand-off, never Markdown parsing or a UI callback.
private final class KelvinReplyInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: PassResponseEvent?
    private var started = false
    private var closed = false

    func offer(_ event: PassResponseEvent) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return false }
        switch event {
        case .completed:
            // The provider emits its last approved .text before .completed.
            // Closing input must leave that already scheduled text intact.
            closed = true
            return false
        case .text(let snapshot):
            guard !snapshot.isEmpty else { return false }
            started = true
        case .thinking, .webSearch:
            guard !started else { return false }
        }
        let needsDelivery = pending == nil
        pending = event
        return needsDelivery
    }

    func drain() -> PassResponseEvent? {
        lock.lock(); defer { lock.unlock() }
        defer { pending = nil }
        return pending
    }

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        closed = true
        pending = nil
    }
}

// Only the trailing live row observes streaming state. The inbox, the pending
// snapshot and the single parser are scoped to exactly one presentation.
@MainActor final class KelvinLiveReply: ObservableObject {
    @Published private(set) var document: MarkdownDocumentModel?
    @Published private(set) var phase = "Thinking…"
    private var token = UUID()
    private var inbox = KelvinReplyInbox()
    private var latest = ""
    private var worker: Task<Void, Never>?

    func begin(_ id: UUID) {
        reset()
        token = id
        inbox = KelvinReplyInbox()
    }
    func reset() {
        inbox.invalidate()
        worker?.cancel()
        worker = nil
        token = UUID()
        latest = ""
        if document != nil { document = nil }
        if phase != "Thinking…" { phase = "Thinking…" }
    }
    func context(_ id: UUID) {
        if token == id && latest.isEmpty && phase != "Restoring context…" { phase = "Restoring context…" }
    }

    func receiver(for id: UUID) -> @Sendable (PassResponseEvent) -> Void {
        guard token == id else { return { _ in } }
        let session = inbox
        return { [weak self, session] event in
            guard session.offer(event) else { return }
            Task { @MainActor [weak self, session] in
                guard let self, self.inbox === session, let event = session.drain() else { return }
                self.receive(event, id: id)
            }
        }
    }
    func receive(_ event: PassResponseEvent, id: UUID) {
        guard token == id else { return }
        switch event {
        case .text(let snapshot):
            guard !snapshot.isEmpty, !snapshot.utf8.elementsEqual(latest.utf8) else { return }
            latest = snapshot
            schedule(id)
        case .thinking: if latest.isEmpty && phase != "Thinking…" { phase = "Thinking…" }
        case .webSearch: if latest.isEmpty && phase != "Searching the web…" { phase = "Searching the web…" }
        case .completed: break
        }
    }

    private func schedule(_ id: UUID) {
        guard worker == nil else { return }
        let session = inbox
        worker = Task { @MainActor [weak self, session] in
            guard let self else { return }
            defer { if self.token == id && self.inbox === session { self.worker = nil } }
            while self.token == id, self.inbox === session, !Task.isCancelled {
                let snapshot = self.latest
                let previous = self.document?.source
                let parsed: MarkdownDocumentModel?
                do {
                    parsed = try await KelvinBackground.run {
                        let visible = KelvinMarkdownStream.visibleSource(snapshot)
                        try Task.checkCancellation()
                        if let previous, visible.utf8.count == previous.utf8.count {
                            guard visible != previous || !visible.utf8.elementsEqual(previous.utf8) else { return nil }
                        }
                        // Only the storage path warms the shared cache. Never
                        // cache intermediate fragments of an uncommitted reply.
                        if let ready = KelvinMarkdownCache.shared.cachedDocument(visible) { return ready }
                        return MarkdownDocumentModel(source: visible)
                    }
                } catch { return }
                guard !Task.isCancelled, self.token == id, self.inbox === session else { return }
                let current = self.latest.utf8.elementsEqual(snapshot.utf8)
                // A later authoritative response may replace, rather than
                // extend, the last delta. Do not publish a superseded variant.
                if let parsed, current || self.latest.utf8.starts(with: snapshot.utf8) {
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { self.document = parsed }
                }
                if current { break }
                await Task.yield()
            }
        }
    }
}
@MainActor struct KelvinLiveReplyRow: View {
    @ObservedObject var live: KelvinLiveReply
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let document = live.document, !document.blocks.isEmpty {
                // Preserve horizontal panning in wide code and tables. The
                // renderer disables actions and text selection until commit.
                KelvinAnswerRender(document: document, interactive: false)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(LocalizedStringKey(live.phase)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }.accessibilityElement(children: .combine)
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
@MainActor private enum KelvinSelectionCopy {
    static func perform(_ selection: String, message: Message, state: AppState) async -> Bool {
        guard state.vaultAuthorized, !state.retired, !state.sessionExpired,
              UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable,
              !Task.isCancelled else { return false }
        let authorization = state.vaultAuthorizationEpoch
        let scope = state.workspace
        do {
            // Validate the original response AND the selected range on every
            // invocation, including copies from the continuous selection sheet.
            let safe = try await state.answerTextForExport(message, plainText: selection)
            try Task.checkCancellation()
            guard state.vaultAuthorized, state.workspace == scope, state.vaultAuthorizationEpoch == authorization,
                  !state.retired, !state.sessionExpired, UIApplication.shared.applicationState == .active,
                  UIApplication.shared.isProtectedDataAvailable else { return false }
            let board = UIPasteboard.general
            let before = board.changeCount
            board.setItems([[UTType.plainText.identifier: safe]], options: [.localOnly: true])
            guard board.changeCount != before else { return false }
            KelvinHaptics.soft()
            return true
        } catch is CancellationError { return false }
        catch {
            if !Task.isCancelled, state.workspace == scope, state.vaultAuthorizationEpoch == authorization {
                state.status = KelvinLanguage.text("Protected content cannot be exported.")
            }
            return false
        }
    }
}

@MainActor struct KelvinAnswerActions: View {
    @ObservedObject var state: AppState
    let message: Message
    @ObservedObject var speech: KelvinAnswerSpeech
    var branch: (() -> Void)? = nil
    var retry: ((Bool) -> Void)? = nil
    @State private var copied = false
    @State private var copySequence: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var share: SharePayload?
    @State private var sources = false
    @State private var actionJob: Task<Void, Never>?
    @State private var actionToken = UUID()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale
    @Environment(\.kelvinRegionalLocale) private var regionalLocale
    private struct SharePayload: Identifiable {
        let id = UUID()
        let text: String
        let selection: Bool
    }
    private enum Export { case copy, speech, share, select }
    private var authorized: Bool {
        state.vaultAuthorized && !state.retired && !state.sessionExpired && state.workspace != nil
    }
    private func cancelAction() {
        actionToken = UUID()
        actionJob?.cancel()
        actionJob = nil
    }
    private func invalidateActions() {
        cancelAction()
        share = nil; sources = false; copySequence = nil; copied = false; speech.stop()
    }
    private func export(_ operation: Export) {
        if operation == .speech && speech.speaking == message.id { speech.stop(); return }
        guard actionJob == nil, authorized, scenePhase == .active else { return }
        let token = UUID(), epoch = state.vaultAuthorizationEpoch, workspace = state.workspace
        actionToken = token
        actionJob = Task { @MainActor in
            defer { if actionToken == token { actionJob = nil } }
            do {
                let raw = message.text
                let revision = KelvinMarkdownCache.shared.revision()
                let savedChecks = message.checklistState ?? [:]
                let plain = try await KelvinBackground.run {
                    KelvinMarkdownCache.shared.document(raw, expected: revision).exportText(checklistState: savedChecks)
                }
                try Task.checkCancellation()
                let text = try await state.answerTextForExport(message, plainText: plain)
                try Task.checkCancellation()
                guard actionToken == token, authorized, state.vaultAuthorizationEpoch == epoch,
                      state.workspace == workspace, UIApplication.shared.applicationState == .active,
                      UIApplication.shared.isProtectedDataAvailable else { return }
                switch operation {
                case .copy:
                    let pasteboard = UIPasteboard.general
                    let before = pasteboard.changeCount
                    pasteboard.setItems([[UTType.plainText.identifier: text]], options: [.localOnly: true])
                    guard pasteboard.changeCount != before else { return }
                    copied = true
                    copySequence = UUID()
                    KelvinHaptics.soft()
                case .speech: if !speech.play(text, id: message.id, language: locale.identifier) { state.status = KelvinLanguage.text("Read-aloud voice unavailable for this language.", locale: locale) }
                case .share, .select: share = SharePayload(text: text, selection: operation == .select)
                }
            } catch is CancellationError {} catch {
                if actionToken == token && !Task.isCancelled && authorized && state.vaultAuthorizationEpoch == epoch {
                    state.status = KelvinLanguage.text("Protected content cannot be exported.")
                }
            }
        }
    }
    private func icon(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .contentTransition(reduced ? .identity : .opacity)
                .animation(KelvinMotion.feedback(reduced), value: symbol)
                .frame(width: KelvinDesign.target, height: KelvinDesign.target).contentShape(Rectangle())
        }.buttonStyle(KelvinPressStyle()).accessibilityLabel(Text(label))
    }
    private var controls: some View {
        HStack(spacing: 0) {
            icon(copied ? "checkmark" : "doc.on.doc", copied ? "Copied" : "Copy message") { export(.copy) }
                .disabled(actionJob != nil)
            icon(message.feedback == 1 ? "hand.thumbsup.fill" : "hand.thumbsup", "Good answer") { Task { await state.setAnswerState(message.id, feedback: message.feedback == 1 ? 0 : 1) } }.disabled(state.busy)
                .accessibilityAddTraits(message.feedback == 1 ? .isSelected : [])
            icon(message.feedback == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown", "Bad answer") { Task { await state.setAnswerState(message.id, feedback: message.feedback == -1 ? 0 : -1) } }.disabled(state.busy)
                .accessibilityAddTraits(message.feedback == -1 ? .isSelected : [])
            icon(speech.speaking == message.id ? "stop.fill" : "speaker.wave.2", speech.speaking == message.id ? "Stop" : "Read aloud") { export(.speech) }
                .disabled(actionJob != nil && speech.speaking != message.id)
            icon("square.and.arrow.up", "Share message") { export(.share) }
                .disabled(actionJob != nil)
            Menu {
                Button { export(.select) } label: { Label("Select", systemImage: "text.cursor") }
                    .disabled(actionJob != nil)
                    .accessibilityIdentifier("kelvin.answer.select")
                Section { Text(KelvinLanguage.displayDate(message.date, includingTime: true, locale: regionalLocale)) }
                if let branch { Button { branch() } label: { Label("Branch in new chat", systemImage: "arrow.triangle.branch") }.disabled(state.busy) }
                if let retry {
                    Section {
                        Button { retry(false) } label: { Label("Regenerate answer", systemImage: "arrow.clockwise") }.disabled(state.busy)
                        Button { retry(true) } label: { Label("Search the web", systemImage: "globe") }.disabled(state.busy)
                    } header: { Text(message.responseModel ?? KelvinLanguage.text("Model not reported")) }
                } else if let model = message.responseModel {
                    Text(verbatim: model)
                }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.medium))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .frame(width: KelvinDesign.target, height: KelvinDesign.target)
                    .contentShape(Rectangle())
            }
                .accessibilityLabel("More actions")
                .accessibilityIdentifier("kelvin.answer.more")
        }.fixedSize(horizontal: true, vertical: false)
    }
    @ViewBuilder private var sourceButton: some View {
        if !(message.answerSources ?? []).isEmpty {
            Button { sources = true } label: {
                Label("Sources", systemImage: "globe").font(.caption.weight(.medium)).frame(minHeight: 44)
            }.buttonStyle(.plain)
        }
    }
    @ViewBuilder private func exportSheet(_ payload: SharePayload) -> some View {
        if authorized && payload.selection {
            // A single TextKit surface allows a range to span headings, lists,
            // code and paragraphs. Only the checked plain text enters this sheet.
            NavigationStack {
                ScrollView {
                    KelvinAnswerRender(document: MarkdownDocumentModel(source: payload.text,
                        blocks: [.paragraph([.text(payload.text)])]), onCopyCode: { selection in
                            await KelvinSelectionCopy.perform(selection, message: message, state: state)
                        })
                        .padding(.horizontal, KelvinDesign.pageInset)
                        .padding(.vertical, 12)
                }
                .navigationTitle("Select")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { share = nil }.accessibilityIdentifier("kelvin.answer.selection.done")
                    }
                }
            }
            .privacySensitive().opacity(scenePhase == .active ? 1 : 0)
            .accessibilityHidden(scenePhase != .active)
        } else if authorized {
            KelvinChatShareSheet(text: payload.text)
        }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { controls; sourceButton }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 0) { controls; sourceButton }
                .fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal) { HStack(spacing: 4) { controls; sourceButton } }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }.foregroundStyle(.secondary)
    }
    var body: some View {
        toolbar
            .disabled(!authorized)
            .sheet(item: $share) { payload in exportSheet(payload) }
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
                    .privacySensitive().opacity(authorized && scenePhase == .active ? 1 : 0)
                    .accessibilityHidden(!authorized || scenePhase != .active)
            }
            .task(id: copySequence) {
                guard let sequence = copySequence, copied else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled, copySequence == sequence { copied = false }
            }
            .onChange(of: locale.identifier) { _, _ in cancelAction(); speech.stop() }
            .onChange(of: state.vaultAuthorizationEpoch) { _, _ in invalidateActions() }
            .onChange(of: state.workspace) { _, _ in invalidateActions() }
            .onChange(of: message.id) { _, _ in invalidateActions() }
            .onChange(of: authorized) { _, allowed in if !allowed { invalidateActions() } }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { invalidateActions() }
                else if phase != .active { cancelAction() }
            }
            .onDisappear { cancelAction() }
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
                await KelvinSelectionCopy.perform(code, message: message, state: state)
            })
            KelvinAnswerActions(state: state, message: message, speech: speech, branch: branch, retry: retry)
        }
    }
}
// Value-only settings routes. Memory and Contexts share this router to avoid
// recursive destination construction and unbounded generic view expansion.
private enum KelvinIDRoute: Hashable {
    case profile, iCloud, transfer, devices, privacy, appearance, language, more
    case technologies, about, blog, privacyPolicy, terms, legalHistory, mail
    case cloud, memory, contexts, chatGPT, connections, notifications, help, encryptedVault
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
    @State private var managingAutoFill = false
    @AppStorage(KelvinLanguage.preferenceKey) private var language = KelvinLanguage.system
    @AppStorage("kelvin.context.memory") private var useMemory = false
    @AppStorage("kelvin.context.suggestions") private var suggestMemory = false
    @AppStorage("kelvin.context.relatedHistory") private var useRelatedHistory = false
    @Environment(\.locale) private var locale
    private var contextTitle: String? { state.workspaces.first { $0.id == state.workspace }?.name }
    private var providerStatus: String {
        let status = account.status()
        let label = account.connected ? (account.inferenceTested && status.verified ? "Connected" : "Account saved") : "Not connected"
        return KelvinLanguage.text(label, locale: locale)
    }
    private func link(_ title: String, _ symbol: String, value: String? = nil, route: KelvinIDRoute) -> some View {
        NavigationLink(value: route) { KelvinSettingsRow(title: title, symbol: symbol, value: value) }
            .listRowInsets(KelvinDesign.Layout.rowInsets)
            .accessibilityIdentifier(route == .mail ? "kelvin.connectedMail.entry" : "kelvin.id." + title)
    }
    private var profileLink: some View {
        NavigationLink(value: KelvinIDRoute.profile) {
            HStack(spacing: KelvinDesign.Layout.rowGap) {
                KelvinSettingsIcon(symbol: "person.crop.circle", color: .primary, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text("My profile").font(.headline)
                    if let email = state.session.account.email, !email.isEmpty {
                        Text(verbatim: email).font(KelvinDesign.TypeScale.detail).foregroundStyle(KelvinDesign.secondaryLabel)
                    } else if state.session.isLocal {
                        Text("Local profile").font(KelvinDesign.TypeScale.detail).foregroundStyle(KelvinDesign.secondaryLabel)
                    }
                }.lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }.padding(.vertical, 12).accessibilityElement(children: .combine)
        }
        .listRowInsets(KelvinDesign.Layout.rowInsets)
        .accessibilityIdentifier("kelvin.id.My profile")
        .privacySensitive()
    }
    var body: some View {
        List {
            Section {
                profileLink
                link("Wallet", "wallet.pass", route: .transfer)
            }
            Section("Kelvin Intelligence") {
                link("ChatGPT", "sparkles", value: providerStatus, route: .chatGPT)
                link("Connected Mail", "envelope", route: .mail)
                link("Memory", "brain", route: .memory)
                link("Contexts", "square.stack", value: contextTitle, route: .contexts)
            }
            Section {
                link("Privacy", "lock.shield", route: .privacy)
                link("Devices", "iphone.and.arrow.forward", route: .devices)
                link("iCloud", "icloud", route: .iCloud)
                if !state.session.isLocal { link("Kelvin Cloud", "lock.icloud", route: .cloud) }
            }
            Section {
                link("Appearance", "circle.lefthalf.filled", route: .appearance)
                link("Language", "globe", route: .language)
                link("More settings", "slider.horizontal.3", route: .more)
            }
        }
        .kelvinSettingsList()
        .privacySensitive()
        .navigationDestination(for: KelvinIDRoute.self) { route in
            destination(for: route)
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
        case .memory: return AnyView(KelvinPersonalContextSelection(state: state).id(state.vaultAuthorizationEpoch))
        case .contexts: return AnyView(KelvinContextsPage(state: state))
        case .chatGPT: return AnyView(chatGPTPage)
        case .connections: return AnyView(connectionPage)
        case .notifications: return AnyView(KelvinNotificationsPage())
        case .help: return AnyView(helpPage)
        case .encryptedVault: return AnyView(KelvinVaultCloudSettings(state: state).toolbar(.hidden, for: .tabBar))
        case .context(let id):
            return AnyView(KelvinMemoryPage(state: state, context: state.workspaces.first { $0.id == id }, personal: false).id(state.vaultAuthorizationEpoch))
        }
    }
    private var iCloudPage: some View { KelvinPrivateFileSyncPage(state: state) }
    private var transferPage: some View { KelvinPassCenterPage(state: state) }
    private var devicesPage: some View {
        KelvinAccountSessionsPage(state: state)
    }
    private var moreSettingsPage: some View {
        List {
            Section {
                link("Notifications and sounds", "bell", route: .notifications)
                link("Help", "questionmark.circle", route: .help)
            }
            Section {
                link("Kelvin Technologies", "square.stack.3d.up", route: .technologies)
                link("About Kelvin", "info.circle", route: .about)
                link("Blog", "newspaper", route: .blog)
            }
            Section {
                link("Privacy Policy", "hand.raised", route: .privacyPolicy)
                link("Terms of Use", "doc.text", route: .terms)
                link("Legal history", "clock.arrow.circlepath", route: .legalHistory)
            }
        }.kelvinSettingsList().kelvinSettingsPage("More settings")
    }
    private var blogPage: some View { KelvinEditorialBlogPage() }
    private var legalHistoryPage: some View { KelvinLegalHistoryPage(accountID: state.session.account.id) }
    private var accountPage: some View {
        List {
            Section("Kelvin ID") {
                if state.session.isLocal {
                    Label("Local profile", systemImage: "iphone")
                } else {
                    LabeledContent("Account", value: state.session.account.email ?? state.session.account.id).textSelection(.enabled)
                    LabeledContent("Sign-in method", value: state.session.account.provider.capitalized)
                    Button { spyderAccountSheet = true } label: { KelvinSettingsRow(title: "Spyder ID", symbol: "fingerprint", color: .gray) }
                    NavigationLink(value: KelvinIDRoute.devices) { KelvinSettingsRow(title: "Active sessions", symbol: "iphone.and.arrow.forward", color: .orange) }
                }
                if !identity.error.isEmpty { Text(identity.error).font(.caption).foregroundStyle(.red) }
            }.privacySensitive()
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
        } message: {
            let warning = KelvinLanguage.text(state.session.isLocal ? "Permanently deletes this device-only profile and its Vault. Exported copies are unchanged." : "Deletes your Kelvin account, cloud data, Vault and all Kelvin sessions. Confirm your identity to continue. Independent Spyder ID and exported files are unchanged.", locale: locale)
            let localData = KelvinLanguage.text("Deleting your account also removes AutoFill passwords and passkeys on this iPhone.", locale: locale)
            let backups = state.session.isLocal ? "" : "\n\n" + KelvinLanguage.text("Deleting your account also erases the recovery keys for your iCloud passkey backups.", locale: locale)
            Text(verbatim: warning + "\n\n" + localData + backups)
        }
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
                    guard !vaultProtectionChanging, !state.busy, !state.retired, !state.sessionExpired,
                          enabled != state.vaultFaceIDEnabled else { return }
                    vaultProtectionChanging = true
                    Task { @MainActor in
                        defer { vaultProtectionChanging = false }
                        do { try await state.setVaultFaceID(enabled) }
                        catch { state.status = KelvinLanguage.text("Authentication was not completed.") }
                    }
                })) { Label("Face ID at app entry", systemImage: "faceid") }
                    .disabled(vaultProtectionChanging || state.busy || state.retired || state.sessionExpired)
                if vaultProtectionChanging { ProgressView() }
                Button {
                    state.revokeVaultReveal()
                    managingAutoFill = true
                } label: {
                    KelvinSettingsRow(title: "Passwords & AutoFill", symbol: "person.badge.key", color: .blue)
                }
                .disabled(state.busy || state.sessionExpired || !state.vaultAuthorized || vaultProtectionChanging)
                .accessibilityIdentifier("kelvin.id.autofill")
            } header: { Text("Vault protection") } footer: { Text("AutoFill and sensitive actions may require another check.") }
            Section {
                Toggle("Organize file metadata on device", isOn: Binding(get: { state.documentIntelligenceEnabled }, set: { state.setDocumentIntelligence($0) }))
            } footer: { Text("Vault search is local. Chat captions may be sent to ChatGPT with your permission.") }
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
        .sheet(isPresented: $managingAutoFill) { KelvinLogins(state: state) }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in managingAutoFill = false }
        .onChange(of: useMemory) { _, _ in state.scheduleCloudSync() }
        .onChange(of: useRelatedHistory) { _, _ in state.scheduleCloudSync() }
        .onChange(of: suggestMemory) { _, _ in state.scheduleCloudSync() }
    }
    private var chatGPTPage: some View {
        ScrollView {
            KelvinDirectSIWCCard(enabled: state.canManageProvider, select: { _ in }, autoSelect: false)
                .padding(KelvinDesign.Layout.gutter)
        }.kelvinSettingsPage("ChatGPT")
    }
    private var connectionPage: some View {
        List {
            Section("Artificial intelligence") {
                link("ChatGPT", "sparkles", value: providerStatus, route: .chatGPT)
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
                if !state.session.isLocal {
                    link("Kelvin Cloud", "lock.icloud", route: .cloud)
                }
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
// Names are editable and localized. Selecting a role never changes the active
// conversation, enables model access or falls back to a similarly named space.
enum KelvinPersonalContext {
    static func resolve(_ value: String, in spaces: [Workspace]) -> Workspace? {
        guard let id = UUID(uuidString: value) else { return nil }
        return spaces.first { $0.id == id }
    }
    static func preferenceKey(account: String) -> String {
        "kelvin.id.personal-context.v1." + DeviceLogins.scope(account)
    }
}

@MainActor private struct KelvinPersonalContextSelection: View {
    @ObservedObject var state: AppState
    @AppStorage private var selection: String
    @State private var choosing = false

    init(state: AppState) {
        self.state = state
        _selection = AppStorage(wrappedValue: "", KelvinPersonalContext.preferenceKey(account: state.session.account.id))
    }

    var body: some View {
        if state.vaultAuthorized && !state.sessionExpired {
            if let context = KelvinPersonalContext.resolve(selection, in: state.workspaces), !choosing {
                KelvinMemoryPage(state: state, context: context, personal: true)
                    .id(context.id)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { choosing = true } label: { Image(systemName: "person.crop.circle.badge.checkmark") }
                                .accessibilityLabel("Choose your personal context").disabled(state.busy)
                        }
                    }
            } else {
                List {
                    Section {
                        ForEach(state.workspaces) { context in
                            Button {
                                guard !state.busy, state.vaultAuthorized, !state.sessionExpired,
                                      state.workspaces.contains(where: { $0.id == context.id }) else { return }
                                selection = context.id.uuidString
                                choosing = false
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: context.name).foregroundStyle(.primary)
                                        if state.workspace == context.id {
                                            Text("Active context").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if selection == context.id.uuidString { Image(systemName: "checkmark") }
                                }.frame(minHeight: KelvinDesign.target).contentShape(Rectangle())
                            }
                            .accessibilityAddTraits(selection == context.id.uuidString ? .isSelected : [])
                            .disabled(state.busy)
                        }
                        NavigationLink { KelvinNewContextPage(state: state) } label: {
                            Label("New context", systemImage: "plus.circle.fill")
                        }.disabled(state.busy)
                    } header: { Text("Choose your personal context") }
                      footer: { Text("Only approved records in the active context can be shared with ChatGPT when enabled.") }
                }
                .kelvinSettingsList().kelvinSettingsPage("Memory")
                .privacySensitive()
            }
        }
    }
}

@MainActor private struct KelvinContextsPage: View {
    @ObservedObject var state: AppState
    @AppStorage private var selection: String
    init(state: AppState) {
        self.state = state
        _selection = AppStorage(wrappedValue: "", KelvinPersonalContext.preferenceKey(account: state.session.account.id))
    }
    var body: some View {
        List {
            Section {
                KelvinSettingsHeader(symbol: "square.stack.fill", color: .blue, title: "Contexts", detail: "Organize knowledge by personal and work topics.")
            }
            Section {
                ForEach(state.workspaces) { context in
                    NavigationLink(value: KelvinIDRoute.context(context.id)) {
                        HStack(spacing: 14) {
                            let personal = context.id.uuidString == selection
                            KelvinSettingsIcon(symbol: personal ? "person.fill" : "folder.fill", color: personal ? .blue : .orange)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: context.name).foregroundStyle(.primary)
                                if personal { Text("Personal context on this device").font(.caption).foregroundStyle(.secondary) }
                                if context.id == state.workspace { Text("Active context").font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                        }.frame(minHeight: 52)
                    }.listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
                NavigationLink { KelvinNewContextPage(state: state) } label: { Label("New context", systemImage: "plus.circle.fill") }.disabled(state.busy)
            }
        }.kelvinSettingsList().kelvinSettingsPage("Contexts").privacySensitive()
    }
}
@MainActor private struct KelvinNewContextPage: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saving = false
    @State private var failed = false
    var body: some View {
        List {
            Section {
                TextField("Name", text: $name).disabled(saving)
                if failed { Text("Operation not authorized or unavailable").foregroundStyle(.secondary) }
            }
            Section { Button("Create") {
                guard !saving else { return }
                saving = true; failed = false
                let epoch = state.vaultAuthorizationEpoch
                Task { @MainActor in
                    defer { saving = false }
                    do {
                        try state.checkTransfer(epoch)
                        try await state.saveVaultWorkspace(name)
                        try state.checkTransfer(epoch)
                        dismiss()
                    } catch { failed = true }
                }
            }.disabled(state.busy || saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 120) }
        }.kelvinSettingsList().kelvinSettingsPage("New context").privacySensitive()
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
                    LabeledContent { Text(verbatim: context.name) } label: {
                        if personal { Text("Personal context on this device") } else { Text("Context") }
                    }
                    if state.workspace != context.id {
                        Button("Use this context") { Task { await state.select(context.id) } }.disabled(state.busy)
                    } else {
                        Label("Active context", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        KelvinSettingsToggle(title: "Use approved memory in ChatGPT", isOn: $useMemory).disabled(state.busy)
                    }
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
        .privacySensitive()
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
            records = []; loadedContext = nil; notice = KelvinLanguage.text("Unable to open local memory"); loading = false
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
        }.kelvinSettingsList().privacySensitive().kelvinSettingsPage("Import ChatGPT history")
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in
            picking = false; plan = nil; selected = []; consent = false
            completed = nil; importedIDs = []; analyzed = nil; notice = ""
        }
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
        guard !working, consent, !selected.isEmpty else { return }
        let chats = plan.conversations.filter { selected.contains($0.id) }
        working = true; notice = ""
        Task {
            defer { working = false }
            do { completed = try await state.commitChatGPTImport(chats, in: context.id); importedIDs = chats.map(\.id); self.plan = nil; selected = []; consent = false }
            catch { notice = KelvinLanguage.text("Import not completed. Check cloud capacity and sync status.") }
        }
    }
    private func analyze() {
        guard !working, !importedIDs.isEmpty, state.workspace == context.id, useMemory else { return }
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
        }.kelvinSettingsList().privacySensitive().kelvinSettingsPage(suggestionsOnly ? "Review memory suggestions" : "Manage memory")
        .task(id: state.memoryRevision) {
            loading = true; notice = ""
            do { let result = try await state.memoryRecords(in: context.id); guard !Task.isCancelled else { return }; records = result; loading = false }
            catch { if !Task.isCancelled { records = []; notice = KelvinLanguage.text("Unable to open local memory"); loading = false } }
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
            Section {
                LabeledContent("Account", value: state.session.account.email ?? state.session.account.provider.capitalized)
                LabeledContent("Memory context", value: context.name)
            }.privacySensitive()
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
        }.kelvinSettingsList().privacySensitive().kelvinSettingsPage(original == nil ? "Add memory" : "Edit memory")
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
                guard let original, !saving, !state.busy else { return }
                saving = true
                let epoch = state.vaultAuthorizationEpoch
                Task { @MainActor in
                    defer { saving = false }
                    do {
                        try state.checkTransfer(epoch)
                        try await state.deleteMemory(original, in: context.id)
                        try state.checkTransfer(epoch)
                        dismiss()
                    }
                    catch { notice = KelvinLanguage.text("Operation not authorized or unavailable") }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
    private func save() {
        guard !saving, !state.busy else { return }
        saving = true; notice = ""
        let epoch = state.vaultAuthorizationEpoch
        Task { @MainActor in
            defer { saving = false }
            do {
                try state.checkTransfer(epoch)
                try await state.saveMemory(in: context.id, original: original, category: category, text: draft, share: share)
                try state.checkTransfer(epoch)
                dismiss()
            }
            catch { notice = KelvinLanguage.text("Operation not authorized or unavailable") }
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
        }.kelvinSettingsList().privacySensitive().kelvinSettingsPage("Memory history")
        .task(id: state.memoryRevision) {
            loading = true; notice = ""
            do { let result = try await state.memoryRecords(in: context.id); guard !Task.isCancelled else { return }; records = result; loading = false }
            catch { if !Task.isCancelled { records = []; notice = KelvinLanguage.text("Unable to open local memory"); loading = false } }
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
private struct KelvinAccountSessionsResponse: Decodable {
    let sessions: [KelvinAccountSessionRow]

    var isUnambiguous: Bool {
        var ids = Set<String>()
        var currentCount = 0
        for session in sessions {
            guard !session.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ids.insert(session.id).inserted else { return false }
            if session.current { currentCount += 1 }
        }
        return currentCount == 1
    }
}
@MainActor private struct KelvinAccountSessionsPage: View {
    @ObservedObject var state: AppState
    private var token: String? { state.session.isLocal ? nil : state.session.token }
    private struct WorkstationRoute: Identifiable {
        let id = UUID()
        let workspace: UUID
        let epoch: UUID
    }
    @State private var route: WorkstationRoute?
    @State private var opening = false
    @State private var accessFailed = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct SessionList {
        let current: KelvinAccountSessionRow?
        let others: [KelvinAccountSessionRow]
        init(_ rows: [KelvinAccountSessionRow] = []) {
            current = rows.first { $0.current }
            others = rows.filter { !$0.current }
        }
    }
    @State private var list = SessionList()
    @State private var refreshRevision = UUID()
    @Environment(\.dynamicTypeSize) private var typeSize
    private static let relativeActivity = RelativeDateTimeFormatter()
    @State private var sessionRequest = UUID()
    private var canManage: Bool {
        phase == .active && state.vaultAuthorized && !state.sessionExpired && !state.retired
    }
    @State private var loading = false
    @State private var loaded = false
    @State private var editing = false
    @State private var notice = ""
    @State private var selected: KelvinAccountSessionRow?
    @State private var confirmation = false
    @State private var allConfirmation = false
    private var otherRows: [KelvinAccountSessionRow] { list.others }
    private var current: KelvinAccountSessionRow? { list.current }
    var body: some View {
        List {
            currentSection
            if token != nil { otherSection }
            if loading || !notice.isEmpty { statusSection }
            Section {
                if token == nil {
                    KelvinSettingsRow(title: "Workstations", symbol: "laptopcomputer",
                                      value: KelvinLanguage.text("Sign in to connect Mac", locale: locale))
                } else {
                    Button {
                        accessFailed = false
                        opening = true
                    } label: {
                        HStack {
                            KelvinSettingsRow(title: "Workstations", symbol: "laptopcomputer")
                            if opening { ProgressView() }
                            else { Image(systemName: "chevron.forward").font(.caption).accessibilityHidden(true) }
                        }
                    }
                    .accessibilityIdentifier("kelvin.id.Workstations")
                    .disabled(opening || editing || state.workspace == nil || state.sessionExpired)
                    if accessFailed { Text("Authentication was not completed.").foregroundStyle(.secondary) }
                }
            }
        }
        .kelvinSettingsList()
        .kelvinSettingsPage("Devices")
        .task(id: opening) {
            guard opening, token != nil, let workspace = state.workspace else { return }
            defer { opening = false }
            let epoch = state.vaultAuthorizationEpoch
            do {
                try await state.authorizeVaultAccess()
                try state.requireInteractiveSession()
                guard state.vaultAuthorized, epoch == state.vaultAuthorizationEpoch,
                      state.workspace == workspace, !Task.isCancelled else { return }
                route = WorkstationRoute(workspace: workspace, epoch: epoch)
            } catch { if !Task.isCancelled { accessFailed = true } }
        }
        .sheet(item: $route) { request in
            KelvinWorkspaceMobile(state: state, drafts: [], scope: request.workspace,
                                  epoch: request.epoch, devicesOnly: true)
        }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in clearSessions() }
        .onChange(of: state.vaultAuthorized) { _, authorized in
            if !authorized { clearSessions() }
            else if canManage && !loading { refreshRevision = UUID() }
        }
        .onChange(of: state.sessionExpired || state.retired) { _, invalid in if invalid { clearSessions() } }
        .onChange(of: state.workspace) { _, _ in route = nil; opening = false }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if token != nil {
                    Button(LocalizedStringKey(editing ? "Done" : "Edit")) { withAnimation(KelvinMotion.selection(reduceMotion)) { editing.toggle() } }
                        .disabled(loading || otherRows.isEmpty)
                }
            }
        }
        .refreshable { await refresh() }
        .task(id: refreshRevision) {
            await Task.yield()
            if !Task.isCancelled { await refresh() }
        }
        .onDisappear { if route == nil { clearSessions() } }
        .onChange(of: phase) { _, next in
            if next == .active && route == nil && !opening && !loading { refreshRevision = UUID() }
            if next == .background { clearSessions() }
        }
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
                        Button(role: .destructive) { choose(row) } label: {
                            Image(systemName: "minus.circle.fill").font(.title2).foregroundStyle(.red)
                                .frame(minWidth: KelvinDesign.target, minHeight: KelvinDesign.target)
                                .contentShape(Rectangle())
                        }.buttonStyle(.borderless)
                            .accessibilityHidden(true)
                    }
                    Button { choose(row) } label: { deviceRow(row, thisDevice: false) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Sign out session")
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
            if !notice.isEmpty {
                Text(notice).font(.footnote).foregroundStyle(.secondary)
                Button("Refresh") { refreshRevision = UUID() }.disabled(loading)
            }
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
            if !typeSize.isAccessibilitySize {
                KelvinSettingsIcon(symbol: symbol, color: color, size: 32)
            }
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
            }.lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
    private func activity(_ seconds: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        if Date().timeIntervalSince(date) >= 7 * 24 * 60 * 60 {
            return KelvinLanguage.displayDate(date, locale: locale)
        }
        let formatter = Self.relativeActivity
        if formatter.locale != locale { formatter.locale = locale }
        return formatter.localizedString(for: date, relativeTo: Date())
    }
    private func clearSessions() {
        refreshRevision = UUID()
        sessionRequest = UUID()
        loading = false; loaded = false; list = SessionList(); selected = nil; editing = false
        confirmation = false; allConfirmation = false
        route = nil; opening = false; accessFailed = false; notice = ""
    }
    private func choose(_ row: KelvinAccountSessionRow) {
        guard canManage, !loading, loaded, !row.current, otherRows.contains(where: { $0.id == row.id }) else { return }
        selected = row; confirmation = true
    }
    private func refresh() async {
        guard let token, canManage, !loading, !confirmation, !allConfirmation else { return }
        let request = UUID(), epoch = state.vaultAuthorizationEpoch
        sessionRequest = request; loading = true; notice = ""
        defer { if sessionRequest == request { loading = false } }
        do {
            try state.checkTransfer(epoch)
            let result: KelvinAccountSessionsResponse = try await KelvinCloudAPI.request("sessions", token: token)
            guard sessionRequest == request else { return }
            try Task.checkCancellation()
            try state.checkTransfer(epoch)
            guard result.isUnambiguous, self.token == token else { throw KelvinError.invalidResponse }
            list = SessionList(result.sessions); loaded = true; selected = nil
            if otherRows.isEmpty { editing = false }
        } catch {
            guard sessionRequest == request, !Task.isCancelled else { return }
            loaded = false; list = SessionList(); editing = false; selected = nil
            notice = KelvinLanguage.text("Unable to load sessions. Retry.")
        }
    }
    private func revoke(_ id: String?) async {
        guard let token, canManage, !loading, loaded, current != nil, !otherRows.isEmpty else { return }
        if let id {
            guard id == selected?.id, otherRows.contains(where: { $0.id == id }) else { return }
        }
        let request = UUID(), epoch = state.vaultAuthorizationEpoch
        sessionRequest = request; loading = true; notice = ""
        do {
            try state.checkTransfer(epoch)
            try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
            try await state.awaitActiveAfterAuthentication(epoch)
            try state.checkTransfer(epoch)
            guard sessionRequest == request, self.token == token else { throw KelvinError.denied }
        } catch {
            guard sessionRequest == request else { return }
            // No server request occurred. Keep the list after a cancelled challenge.
            loading = false; selected = nil
            notice = KelvinLanguage.text("Authentication was not completed.")
            return
        }
        do {
            let result: KelvinCloudAPI.ResultOK
            if let id { result = try await KelvinCloudAPI.post("sessions/revoke", ["id": id], token: token) }
            else { result = try await KelvinCloudAPI.post("sessions/revoke-others", KelvinCloudAPI.Empty(), token: token) }
            guard sessionRequest == request else { return }
            try state.checkTransfer(epoch)
            guard result.ok, self.token == token else { throw KelvinError.invalidResponse }
            loading = false; loaded = false; list = SessionList(); selected = nil; editing = false
            await refresh()
        } catch {
            guard sessionRequest == request else { return }
            // A lost reply can follow a successful revoke. Do not keep actionable stale sessions.
            loading = false; loaded = false; list = SessionList(); selected = nil; editing = false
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
                NavigationLink { KelvinWalletTransferPage(state: state, mode: .export) } label: { Label("Download wallet", systemImage: "arrow.down.to.line") }
                NavigationLink { KelvinWalletTransferPage(state: state, mode: .importFile) } label: { Label("Import wallet", systemImage: "arrow.up.from.line") }
            } footer: { Text("Only Vault cards are exported. AutoFill passwords, passkeys and files are excluded.") }
            .disabled(unavailable)
            Section("Kelvin Documents") {
                Button { launch(.create(.choose)) } label: { Label("Create Kelvin Pass", systemImage: "doc.badge.plus") }
                Button { launch(.open(query: "")) } label: { Label("Open document", systemImage: "folder") }
            }.disabled(unavailable)
            Section {
                NavigationLink { KelvinTransferHistoryPage(state: state) } label: { Label("Transfer history", systemImage: "clock.arrow.circlepath") }
                Button { launch(.open(query: ""), recovery: true) } label: { Label("Recover document", systemImage: "key.horizontal") }.disabled(unavailable)
            } footer: { Text("Recovery requires the original file and its separately saved key.") }
            Section {
                if !state.session.isLocal {
                    NavigationLink(value: KelvinIDRoute.encryptedVault) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Vault sync")
                            Text(LocalizedStringKey(state.vaultCloudStatus)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                NavigationLink(value: KelvinIDRoute.iCloud) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("iCloud file sync")
                        if !state.session.isLocal {
                            Text(LocalizedStringKey(state.privateFileSyncStatus)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text(LocalizedStringKey(state.session.isLocal ? "Only on this iPhone. Shared across spaces in this account. Keep your originals in Passwords." : "Wallet export and Kelvin sync exclude AutoFill. Passwords stay on this iPhone. New passkeys use separate encrypted iCloud backups."))
            }
            Section {
                NavigationLink { KelvinTechnologiesPage() } label: { Label("About format", systemImage: "info.circle") }
            }
            if authorizationJob != nil { Section { ProgressView().frame(maxWidth: .infinity) } }
            if failed { Section { Text("Operation not authorized or unavailable").foregroundStyle(.secondary) } }
        }
        .kelvinSettingsList().kelvinSettingsPage("Wallet")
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
                Text("Only Vault cards are exported. AutoFill passwords, passkeys and files are excluded.")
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
/// A recovery code must never be copied to the general cross-device clipboard
/// through the text selection menu. Feedback follows an acknowledged write.
@MainActor struct KelvinRecoveryValue: View {
    @ObservedObject var state: AppState
    let value: String
    @Environment(\.scenePhase) private var phase
    @State private var feedback: Int?
    @State private var failed = false

    private var visible: Bool {
        phase == .active && !value.isEmpty && state.vaultAuthorized && !state.sessionExpired &&
        !state.retired && UIApplication.shared.isProtectedDataAvailable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if visible {
                Text(verbatim: value)
                    .font(.body.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.disabled)
                    .accessibilityHidden(true)
                    .transition(.identity)
                Button(action: copy) {
                    Label(LocalizedStringKey(feedback == nil ? "Copy securely" : "Copied locally for 30 seconds"),
                          systemImage: feedback == nil ? "doc.on.doc" : "checkmark")
                        .frame(minHeight: KelvinDesign.target)
                }.buttonStyle(.borderless)
                if failed { Text("Operation not authorized or unavailable").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .privacySensitive()
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
        .onChange(of: value) { _, _ in clearFeedback() }
        .onChange(of: visible) { _, available in if !available { clearFeedback() } }
        .task(id: feedback) {
            guard let change = feedback else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if !Task.isCancelled, feedback == change { feedback = nil }
        }
    }
    private func clearFeedback() { feedback = nil; failed = false }
    private func copy() {
        guard visible, UIApplication.shared.applicationState == .active else { return }
        let board = UIPasteboard.general
        let previous = board.changeCount
        if feedback == previous { return }
        board.setItems([[UTType.utf8PlainText.identifier: value]],
                       options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(30)])
        guard board.changeCount != previous else {
            feedback = nil; failed = true; KelvinHaptics.error()
            return
        }
        failed = false; feedback = board.changeCount; KelvinHaptics.success()
    }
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
    private struct ExportReview {
        let file: KelvinPassFile
        let count: Int
        let epoch: UUID
    }
    @State private var review: ExportReview?
    @State private var transferJob: Task<Void, Never>?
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
            if let review {
                reviewSection(review)
            } else {
                if !exporting { fileSection }
                if exporting || !isInteractiveFile { passwordSection }
                actionSection
            }
            historySection
        }
        .scrollDismissesKeyboard(.interactively)
        .kelvinSettingsList().kelvinSettingsPage(exporting ? "Download wallet" : "Import wallet")
        .navigationBarBackButtonHidden(working)
        .interactiveDismissDisabled(working)
        .toolbar { if modal { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(working) } } }
        .fileImporter(isPresented: $importer, allowedContentTypes: [.kelvinInteractivePass, .kelvinPass, .data]) { result in selectFile(result) }
        .fileExporter(isPresented: $exporter, document: review?.file, contentType: .kelvinInteractivePass, defaultFilename: "Kelvin") { result in
            guard let prepared = review, prepared.epoch == state.vaultAuthorizationEpoch, !state.sessionExpired else {
                review = nil
                return
            }
            switch result {
            case .success:
                review = nil
                state.recordKelvinTransfer(.export)
                notice = KelvinLanguage.text("Encrypted wallet exported.")
            case .failure(let error):
                if !((error as? CocoaError)?.code == .userCancelled) {
                    notice = KelvinLanguage.text("Wallet export was not completed.")
                }
            }
        }
        .sheet(item: $viewer) { document in KelvinVaultProtectedPassViewer(state: state, document: document) }
        .onChange(of: phase) { _, value in if value == .background { clearTransfer() } }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in clearTransfer() }
        .onChange(of: state.workspace) { _, _ in clearTransfer() }
        .onChange(of: state.sessionExpired) { _, expired in if expired { clearTransfer() } }
        .onDisappear { if !exporter { clearTransfer() } }
        .privacySensitive()
    }
    private func clearTransfer() {
        cancelFileRead()
        transferJob?.cancel()
        password = ""; confirmation = ""; recoveryKey = ""; recoverySaved = false
        data = nil; fileName = ""; review = nil; exporter = false; importer = false; viewer = nil; notice = ""
    }
    private func reviewSection(_ prepared: ExportReview) -> some View {
        Section {
            LabeledContent("Items") { KelvinLocalizedNumber(number: prepared.count) }
                .accessibilityIdentifier("kelvin.wallet.count")
            if prepared.count == 0 { Text("No protected items here yet.").foregroundStyle(.secondary) }
            Text("Only Vault cards are exported. AutoFill passwords, passkeys and files are excluded.")
                .font(KelvinDesign.TypeScale.detail).foregroundStyle(KelvinDesign.secondaryLabel)
            KelvinPrimaryButton(title: "Save to Files") {
                do {
                    try state.checkTransfer(prepared.epoch)
                    notice = ""; exporter = true
                } catch {
                    clearTransfer()
                    notice = KelvinLanguage.text("Authentication was not completed.")
                }
            }.disabled(exporter || phase != .active)
            Button("Cancel") { clearTransfer() }.disabled(exporter)
            if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Encrypted export") }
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
                    KelvinRecoveryValue(state: state, value: recoveryKey)
                    Toggle("I saved the recovery key separately", isOn: $recoverySaved)
                    Button("Remove recovery key", role: .destructive) { recoveryKey = ""; recoverySaved = false }
                }
            }
        } footer: { Text(LocalizedStringKey(exporting ? "Use at least 12 characters. Kelvin cannot recover this password." : "Enter the password used when this file was created.")) }
        .disabled(working)
    }
    private var actionSection: some View {
        Section {
            KelvinPrimaryButton(title: exporting ? "Create encrypted wallet" : (isInteractiveFile ? "Open document" : "Restore protected records")) {
                guard transferJob == nil, ready else { return }
                transferJob = Task { @MainActor in
                    defer { transferJob = nil }
                    guard !Task.isCancelled else { return }
                    await run()
                }
            }.disabled(!ready || transferJob != nil)
            if working { ProgressView().frame(maxWidth: .infinity) }
            if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
        } footer: {
            if exporting { Text("Only Vault cards are exported. AutoFill passwords, passkeys and files are excluded.") }
        }
    }
    private func cancelFileRead() {
        importGeneration = UUID(); importJob?.cancel(); importJob = nil
    }
    private func selectFile(_ result: Result<URL, Error>) {
        guard !working else { return }
        let url: URL
        do { url = try result.get() }
        catch {
            // Closing Files leaves the current choice and draft untouched.
            if error is CancellationError || (error as? CocoaError)?.code == .userCancelled { return }
            notice = KelvinLanguage.text("Unable to open Kelvin.pass.")
            return
        }
        cancelFileRead()
        data = nil; fileName = ""; notice = ""; password = ""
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
                let result = try await state.exportWallet(password: secret, recoveryKey: recovery)
                try Task.checkCancellation()
                try state.checkTransfer(result.epoch)
                review = ExportReview(file: KelvinPassFile(data: result.bytes), count: result.count, epoch: result.epoch)
            } else if let bytes = data, isInteractiveFile, let workspace = state.workspace {
                let name = try KelvinVaultProjection.filename((fileName as NSString).deletingPathExtension)
                viewer = try VaultDocument(workspace: workspace, title: name, mediaType: KelvinVaultProjection.mimeType, bytes: bytes)
                data = nil; fileName = ""
            } else if let bytes = data {
                let count = try await state.importWallet(data: bytes, password: secret)
                data = nil; fileName = ""; notice = KelvinLanguage.format("Imported records: %lld.", Int64(count))
            }
        } catch {
            guard !Task.isCancelled else { return }
            notice = KelvinLanguage.text(exporting ? "Wallet export failed." : "Import failed. Check the password or conflicting records.")
        }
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
            Section("Passwords & AutoFill") {
                Text(LocalizedStringKey(state.session.isLocal ? "Only on this iPhone. Shared across spaces in this account. Keep your originals in Passwords." : "Wallet export and Kelvin sync exclude AutoFill. Passwords stay on this iPhone. New passkeys use separate encrypted iCloud backups."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .kelvinSettingsList().kelvinSettingsPage("iCloud")
        .sheet(isPresented: $setup) { NavigationStack { setupPage } }
        .onChange(of: phase) { _, value in if value == .background { resetRecovery() } }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in resetRecovery() }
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
                    KelvinRecoveryValue(state: state, value: recovery)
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
    private func resetRecovery() {
        recovery = ""; acknowledged = false; creating = false; setup = false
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
