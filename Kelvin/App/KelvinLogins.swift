import SwiftUI
import NativeComposerKit
import CryptoKit
import AuthenticationServices
import UniformTypeIdentifiers

struct KelvinImportTicket: Identifiable {
    let id: UUID
}

// MARK: - Login management policies

/// Index locations, never password material. A collision cannot give an
/// existing credential additional sites, or overwrite the site's password.
struct LoginImportIndex {
    enum Result: Equatable { case added, duplicate, conflict, unsupported }
    private enum Address: Hashable {
        case website(String, Data)
        case unbound(Data, Data)
        case passkey(String, Data)
    }
    private var positions: [Address: Int] = [:]

    init(_ entries: [DeviceLogin]) throws {
        for (index, row) in entries.enumerated() {
            try Task.checkCancellation()
            record(row, at: index)
        }
    }
    private static func addresses(_ row: DeviceLogin) -> [Address] {
        if let credentialID = row.credentialID, let rp = row.hosts.first {
            return [.passkey(rp, credentialID)]
        }
        let user = Data(row.user.utf8)
        if row.hosts.isEmpty { return [.unbound(Data(row.title.utf8), user)] }
        return row.hosts.map { .website($0, user) }
    }
    private mutating func record(_ row: DeviceLogin, at index: Int) {
        for address in Self.addresses(row) {
            if let previous = positions[address], previous != index {
                // Archives from older versions may already have multiple entries.
                positions[address] = -1
            } else { positions[address] = index }
        }
    }
    mutating func append(_ row: DeviceLogin, to archive: inout LoginArchive) -> Result {
        guard row.isValid else { return .unsupported }
        var found: Int?
        for address in Self.addresses(row) {
            if let index = positions[address] {
                guard index >= 0, found == nil || found == index else { return .conflict }
                found = index
            }
        }
        if let found {
            let existing = archive.entries[found]
            if row.credentialID != nil {
                guard row.handle == existing.handle, row.key == existing.key else { return .conflict }
            } else {
                guard let password = row.password, let previous = existing.password,
                      password.utf8.elementsEqual(previous.utf8),
                      Set(row.hosts) == Set(existing.hosts) else { return .conflict }
            }
            return .duplicate
        }
        record(row, at: archive.entries.count)
        archive.entries.append(row)
        return .added
    }
}

struct LoginImportReport {
    var passwords = 0, keys = 0, unsupported = 0, duplicates = 0, conflicts = 0, unbound = 0
    var added: Int { passwords + keys }
    mutating func accept(_ row: DeviceLogin, index: inout LoginImportIndex, archive: inout LoginArchive) {
        switch index.append(row, to: &archive) {
        case .added:
            if row.credentialID != nil { keys += 1 }
            else {
                passwords += 1
                if row.hosts.isEmpty { unbound += 1 }
            }
        case .duplicate: duplicates += 1
        case .conflict: conflicts += 1
        case .unsupported: unsupported += 1
        }
    }
    mutating func merge(_ data: ASExportedCredentialData, into archive: inout LoginArchive) throws {
        var index = try LoginImportIndex(archive.entries)
        for account in data.accounts {
            for item in account.items {
                try Task.checkCancellation()
                let hosts = Set((item.scope?.urls ?? []).compactMap(DeviceLogin.host)).sorted()
                for credential in item.credentials {
                    try Task.checkCancellation()
                    switch credential {
                    case .basicAuthentication(let auth):
                        guard let secret = auth.password?.value, !secret.isEmpty else { unsupported += 1; continue }
                        let login = DeviceLogin(user: auth.userName?.value ?? "", hosts: hosts, title: item.title, password: secret)
                        accept(login, index: &index, archive: &archive)
                    case .passkey(let pass):
                        guard let rp = DeviceLogin.domain(pass.relyingPartyIdentifier), KelvinPasskeyRegistration.validRP(rp),
                              !pass.credentialID.isEmpty, (1...64).contains(pass.userHandle.count),
                              (try? P256.Signing.PrivateKey(derRepresentation: pass.key)) != nil else {
                            unsupported += 1
                            continue
                        }
                        let login = DeviceLogin(user: pass.userName, hosts: [rp], title: item.title,
                                                key: pass.key, credentialID: pass.credentialID, handle: pass.userHandle)
                        accept(login, index: &index, archive: &archive)
                    default: unsupported += 1
                    }
                }
            }
        }
    }
}

/// An immutable projection for search. It deliberately has no password,
/// signing key, credential ID, user handle or embedded DeviceLogin.
struct LoginSearchIndex: Sendable {
    enum Filter: String, CaseIterable, Sendable {
        case all = "All", passwords = "Passwords", passkeys = "Passkeys", unbound = "Without HTTPS domain"
    }
    struct Row: Identifiable, Sendable {
        let id: UUID
        let title: String
        let user: String
        let hosts: [String]
        let isPasskey: Bool
        let terms: String
        var heading: String { hosts.first ?? title }
        init(_ entry: DeviceLogin) {
            id = entry.id; user = entry.user; title = entry.title; hosts = entry.hosts
            isPasskey = entry.credentialID != nil
            terms = ([entry.title, entry.user] + entry.hosts).joined(separator: "\n").lowercased()
        }
    }
    let revision: UUID
    let rows: [Row]
    private let offsets: [UUID: Int]

    func position(_ id: UUID, in archive: LoginArchive) -> Int? {
        guard archive.revision == revision, let offset = offsets[id],
              archive.entries.indices.contains(offset), archive.entries[offset].id == id else { return nil }
        return offset
    }
    init(_ source: LoginArchive) throws {
        revision = source.revision
        var summaries: [Row] = []
        summaries.reserveCapacity(source.entries.count)
        var offsets: [UUID: Int] = [:]
        offsets.reserveCapacity(source.entries.count)
        for (offset, entry) in source.entries.enumerated() {
            try Task.checkCancellation()
            guard offsets.updateValue(offset, forKey: entry.id) == nil else { throw LoginFailure.changed }
            summaries.append(Row(entry))
        }
        self.offsets = offsets
        rows = try summaries.sorted { lhs, rhs in
            try Task.checkCancellation()
            let heading = lhs.heading.localizedStandardCompare(rhs.heading)
            if heading != .orderedSame { return heading == .orderedAscending }
            let name = lhs.user.localizedStandardCompare(rhs.user)
            return name == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : name == .orderedAscending
        }
    }
    func results(_ input: String, filter: Filter) throws -> [Row] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty && filter == .all { return rows }
        let normalized = LoginForm.host(query) ?? query
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var exact: [Row] = [], partial: [Row] = []
        for row in rows {
            try Task.checkCancellation()
            switch filter {
            case .passwords where row.isPasskey: continue
            case .passkeys where !row.isPasskey: continue
            case .unbound where !row.hosts.isEmpty: continue
            default: break
            }
            if row.hosts.contains(normalized) { exact.append(row) }
            else if words.allSatisfy({ row.terms.contains($0) }) { partial.append(row) }
        }
        return exact + partial
    }
}

enum LoginForm {
    static func host(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let host = DeviceLogin.domain(text) { return host }
        guard text.lowercased().hasPrefix("https://"), let url = URL(string: text) else { return nil }
        return DeviceLogin.host(url)
    }
    static func overlaps(_ login: DeviceLogin, in entries: [DeviceLogin]) -> Bool {
        guard let _ = login.password else { return false }
        let sites = Set(login.hosts)
        return entries.contains { other in
            guard other.id != login.id, other.password != nil,
                  other.user.utf8.elementsEqual(login.user.utf8) else { return false }
            if sites.isEmpty { return other.hosts.isEmpty && other.title == login.title }
            return !sites.isDisjoint(with: other.hosts)
        }
    }
}

// MARK: - Session and navigation

@MainActor struct KelvinLogins: View {
    @ObservedObject var state: AppState
    var ticket: KelvinImportTicket? = nil
    @Environment(\.credentialImportManager) private var importer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var archive = LoginArchive()
    @State private var index: LoginSearchIndex?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var visibleLimit = 80
    @State private var results: [LoginSearchIndex.Row] = []
    @State private var filter: LoginSearchIndex.Filter = .all
    @State private var renderedQuery: Query?
    @State private var operation: Task<Void, Never>?
    @State private var key: SymmetricKey?
    @State private var scopeAtUnlock: String?
    @State private var epoch: UUID?
    @State private var report: LoginImportReport?
    @State private var busy = false
    @State private var consumed = false
    @State private var message = ""
    @State private var search: String
    @State private var path: [Destination] = []
    @State private var dirty = false
    @State private var discard = false
    @State private var choosingSettings = false
    @State private var showImportHelp = false
    @State private var staleForm = false
    @State private var importing = false
    @State private var restoring = false
    @State private var recovery: Recovery?
    @State private var removedBackup: UUID?
    private struct Recovery { let added: Int; let skipped: Int }
    @FocusState private var field: Field?
    private enum Field: Hashable { case search, site, username, password }
    private enum Destination: Hashable { case detail(UUID), editor(UUID?) }
    private struct Query: Equatable {
        let revision: UUID
        let search: String
        let filter: LoginSearchIndex.Filter
        let isUnlocked: Bool
    }
    private var query: Query {
        Query(revision: archive.revision, search: search, filter: filter, isUnlocked: key != nil)
    }
    private var adding: Bool {
        if case .editor = path.last { return true }
        return false
    }
    init(state: AppState, ticket: KelvinImportTicket? = nil, initialSearch: String = "") {
        self.state = state
        self.ticket = ticket
        _search = State(initialValue: initialSearch)
    }
    @State private var selected: UUID?
    @State private var removing: UUID?
    @State private var site = ""
    @State private var aliases: [String] = []
    @State private var user = ""
    @State private var secret = ""
    @State private var source: UUID?
    @State private var sourceSpace: UUID?
    @State private var timer = UUID()
    @State private var alive = true
    @State private var enabled = false
    @State private var paused = false
    @State private var needsRefresh = false

    private var scope: String { DeviceLogins.scope(state.session.account.id) }
    private var authorized: Bool {
        alive && key != nil && phase == .active && scopeAtUnlock == scope &&
        epoch == state.vaultAuthorizationEpoch && state.vaultAuthorized &&
        !state.sessionExpired && !state.retired && UIApplication.shared.isProtectedDataAvailable &&
        UIApplication.shared.applicationState == .active
    }
    private var mayReveal: Bool { authorized && !busy && !adding && removing == nil }
    private func t(_ key: String) -> String { KelvinLanguage.text(key, locale: locale) }
    private var help: some View {
        Text(verbatim: state.session.isLocal
             ? t("Only on this iPhone. Shared across spaces in this account. Keep your originals in Passwords.")
             : t("Passwords stay on this iPhone. New passkeys have a separate encrypted iCloud copy. Keep originals imported from Passwords."))
            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    var body: some View {
        NavigationStack(path: $path) {
            List {
                if ticket != nil && !consumed {
                    Section {
                        Label(t("Import requested"), systemImage: "square.and.arrow.down")
                        Text(verbatim: state.session.account.email ?? state.session.account.provider)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if key == nil {
                    Section {
                        Button { run { try await open() } } label: {
                            Label(t("Unlock with Face ID or passcode"), systemImage: "lock.open")
                                .frame(minHeight: KelvinDesign.target)
                        }.accessibilityIdentifier("kelvin.autofill.unlock")
                    } footer: { help }
                } else {
                    if ticket != nil && !consumed || report != nil || (archive.entries.isEmpty && search.isEmpty) {
                        importSection
                    }
                    if !enabled || needsRefresh {
                        Section { enableButton }
                    }
                }
                if let recovery {
                    Section(t("Restore passkeys from iCloud")) {
                        importCount("Restored", recovery.added)
                        importCount("Skipped", recovery.skipped)
                        Button("Done") { self.recovery = nil }
                    }
                }
                if busy || !message.isEmpty { status.listRowBackground(Color.clear) }
                if key != nil {
                    credentials
                    if search.isEmpty { help.listRowBackground(Color.clear) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollPhaseChange { _, phase in if phase == .interacting { timer = UUID() } }
            .disabled(busy)
            .privacySensitive()
            .navigationTitle(t("Passwords & AutoFill"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if importing || restoring {
                        Button("Cancel") {
                            operation?.cancel()
                            if importing {
                                message = t("Operation incomplete. To retry an import, start in Passwords.")
                            }
                        }
                    } else { Button("Done") { lock(); dismiss() }.disabled(busy) }
                }
                if key != nil {
                    ToolbarItem(placement: .topBarTrailing) { settingsControl }
                    ToolbarItem(placement: .primaryAction) {
                        Button { beginAdding() } label: { Image(systemName: "plus") }
                            .accessibilityLabel("Add password").accessibilityIdentifier("kelvin.autofill.add")
                            .disabled(busy)
                    }
                }
            }
            .alert(t("Apple Passwords"), isPresented: $showImportHelp) {
                Button("Done") {}
            } message: { Text(t("Open Passwords → … → Export Data to Another App. Select Kelvin.")) }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .detail(let id): detail(id)
                case .editor(let id): manual(id)
                }
            }
        }
        .opacity(alive && phase == .active ? 1 : 0)
        .accessibilityHidden(!alive || phase != .active)
        .interactiveDismissDisabled(busy || selected != nil || dirty)
        .onChange(of: path) { old, new in
            conceal()
            guard alive else { return }
            timer = UUID()
            if case .editor = old.last, old != new {
                let stale = staleForm
                resetEditor()
                if stale { run { try await reloadIfChanged() } }
            }
        }
        .task(id: query) { [query] in await searchChanged(query) }
        .task(id: selected) {
            guard let id = selected else { return }
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled && selected == id { conceal() }
        }
        .onDisappear { lock() }
        .onChange(of: phase) { _, p in
            if p == .background { lock(); dismiss() }
            else if p == .inactive { selected = nil }
            else if p == .active && key != nil && !busy && !adding {
                run { try await reloadIfChanged() }
            }
        }
        .onChange(of: state.vaultAuthorizationEpoch) { _,_ in lock(); dismiss() }
        .onChange(of: state.session.account.id) { _,_ in lock(); dismiss() }
        .onChange(of: state.sessionExpired || state.retired) { _, expired in if expired { lock(); dismiss() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            lock(); dismiss()
        }
        .task(id: timer) { [timer] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            guard !Task.isCancelled, self.timer == timer, alive else { return }
            lock(); dismiss()
        }
    }

    private var status: some View {
        HStack(spacing: KelvinDesign.Layout.rowGap) {
            if busy { ProgressView().controlSize(.small) }
            if !message.isEmpty {
                Text(verbatim: message).font(.footnote).foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                    .animation(KelvinMotion.status(reduceMotion), value: message)
            }
        }
    }
    private var enableButton: some View {
        Button(enabled ? t("Refresh suggestions") : t("Enable Kelvin in iOS")) {
            run {
                paused = false
                if !(await ASCredentialIdentityStore.shared.state()).isEnabled {
                    try await active()
                    _ = await ASSettingsHelper.requestToTurnOnCredentialProviderExtension()
                }
                try await active()
                try await reloadIfChanged()
                try await refresh(force: true)
            }
        }
    }
    private var settingsControl: some View {
        Group {
            if choosingSettings || selected != nil {
                Button {
                    guard mayReveal, !choosingSettings else { return }
                    conceal(); choosingSettings = true
                } label: { Image(systemName: "ellipsis") }
                .confirmationDialog("Settings", isPresented: $choosingSettings) {
                    controls
                    Button("Cancel", role: .cancel) {}
                }
            } else {
                Menu { controls } label: { Image(systemName: "ellipsis") }
            }
        }.accessibilityLabel("Settings").disabled(busy)
    }
    @ViewBuilder private var controls: some View {
        if enabled && !needsRefresh { enableButton }
        if ticket == nil || consumed {
            Button(t("Apple Passwords")) { showImportHelp = true }
        }
        if !state.session.isLocal {
            Button(t("Restore passkeys from iCloud")) { restore() }
                .accessibilityIdentifier("kelvin.autofill.restore")
        }
        Button(t("iOS AutoFill settings")) {
            conceal()
            ASSettingsHelper.openCredentialProviderAppSettings(completionHandler: nil)
        }
        if enabled {
            Button(t("Hide until this screen is reopened"), role: .destructive) {
                conceal()
                guard DeviceLogins.disable() else {
                    message = t("Operation not authorized or unavailable")
                    KelvinHaptics.error()
                    return
                }
                paused = true; enabled = false; needsRefresh = false
                message = t("Turn off Kelvin in iOS settings to disable it completely.")
            }
        }
    }

    private func restore() {
        guard mayReveal, !state.session.isLocal else { return }
        run {
            try await verifyRevision()
            recovery = nil
            restoring = true
            defer { restoring = false }
            let result: (archive: LoginArchive, added: Int, skipped: Int)
            do { result = try await KelvinPasskeyBackup.recover(scope: scope, archive: archive) }
            catch {
                try await active()
                message = t("iCloud sync failed — local data preserved")
                KelvinHaptics.error()
                return
            }
            try await active()
            restoring = false
            if result.added > 0 {
                try await commit(result.archive)
                KelvinHaptics.success()
            } else { try await verifyRevision() }
            recovery = Recovery(added: result.added, skipped: result.skipped)
            filter = .all; search = ""
            if result.added > 0 { try await refresh() }
        }
    }
    private var importSection: some View {
        Section(t("Apple Passwords")) {
            if let ticket, !consumed {
                Button(t("Import selection into this account")) {
                    run(importingSelection: true) {
                        try await active()
                        importing = true
                        defer { importing = false }
                        consumed = true
                        let data = try await importer.importCredentials(token: ticket.id)
                        try await active()
                        let current = archive
                        let (next, summary) = try await KelvinBackground.run {
                            var next = current
                            var summary = LoginImportReport()
                            try summary.merge(data, into: &next)
                            return (next, summary)
                        }
                        try await active()
                        importing = false
                        if summary.added > 0 { try await commit(next) }
                        else { try await verifyRevision() }
                        report = summary
                        filter = .all; search = ""
                        if summary.added > 0 { KelvinHaptics.success() }
                        try await refresh()
                    }
                }.accessibilityIdentifier("kelvin.autofill.import")
            } else if let report {
                VStack(alignment: .leading, spacing: KelvinDesign.Layout.rowGap) {
                    importCount("Passwords added", report.passwords)
                    importCount("Passkeys added", report.keys)
                    importCount("Duplicates", report.duplicates)
                    importCount("Conflicts", report.conflicts)
                    importCount("Not supported", report.unsupported)
                    if report.unbound > 0 { importCount("Without HTTPS domain", report.unbound) }
                    if report.conflicts > 0 {
                        Text(t("Existing entries were kept. Review conflicts in Passwords."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Done") { self.report = nil }
                        .frame(minHeight: KelvinDesign.target)
                }.accessibilityIdentifier("kelvin.autofill.report")
            } else {
                Text(t("Open Passwords → … → Export Data to Another App. Select Kelvin."))
            }
        }
    }
    private func importCount(_ title: String, _ count: Int) -> some View {
        LabeledContent {
            KelvinLocalizedNumber(number: count).monospacedDigit()
        } label: {
            Text(verbatim: t(title))
        }
    }

    private func searchChanged(_ requested: Query) async {
        guard requested != renderedQuery, key != nil, alive, let index, index.revision == requested.revision else { return }
        do {
            let rows = try await KelvinBackground.run {
                try index.results(requested.search, filter: requested.filter)
            }
            guard !Task.isCancelled, alive, key != nil, requested == query else { return }
            visibleLimit = 80
            results = rows
            renderedQuery = requested
        } catch { /* Canceled searches are superseded or cleared on lock. */ }
    }

    private func entry(_ id: UUID) -> DeviceLogin? {
        guard let offset = index?.position(id, in: archive) else { return nil }
        return archive.entries[offset]
    }

    private var credentials: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search on device", text: edited($search)).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().submitLabel(.search)
                    .focused($field, equals: .search).onSubmit { field = nil }
                    .accessibilityIdentifier("kelvin.autofill.search")
                if !search.isEmpty {
                    Button { search = ""; field = .search } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(minWidth: KelvinDesign.target, minHeight: KelvinDesign.target)
                    }.buttonStyle(KelvinPressStyle()).accessibilityLabel("Clear")
                        .transition(.opacity.animation(KelvinMotion.search(reduceMotion)))
                }
                Menu {
                    Picker("Filter", selection: $filter) {
                        ForEach(LoginSearchIndex.Filter.allCases, id: \.self) { option in
                            Text(verbatim: t(option.rawValue)).tag(option)
                        }
                    }
                } label: {
                    Image(systemName: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                        .frame(width: KelvinDesign.target, height: KelvinDesign.target)
                }.accessibilityLabel("Filter").accessibilityValue(t(filter.rawValue))
            }
            if archive.entries.isEmpty {
                KelvinStatePanel(title: "No protected items here yet.", symbol: "key", actionTitle: "Add password") {
                    beginAdding()
                }
            } else if renderedQuery?.revision != query.revision {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else if results.isEmpty && renderedQuery == query {
                KelvinStatePanel(title: "No matching credentials.", symbol: "magnifyingglass")
            } else {
                let visible = results.prefix(visibleLimit)
                ForEach(visible) { row in
                    NavigationLink(value: Destination.detail(row.id)) {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: row.heading.isEmpty ? t("Password") : row.heading)
                                    .font(.body).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                if !row.user.isEmpty {
                                    Text(verbatim: row.user).font(.subheadline).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                }
                                if row.hosts.isEmpty { Text(t("No suggestions")).font(.caption).foregroundStyle(.secondary) }
                            }.padding(.vertical, 3)
                        } icon: {
                            Image(systemName: row.isPasskey ? "person.badge.key" : "key")
                                .accessibilityLabel(t(row.isPasskey ? "Passkey" : "Password"))
                        }
                    }.frame(minHeight: KelvinDesign.target)
                        .disabled(renderedQuery != query)
                        .accessibilityHidden(renderedQuery != query)
                }
                if renderedQuery == query && results.count > visibleLimit {
                    let boundary = visibleLimit
                    Button(t("Load more")) { visibleLimit += 80 }
                        .task(id: boundary) {
                            await Task.yield()
                            guard !Task.isCancelled, visibleLimit == boundary, renderedQuery == query,
                                  alive, key != nil, results.count > boundary else { return }
                            visibleLimit += 80
                        }
                }
            }
        } header: {
            HStack {
                Text(verbatim: filter == .all ? t("On this device") : t(filter.rawValue))
                Spacer()
                if renderedQuery == query { KelvinLocalizedNumber(number: results.count).monospacedDigit() }
            }
        }
    }

    @ViewBuilder private func detail(_ id: UUID) -> some View {
        if let row = entry(id) {
            let isKey = row.credentialID != nil
            List {
                if busy || !message.isEmpty { status.listRowBackground(Color.clear) }
                if !row.title.isEmpty && !row.hosts.contains(row.title) {
                    Text(verbatim: row.title).font(.headline).textSelection(.disabled)
                }
                if !row.user.isEmpty {
                    Section("User") {
                        Button { copy(id, password: false) } label: {
                            HStack {
                                Text(verbatim: row.user).foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Image(systemName: "doc.on.doc").accessibilityHidden(true)
                            }.frame(minHeight: KelvinDesign.target)
                        }.accessibilityHint(t("Copy securely")).accessibilityIdentifier("kelvin.autofill.copyUser")
                    }
                }
                if !isKey {
                    passwordActions(row)
                }
                Section(t("Website")) {
                    if row.hosts.isEmpty { Text(t("No suggestions")).foregroundStyle(.secondary) }
                    ForEach(row.hosts, id: \.self) { host in Text(verbatim: host) }
                }
                if removedBackup == id {
                    if message.isEmpty {
                        Text(t("The iCloud copy was deleted. Retry removal from this iPhone."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else if row.backupID != nil {
                    Label(t("An encrypted copy remains in iCloud if you delete from this iPhone only."), systemImage: "icloud")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if row.deviceBound == true {
                    Label(t("No backup. Keep another way to sign in."), systemImage: "iphone")
                        .font(.footnote).foregroundStyle(.secondary)
                } else { help.listRowBackground(Color.clear) }
                Section {
                    Button("Delete", role: .destructive) {
                        conceal()
                        removing = id
                    }
                    .accessibilityIdentifier("kelvin.autofill.delete")
                    .confirmationDialog(t("Delete from Kelvin on iPhone?"), isPresented: Binding(
                        get: { removing == id }, set: { if !$0 { removing = nil } }
                    ), titleVisibility: .visible) {
                        if row.backupID != nil && removedBackup != id && !state.session.isLocal {
                            Button(t("Delete from iPhone only"), role: .destructive) { deleteEntry(id) }
                            Button(t("Delete from iPhone and iCloud"), role: .destructive) { deleteEntry(id, cloud: true) }
                        } else {
                            Button(t("Delete"), role: .destructive) { deleteEntry(id) }
                        }
                        Button(t("Cancel"), role: .cancel) {}
                    } message: {
                        if row.backupID != nil && removedBackup != id {
                            Text(t("An encrypted copy remains in iCloud if you delete from this iPhone only."))
                        } else if isKey {
                            Text(t("Check that you can sign in another way. Deleting this passkey from this iPhone cannot be undone."))
                        } else { Text(t("On this device")) }
                    }
                }
            }
            .privacySensitive().disabled(busy)
            .navigationBarBackButtonHidden(busy)
            .navigationTitle(t(isKey ? "Passkey" : "Password"))
            .navigationBarTitleDisplayMode(.inline)
            .onScrollPhaseChange { _, phase in if phase == .interacting { conceal(); timer = UUID() } }
            .toolbar {
                if !isKey {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Edit") { beginEditing(row) }.disabled(busy)
                            .accessibilityIdentifier("kelvin.autofill.edit")
                    }
                }
            }
            .onDisappear { conceal() }
        } else {
            Text(t("The list changed. Reopen the entry and try again."))
        }
    }

    private func passwordActions(_ row: DeviceLogin) -> some View {
        let visible = selected == row.id && mayReveal
        return Section("Password") {
            Button { copy(row.id, password: true) } label: {
                Label(t("Copy securely"), systemImage: "doc.on.doc")
                    .frame(minHeight: KelvinDesign.target)
            }.accessibilityIdentifier("kelvin.autofill.copyPassword")
            Button { toggleReveal(row.id) } label: {
                Label(t(visible ? "Hide" : "Show for 15 seconds"), systemImage: visible ? "eye.slash" : "eye")
                    .frame(minHeight: KelvinDesign.target)
            }.accessibilityIdentifier("kelvin.autofill.reveal")
            if visible, let value = row.password {
                Text(verbatim: value).font(.body.monospaced()).privacySensitive()
                    .accessibilityHidden(true).transition(.identity)
                    .transaction { $0.animation = nil; $0.disablesAnimations = true }
                    .onDisappear { [id = row.id] in if selected == id { conceal() } }
            }
        }
    }
    private func copy(_ id: UUID, password: Bool) {
        guard mayReveal else { return }
        run {
            try await verifyRevision()
            guard path.last == .detail(id), let match = entry(id),
                  let value = (password ? match.password : match.user), !value.isEmpty else { throw LoginFailure.denied }
            if password { KelvinPasteGuard.shared.remember(value) }
            let board = UIPasteboard.general
            let revision = board.changeCount
            board.setItems([[UTType.utf8PlainText.identifier: value]],
                           options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(30)])
            guard board.changeCount != revision else { throw LoginFailure.unavailable }
            message = t("Copied locally for 30 seconds")
            KelvinHaptics.soft()
        }
    }
    private func deleteEntry(_ id: UUID, cloud: Bool = false) {
        guard authorized, path.last == .detail(id) else { return }
        removing = nil
        run {
            var next = archive
            guard let position = index?.position(id, in: next) else { throw LoginFailure.changed }
            if cloud {
                guard !state.session.isLocal, next.entries[position].backupID != nil else { throw LoginFailure.denied }
                try await verifyRevision()
                try await KelvinPasskeyBackup.delete(next.entries[position], scope: scope)
                try await active()
                removedBackup = id
            }
            next.entries.remove(at: position)
            do { try await commit(next) }
            catch {
                guard removedBackup == id, authorized else { throw error }
                try await reloadIfChanged()
                message = t("The iCloud copy was deleted. Retry removal from this iPhone.")
                KelvinHaptics.error()
                return
            }
            removedBackup = nil
            path.removeAll()
            KelvinHaptics.success()
            try await refresh()
        }
    }
    private func beginAdding() {
        guard mayReveal, path.isEmpty else { return }
        conceal(); resetEditor(); message = ""
        path.append(.editor(nil))
    }
    private func beginEditing(_ row: DeviceLogin) {
        guard mayReveal, row.password != nil, path.last == .detail(row.id) else { return }
        conceal(); resetEditor(); message = ""
        site = row.hosts.first ?? ""
        aliases = Array(row.hosts.dropFirst())
        user = row.user
        path.append(.editor(row.id))
    }
    private func conceal() {
        guard selected != nil else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { selected = nil }
    }
    private func toggleReveal(_ id: UUID) {
        guard selected != id, mayReveal else { conceal(); return }
        run {
            try await verifyRevision()
            guard path.last == .detail(id), authorized else { throw LoginFailure.denied }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { selected = id }
            KelvinHaptics.soft()
        }
    }
    private func edited(_ binding: Binding<String>) -> Binding<String> {
        Binding(get: { binding.wrappedValue }, set: { value in
            guard authorized, !busy, !staleForm else { return }
            timer = UUID()
            if adding { dirty = true; message = "" }
            binding.wrappedValue = value
        })
    }

    private var editorHosts: [String]? {
        var hosts = [String]()
        for raw in [site] + aliases {
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let host = LoginForm.host(raw), !hosts.contains(host) else { return nil }
            hosts.append(host)
        }
        return hosts.sorted()
    }
    private var canSave: Bool {
        guard case .editor(let id) = path.last, !staleForm, dirty,
              let hosts = editorHosts, user.utf8.count <= 4096, secret.utf8.count <= 8192 else { return false }
        if let id {
            return !hosts.isEmpty || entry(id)?.hosts.isEmpty == true
        }
        return !hosts.isEmpty && (source != nil || !secret.isEmpty)
    }
    private func manual(_ id: UUID?) -> some View {
        Form {
            if !message.isEmpty { status }
            if id == nil { copyFromVault }
            Section {
                TextField(String("example.com"), text: edited($site))
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($field, equals: .site).submitLabel(.next).onSubmit { field = .username }
                    .accessibilityLabel(t("Website")).accessibilityIdentifier("kelvin.autofill.site")
                ForEach(aliases.indices, id: \.self) { position in
                    TextField(String("example.com"), text: edited(Binding(get: {
                        aliases.indices.contains(position) ? aliases[position] : ""
                    }, set: { input in
                        if aliases.indices.contains(position) { aliases[position] = input }
                    })))
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel(t("Website"))
                }
            } header: { Text(t("Website")) }
            footer: {
                if editorHosts == nil { Text(t("Enter a domain or an HTTPS address.")) }
                else if let host = LoginForm.host(site), site != host { Text(verbatim: host) }
            }
            Section {
                TextField("Username (optional)", text: edited($user))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($field, equals: .username).submitLabel(source == nil ? .next : .done)
                    .onSubmit { field = source == nil ? .password : nil }
                    .accessibilityIdentifier("kelvin.autofill.username")
                if source == nil {
                    SecureField("Password", text: edited($secret)).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($field, equals: .password).submitLabel(.done).onSubmit { field = nil }
                        .accessibilityIdentifier("kelvin.autofill.password")
                } else {
                    Button(t("Cancel copy")) { source = nil; sourceSpace = nil; user = "" }
                }
            } footer: {
                if source != nil { Text(t("Independent copy. Verify the domain before saving.")) }
                else if id != nil { Text(t("Leave blank to keep the current password.")) }
                else { help }
            }
        }
        .privacySensitive().disabled(busy || staleForm)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(t(id == nil ? "Add password" : "Edit"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(busy || dirty)
        .toolbar {
            if dirty && !busy {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { discard = true }
                        .confirmationDialog("Discard changes?", isPresented: $discard, titleVisibility: .visible) {
                            Button("Discard changes", role: .destructive) { path.removeLast() }
                            Button("Cancel", role: .cancel) {}
                        }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView() }
                else {
                    Button("Save") { savePassword() }
                        .accessibilityIdentifier("kelvin.autofill.save")
                        .disabled(!canSave)
                }
            }
        }
        .onAppear { field = .site }
    }

    @ViewBuilder private var copyFromVault: some View {
        if let w = state.workspace, let snapshot = state.visibleVaultBrowseSnapshot(workspace: w) {
            let candidates = snapshot.items.filter { $0.kind == .password && $0.fields.count <= 1 }
            if !candidates.isEmpty {
                Menu(t("Copy from Vault")) {
                    ForEach(candidates) { item in
                        Button(item.title + " · " + item.username) {
                            guard authorized, !busy else { return }
                            source = item.id; sourceSpace = w; user = item.username; secret = ""; site = ""
                            dirty = true; timer = UUID(); field = .site
                        }
                    }
                }
            }
        }
    }

    private func savePassword() {
        guard case .editor(let id) = path.last, authorized, !busy, canSave, let hosts = editorHosts else { return }
        field = nil
        run {
            var next = archive
            if let id {
                guard let position = index?.position(id, in: next),
                      let oldPassword = next.entries[position].password else { throw LoginFailure.changed }
                let old = next.entries[position]
                let title = old.hosts.contains(old.title) ? hosts.first ?? old.title : old.title
                let replacement = DeviceLogin(id: id, user: user, hosts: hosts, title: title,
                                              password: secret.isEmpty ? oldPassword : secret)
                guard replacement.isValid else { throw LoginFailure.denied }
                guard !LoginForm.overlaps(replacement, in: next.entries) else {
                    message = t("Already saved for this website and username. Edit that password instead.")
                    return
                }
                next.entries[position] = replacement
            } else {
                var value = secret
                if let source {
                    guard let w = sourceSpace, w == state.workspace else { throw LoginFailure.denied }
                    value = try await state.revealVaultItem(source, workspace: w)
                    try await active()
                }
                guard !value.isEmpty, let host = hosts.first, path.last == .editor(nil) else { throw LoginFailure.denied }
                let login = DeviceLogin(user: user, hosts: hosts, title: host, password: value)
                guard login.isValid else { throw LoginFailure.denied }
                guard next.insert(login) else {
                    message = t("This password is already saved for this site and username.")
                    return
                }
                guard !LoginForm.overlaps(login, in: next.entries) else {
                    message = t("Already saved for this website and username. Edit that password instead.")
                    return
                }
            }
            try await commit(next)
            if !secret.isEmpty { KelvinPasteGuard.shared.remember(secret) }
            KelvinHaptics.success()
            resetEditor()
            if path.last == .editor(id) { path.removeLast() }
            filter = .all; search = ""
            try await refresh()
        }
    }
    private func resetEditor() {
        field = nil; source = nil; sourceSpace = nil
        site = ""; aliases = []; user = ""; secret = ""
        dirty = false; discard = false; staleForm = false
    }
    private func lock() {
        conceal()
        operation?.cancel(); operation = nil
        alive = false; key = nil; archive = LoginArchive(); selected = nil; removing = nil
        index = nil; results = []; renderedQuery = nil; epoch = nil; scopeAtUnlock = nil
        report = nil; recovery = nil; removedBackup = nil
        message = ""; choosingSettings = false; showImportHelp = false
        resetEditor(); path = []; search = ""
    }
    private func run(importingSelection: Bool = false, _ work: @escaping @MainActor () async throws -> Void) {
        guard alive, !busy, phase == .active else { return }
        conceal()
        busy = true; timer = UUID(); message = ""
        operation = Task { @MainActor in
            defer {
                busy = false; operation = nil
                if alive { timer = UUID() }
            }
            guard alive, !Task.isCancelled else { return }
            do { try await work() }
            catch LoginFailure.cancelled { return }
            catch is CancellationError { return }
            catch LoginFailure.changed {
                guard alive, !Task.isCancelled else { return }
                if adding { staleForm = true; field = nil }
                else if key != nil {
                    do { try await reloadIfChanged() }
                    catch { lock(); dismiss(); return }
                }
                guard alive else { return }
                message = t("The list changed. Reopen the entry and try again.")
                KelvinHaptics.error()
            }
            catch {
                guard alive, !Task.isCancelled else { return }
                KelvinHaptics.error()
                if adding {
                    message = t("Unable to save protected entry.")
                } else if importingSelection && consumed && report == nil {
                    message = t("Operation incomplete. To retry an import, start in Passwords.")
                } else {
                    message = t("Operation not authorized or unavailable")
                }
            }
        }
    }
    private func active() async throws {
        try Task.checkCancellation()
        guard let epoch, scopeAtUnlock == scope else { throw LoginFailure.denied }
        try await state.awaitActiveAfterAuthentication(epoch)
        try Task.checkCancellation()
        guard alive, self.epoch == epoch, scopeAtUnlock == scope else { throw LoginFailure.denied }
        try state.checkTransfer(epoch)
    }
    private func open() async throws {
        let accountScope = scope
        epoch = state.vaultAuthorizationEpoch
        scopeAtUnlock = accountScope
        try await state.authorizeVaultAccess()
        try await active()
        let unlocked = try await DeviceLogins.unlock(accountScope, create: true)
        try await active()
        let snapshot = try await DeviceLogins.load(accountScope, key: unlocked)
        try await install(snapshot)
        key = unlocked
        try await refresh()
    }
    private func commit(_ next: LoginArchive) async throws {
        try await active()
        guard let key, next.revision == archive.revision else { throw LoginFailure.changed }
        let updated = try await DeviceLogins.commit(next, scope: scope, key: key)
        try await install(updated)
    }
    private func install(_ snapshot: LoginArchive) async throws {
        let projection = try await KelvinBackground.run { try LoginSearchIndex(snapshot) }
        try await active()
        index = projection
        archive = snapshot
        renderedQuery = nil
        if let route = path.last, case .detail(let id) = route,
           projection.position(id, in: snapshot) == nil { path = [] }
    }
    private func verifyRevision() async throws {
        try await active()
        guard key != nil else { throw LoginFailure.denied }
        try await DeviceLogins.checkVersion(archive, scope: scope)
        try await active()
    }
    private func reloadIfChanged() async throws {
        try await active()
        guard let key else { throw LoginFailure.denied }
        let latest = try await DeviceLogins.newerSnapshot(than: archive, scope: scope, key: key)
        try await active()
        if let latest {
            try await install(latest)
            needsRefresh = !paused
        }
    }
    private func refresh(force: Bool = false) async throws {
        let available = await ASCredentialIdentityStore.shared.state()
        try await active()
        guard !paused, let key else { return }
        enabled = available.isEnabled
        if enabled {
            do {
                try await DeviceLogins.publish(archive, scope: scope, key: key, cloudAllowed: !state.session.isLocal, force: force)
                try await active()
                guard !paused else { return }
                needsRefresh = false
            } catch {
                guard alive, !Task.isCancelled, !paused else { return }
                needsRefresh = true
                message = t("Suggestions could not be refreshed. Try again.")
            }
        } else {
            needsRefresh = !DeviceLogins.disable()
            if needsRefresh { message = t("Suggestions could not be refreshed. Try again.") }
        }
    }
}
