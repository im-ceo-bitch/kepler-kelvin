import SwiftUI
import UIKit

/// Carries no text into the root navigation state. Draft IDs never double as remote task IDs.
struct KelvinActivityDraftRoute: Identifiable, Equatable {
    let id = UUID()
    let workspace: UUID
    let epoch: UUID
    let existingID: UUID?
    init(workspace: UUID, epoch: UUID, existingID: UUID? = nil) {
        self.workspace = workspace
        self.epoch = epoch
        self.existingID = existingID
    }
}

private struct KelvinActivityScope: Hashable {
    let workspace: UUID
    let epoch: UUID
}

@MainActor struct KelvinActivityHome: View {
    @ObservedObject var state: AppState
    let active: Bool
    @State private var route: KelvinActivityDraftRoute?
    @Environment(\.scenePhase) private var phase
    @State private var unlocking = false

    var body: some View {
        Group {
            if !active || phase == .background || state.retired || state.sessionExpired || !UIApplication.shared.isProtectedDataAvailable {
                Color.clear.accessibilityHidden(true)
            } else if !state.vaultAuthorized {
                ContentUnavailableView {
                    Label("Unlock to view activity", systemImage: "lock")
                } actions: {
                    Button("Unlock") { unlock() }
                        .buttonStyle(.bordered)
                        .disabled(unlocking || phase != .active)
                }
            } else if let workspace = state.workspace, let store = state.store {
                let scope = KelvinActivityScope(workspace: workspace, epoch: state.vaultAuthorizationEpoch)
                KelvinActivityBoard(state: state, scope: scope, store: store, route: $route)
                    .id(scope)
            } else if state.bootstrapPhase == .retryRequired {
                ContentUnavailableView {
                    Label("Drafts unavailable", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Retry") { Task { await state.start() } }.disabled(state.busy)
                }
            } else {
                ProgressView("Preparing Kelvin")
            }
        }
        .opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
        .onChange(of: state.sessionExpired) { _, expired in if expired { route = nil } }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in route = nil }
        .onChange(of: state.workspace) { _, _ in route = nil }
        .onChange(of: phase) { _, next in if next == .background { route = nil } }
        .onDisappear { unlocking = false }
    }

    private func unlock() {
        guard !unlocking, active, phase == .active else { return }
        unlocking = true
        Task { @MainActor in
            defer { unlocking = false }
            // A cancelled system prompt leaves the locked view available for a manual retry.
            do { try await state.authorizeVaultAccess() } catch { return }
        }
    }
}

/// Pass can create a draft without mounting the Activity board or reading other drafts.
@MainActor struct KelvinNewTaskSheet: View {
    @ObservedObject var state: AppState
    let request: KelvinActivityDraftRoute
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let store = state.store, state.workspace == request.workspace,
           state.vaultAuthorizationEpoch == request.epoch, state.vaultAuthorized,
           !state.sessionExpired, !state.retired, request.existingID == nil,
           UIApplication.shared.isProtectedDataAvailable {
            KelvinDraftEditor(state: state, store: store,
                              scope: KelvinActivityScope(workspace: request.workspace, epoch: request.epoch),
                              original: nil) { dismiss() }
        } else {
            KelvinStatePanel(title: "Drafts unavailable", symbol: "lock", actionTitle: "Close") { dismiss() }
        }
    }
}

private extension KelvinOperationKind {
    var activityLabel: (key: String, symbol: String) {
        switch self {
        case .startup: return ("Preparing Kelvin", "power")
        case .account: return ("Account", "person.crop.circle")
        case .conversation, .pass: return ("Conversation", "bubble.left")
        case .memory: return ("Memory", "brain")
        case .intelligence: return ("Intelligence", "sparkles")
        case .vault: return ("Vault", "lock.shield")
        case .documents: return ("Documents", "doc")
        case .transfer: return ("Encrypted transfer", "lock.doc")
        case .memorySync: return ("Memory sync", "arrow.triangle.2.circlepath")
        case .vaultSync: return ("Vault sync", "lock.icloud")
        case .privateFiles: return ("Private file sync", "doc.on.doc")
        case .taskDraft: return ("Task draft", "square.and.pencil")
        }
    }
}

private extension KelvinLocalEvent {
    var status: (key: String, symbol: String, color: Color) {
        switch outcome {
        case .some(.success): return ("Sync complete", "checkmark.circle", .green)
        case .some(.retry): return ("Retry scheduled", "clock.arrow.circlepath", .orange)
        case .some(.deferred): return ("Paused", "pause.circle", .secondary)
        case .some(.blocked): return ("Needs attention", "exclamationmark.triangle", .orange)
        case nil: return ("Ended", "stop.circle", .secondary)
        }
    }
}

@MainActor private struct KelvinActivityBoard: View {
    private enum Panel: String, CaseIterable, Identifiable {
        case drafts = "Drafts", live = "Live", history = "History"
        var id: Self { self }
    }
    @ObservedObject var state: AppState
    let scope: KelvinActivityScope
    let store: MemoryStore
    @Binding var route: KelvinActivityDraftRoute?
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var panel: Panel = .drafts
    @State private var drafts: [KelvinTaskDraft] = []
    @State private var query = ""
    @State private var generation = UUID()
    @State private var loaded = false
    @State private var failed = false
    @State private var confirmingClear = false
    @State private var showWorkspace = false

    private var matches: [KelvinTaskDraft] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return needle.isEmpty ? drafts : drafts.filter { $0.text.localizedCaseInsensitiveContains(needle) }
    }

    private var current: Bool {
        state.workspace == scope.workspace && state.vaultAuthorizationEpoch == scope.epoch &&
        state.vaultAuthorized && !state.retired && !state.sessionExpired &&
        state.store === store && UIApplication.shared.isProtectedDataAvailable
    }

    var body: some View {
        VStack(spacing: 0) {
            panelPicker.padding(.horizontal, KelvinDesign.pageInset).padding(.vertical, 10)
            Group {
                switch panel {
                case .drafts: draftPanel
                case .live: livePanel
                case .history: historyPanel
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(KelvinDesign.background)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showWorkspace = true } label: { Label("Workstations", systemImage: "laptopcomputer") }
                    .accessibilityIdentifier("kelvin.activity.workstations")
                    .disabled(!current || phase != .active || route != nil)
                Button { presentDraft() } label: { Label("New task draft", systemImage: "plus") }
                    .accessibilityIdentifier("kelvin.activity.new")
                    .disabled(!current || phase != .active || route != nil)
            }
        }
        .sheet(isPresented: $showWorkspace) {
            KelvinWorkspaceMobile(state: state, drafts: drafts, scope: scope.workspace, epoch: scope.epoch)
        }
        .sheet(item: $route, onDismiss: { generation = UUID() }) { request in
            editor(request)
        }
        .task(id: generation) { await loadDrafts(generation) }
        .onChange(of: phase) { _, next in
            if next == .active && route == nil { generation = UUID() }
        }
        .onChange(of: panel) { _, _ in query = "" }
        .onDisappear { query = "" }
    }

    @ViewBuilder private func editor(_ request: KelvinActivityDraftRoute) -> some View {
        if current, request.workspace == scope.workspace, request.epoch == scope.epoch,
           request.existingID == nil || drafts.contains(where: { $0.id == request.existingID }) {
            KelvinDraftEditor(state: state, store: store, scope: scope,
                              original: drafts.first { $0.id == request.existingID }) {
                query = ""
                panel = .drafts
                route = nil
            }
        } else {
            ContentUnavailableView("Drafts unavailable", systemImage: "lock")
        }
    }

    private var selector: some View {
        Picker("Activity", selection: $panel) {
            ForEach(Panel.allCases) { value in
                Text(LocalizedStringKey(value.rawValue)).tag(value)
            }
        }
        .accessibilityIdentifier("kelvin.activity.panels")
    }

    @ViewBuilder private var panelPicker: some View {
        if dynamicType.isAccessibilitySize {
            selector.pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            selector.pickerStyle(.segmented)
        }
    }

    private func presentDraft(_ draft: KelvinTaskDraft? = nil) {
        guard current, phase == .active, route == nil else { return }
        route = .init(workspace: scope.workspace, epoch: scope.epoch, existingID: draft?.id)
    }

    private func loadDrafts(_ request: UUID) async {
        guard current, phase == .active else { return }
        do {
            try state.requireInteractiveSession()
            let result = try await store.activityDrafts(workspace: scope.workspace)
            try state.requireInteractiveSession()
            guard current, request == generation, !Task.isCancelled else { return }
            drafts = result
            loaded = true
            failed = false
        } catch {
            guard current, request == generation, !Task.isCancelled else { return }
            drafts.removeAll()
            failed = true
            loaded = true
        }
    }

    @ViewBuilder private var draftPanel: some View {
        if !loaded {
            ProgressView()
        } else if failed {
            ContentUnavailableView {
                Label("Drafts unavailable", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Retry") { loaded = false; generation = UUID() }
            }
        } else if drafts.isEmpty {
            ContentUnavailableView {
                Label("No task drafts", systemImage: "square.and.pencil")
            } description: {
                Text("Drafts stay on this device. They are not sent to a model or Mac.")
            } actions: {
                Button { presentDraft() } label: { Text("New draft") }
                    .buttonStyle(KelvinCapsuleAction())
                    .frame(maxWidth: 260)
            }
        } else {
            List {
                Section {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search drafts", text: $query)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("kelvin.activity.search")
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless).accessibilityLabel("Clear")
                        }
                    }
                    .frame(minHeight: 38)
                    .listRowBackground(KelvinDesign.surface)
                }
                Section {
                    if matches.isEmpty {
                        Text("No matches").foregroundStyle(.secondary)
                    } else {
                        ForEach(matches) { draft in
                            Button { presentDraft(draft) } label: { KelvinDraftRow(draft: draft) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("kelvin.activity.draft." + draft.id.uuidString)
                        }
                    }
                } footer: {
                    Text("Drafts stay on this device. They are not sent to a model or Mac.")
                }
                .listRowBackground(KelvinDesign.surface)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { generation = UUID() }
        }
    }

    @ViewBuilder private var livePanel: some View {
        let running = state.runningLocalOperations
        let queued = state.queuedLocalOperations
        if running.isEmpty && queued.isEmpty {
            ContentUnavailableView {
                Label("No active operations", systemImage: "waveform.path.ecg")
            } description: {
                Text("On this device")
            }
        } else {
            List {
                if !running.isEmpty {
                    Section("In progress") {
                        ForEach(running, id: \.self) { kind in operation(kind, running: true) }
                    }
                    .listRowBackground(KelvinDesign.surface)
                }
                if !queued.isEmpty {
                    Section {
                        ForEach(queued, id: \.self) { kind in operation(kind, running: false) }
                    } header: { Text("Queued") } footer: { Text("Operations on this device") }
                    .listRowBackground(KelvinDesign.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
    }

    private func operation(_ kind: KelvinOperationKind, running: Bool) -> some View {
        let label = kind.activityLabel
        return HStack {
            Label(LocalizedStringKey(label.key), systemImage: label.symbol)
            Spacer(minLength: 8)
            if running { ProgressView().controlSize(.small) }
            else { Image(systemName: "clock").foregroundStyle(.secondary) }
        }.frame(minHeight: 44).accessibilityElement(children: .combine)
    }

    @ViewBuilder private var historyPanel: some View {
        let transfers = state.kelvinTransferHistory
        let history = state.localHistory
        if history.isEmpty && transfers.isEmpty {
            ContentUnavailableView("No activity yet", systemImage: "clock.arrow.circlepath")
        } else {
            List {
                if !history.isEmpty {
                    Section {
                        ForEach(history) { event in KelvinLocalEventRow(event: event) }
                    } header: {
                        Text("This session")
                    } footer: {
                        Button("Clear session history") { confirmingClear = true }
                            .padding(.vertical, 8)
                    }
                    .listRowBackground(KelvinDesign.surface)
                }
                if !transfers.isEmpty {
                    Section("Recent transfers") {
                        ForEach(transfers) { item in
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(LocalizedStringKey(item.kind.title))
                                    Text(item.date, format: .dateTime.day().month().year().hour().minute())
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: item.kind.symbol).foregroundStyle(.secondary) }
                            .frame(minHeight: 48)
                            .accessibilityElement(children: .combine)
                        }
                    }.listRowBackground(KelvinDesign.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .confirmationDialog("Clear session history", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("Clear", role: .destructive) { state.clearLocalHistory() }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

private struct KelvinDraftRow: View {
    let draft: KelvinTaskDraft
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                if draft.isPriority {
                    Label("High priority", systemImage: "flag.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
                Text(verbatim: draft.text).lineLimit(3).multilineTextAlignment(.leading)
                Text(draft.updatedAt, format: .dateTime.day().month().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6).frame(minHeight: 52).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct KelvinLocalEventRow: View {
    let event: KelvinLocalEvent
    var body: some View {
        let title = event.kind.activityLabel
        let status = event.status
        HStack(spacing: 14) {
            Image(systemName: title.symbol).frame(width: 24).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedStringKey(title.key))
                Label(LocalizedStringKey(status.key), systemImage: status.symbol)
                    .font(.caption).foregroundStyle(status.color)
                Text(event.date, format: .dateTime.day().month().hour().minute().second())
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3).accessibilityElement(children: .combine)
    }
}

@MainActor private struct KelvinDraftEditor: View {
    private enum Decision: Hashable, Identifiable {
        case discard, delete
        var id: Self { self }
    }
    private enum Mutation: Equatable { case save, delete }
    @ObservedObject var state: AppState
    let store: MemoryStore
    let scope: KelvinActivityScope
    let close: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    // Keep the original revision and editor text together even when another scene refreshes.
    @State private var original: KelvinTaskDraft?
    @State private var identifier: UUID
    @State private var input: String
    @State private var priority: Bool
    @State private var decision: Decision?
    @State private var mutation: Mutation?
    @State private var failure: String?
    @FocusState private var typing: Bool
    @State private var wasTyping = false

    init(state: AppState, store: MemoryStore, scope: KelvinActivityScope,
         original: KelvinTaskDraft?, close: @escaping () -> Void) {
        self.state = state
        self.store = store
        self.scope = scope
        self.close = close
        _original = State(initialValue: original)
        _identifier = State(initialValue: original?.id ?? UUID())
        _input = State(initialValue: original?.text ?? "")
        _priority = State(initialValue: original?.isPriority ?? false)
    }

    private var changed: Bool { input != (original?.text ?? "") || priority != (original?.isPriority ?? false) }
    private var overLimit: Bool { input.utf8.count > 65536 || input.count > 2000 }
    private var canSave: Bool {
        changed && !overLimit && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        mutation == nil && !state.busy && phase == .active
    }
    private var authorized: Bool {
        state.vaultAuthorized && state.workspace == scope.workspace &&
        state.vaultAuthorizationEpoch == scope.epoch && state.store === store &&
        !state.retired && !state.sessionExpired && UIApplication.shared.isProtectedDataAvailable
    }

    var body: some View {
        NavigationStack {
            Group {
                if authorized {
                    form
                } else {
                    Color.clear.accessibilityHidden(true)
                }
            }
            .navigationTitle(LocalizedStringKey(original == nil ? "New draft" : "Edit draft"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if changed {
                            wasTyping = typing
                            typing = false
                            decision = .discard
                        } else { dismiss() }
                    }.disabled(mutation != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { mutation = .save }
                        .disabled(!canSave || !authorized)
                        .accessibilityIdentifier("kelvin.draft.save")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { typing = false }
                }
            }
        }
        .opacity(phase == .active && authorized ? 1 : 0)
        .accessibilityHidden(phase != .active || !authorized)
        .privacySensitive()
        .interactiveDismissDisabled(changed || mutation != nil)
        .alert(item: $decision) { action in
            switch action {
            case .delete:
                return Alert(title: Text("Delete draft?"),
                             primaryButton: .destructive(Text("Delete")) { mutation = .delete },
                             secondaryButton: .cancel())
            case .discard:
                return Alert(title: Text("Discard changes?"),
                             primaryButton: .destructive(Text("Discard changes")) { dismiss() },
                             secondaryButton: .cancel(Text("Keep editing")) {
                                if wasTyping && authorized && phase == .active && mutation == nil { typing = true }
                                wasTyping = false
                             })
            }
        }
        .task(id: mutation) {
            if let operation = mutation { await commit(operation) }
        }
        .onChange(of: phase) { _, new in if new == .background { wasTyping = false; typing = false } }
        .onDisappear { wasTyping = false; typing = false }
    }

    private var form: some View {
        Form {
            Section {
                TextField("Describe the task", text: $input, axis: .vertical)
                    .lineLimit(5...14)
                    .focused($typing)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("kelvin.draft.text")
                HStack {
                    Toggle("High priority", isOn: $priority)
                        .accessibilityIdentifier("kelvin.draft.priority")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: KelvinLanguage.displayNumber(input.count, locale: locale)
                         + " / " + KelvinLanguage.displayNumber(2000, locale: locale))
                        .monospacedDigit().foregroundStyle(overLimit ? Color.red : Color.secondary)
                    if overLimit { Text("Drafts are limited to 2,000 characters.").foregroundStyle(.red) }
                    if changed { Text("Save before leaving the app. Unsaved changes are cleared when Kelvin locks.") } else {
                        Text("Drafts stay on this device. They are not sent to a model or Mac.")
                    }
                }
            }
            if let failure {
                Section { Label(LocalizedStringKey(failure), systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
            if let original {
                Section {
                    LabeledContent("Last updated") {
                        Text(original.updatedAt, format: .dateTime.day().month().year().hour().minute())
                    }
                    Button("Delete", role: .destructive) { decision = .delete }
                        .disabled(state.busy).accessibilityIdentifier("kelvin.draft.delete")
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(mutation != nil)
        .overlay { if mutation != nil { ProgressView() } }
    }

    private func commit(_ operation: Mutation) async {
        defer { mutation = nil }
        failure = nil
        guard authorized, phase == .active else { return }
        do {
            try state.requireInteractiveSession()
            guard let lease = state.beginOperation(.taskDraft) else { throw KelvinError.denied }
            defer { state.endOperation(lease) }
            switch operation {
            case .save:
                try await store.saveActivityDraft(id: identifier, workspace: scope.workspace,
                    text: input, isPriority: priority, expectedRevision: original?.revision)
            case .delete:
                guard let original else { throw KelvinError.missingRecord }
                try await store.deleteActivityDraft(id: original.id, workspace: scope.workspace,
                    expectedRevision: original.revision)
            }
            // A successful store commit is final even when presentation has since changed.
            guard !Task.isCancelled, authorized else { return }
            if phase == .active { KelvinHaptics.success() }
            close()
        } catch {
            guard !Task.isCancelled, authorized else { return }
            if phase == .active { KelvinHaptics.error() }
            if let reason = error as? KelvinError, reason == .busy {
                failure = "Draft changed. Reopen it to continue."
            } else if let reason = error as? KelvinError, reason == .budgetExceeded {
                failure = "Draft limit reached"
            } else {
                failure = operation == .save ? "Couldn’t save draft" : "Couldn’t delete draft"
            }
        }
    }
}
