import SwiftUI
import UniformTypeIdentifiers
import PDFKit
import UIKit

@MainActor struct VaultItemSections: View {
    @Environment(\.locale) private var locale
    @ObservedObject var state: AppState
    let workspace: UUID
    var request: VaultIntent? = nil
    var entryCategory: KelvinVaultCategory? = nil
    var onAddCredential: (() -> Void)? = nil
    var rootDashboard = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var items: [VaultItemSummary] = []
    @State private var title = ""
    @State private var username = ""
    @State private var secret = ""
    @State private var notice = ""
    @State private var kind: VaultItem.Kind = .password
    @State private var revealed: String?
    @State private var revealID: UUID?
    @State private var generation = UUID()
    @State private var timer: Task<Void,Never>?
    @State private var deleting: VaultItemSummary?
    @State private var busy = false
    @State private var adding = false
    @State private var filter: VaultItem.Kind?
    @State private var unlocked = false
    @State private var unlocking = false
    @State private var didRequestEntry = false
    @State private var search = ""
    @State private var editingMetadata: VaultItemSummary?
    @State private var semanticIDs: Set<UUID>?
    @State private var semanticNotice = ""
    @State private var semanticJob: Task<Void, Never>?
    @State private var documents: [VaultDocumentSummary] = []
    @State private var documentFilter = false
    @State private var documentCategory: VaultDocumentCategory?
    @State private var importingDocument = false
    @State private var previewDocument: VaultDocument?
    @State private var deletingDocument: VaultDocumentSummary?
    private func label(_ k: VaultItem.Kind) -> String { switch k { case .password: return "Passwords"; case .secureNote: return "Secure notes"; case .apiKey: return "Access keys" } }
    private func symbol(_ k: VaultItem.Kind) -> String { switch k { case .password: return "lock"; case .secureNote: return "note.text"; case .apiKey: return "key" } }
    private var searchQuery: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func localMatch(_ item: VaultItemSummary) -> Bool {
        if searchQuery.isEmpty { return true }
        let metadata = [item.title, item.serviceName ?? "", item.projectName ?? "", item.purpose ?? "", label(item.kind)] + item.fields.map(\.label)
        return LocalVaultIntelligence.score(searchQuery, metadata) > 0
    }
    private var addMenu: some View {
        Menu {
            Button { startAdding(.password) } label: { Label("Password", systemImage: "lock") }
            Button { startAdding(.secureNote) } label: { Label("Secure note", systemImage: "note.text") }
            Button { startAdding(.apiKey) } label: { Label("Access key", systemImage: "key") }
            Button { importingDocument = true } label: { Label("Document", systemImage: "doc.text") }
        } label: {
            Image(systemName: "plus").font(.system(size: 22, weight: .medium))
                .accessibilityLabel("Add protected item")
        }.disabled(!unlocked || busy || state.busy)
    }
    private func startAdding(_ selected: VaultItem.Kind) {
        guard unlocked, !busy else { return }
        title = ""; username = ""; secret = ""; kind = selected; adding = true
    }
    private func categoryTile(_ category: KelvinVaultCategory, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: category.symbol).font(.title2.weight(.medium)).foregroundStyle(category.color)
                    Spacer()
                    KelvinLocalizedNumber(number: count).font(.headline).monospacedDigit()
                }
                Text(LocalizedStringKey(category.title)).font(.subheadline.weight(.medium))
                    .lineLimit(2).frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)
            }.foregroundStyle(.primary)
                .padding(16).frame(maxWidth: .infinity, minHeight: 106, alignment: .topLeading)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous).strokeBorder(selected ? Color.primary.opacity(0.5) : Color.clear, lineWidth: 1) }
                .contentShape(RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !unlocked && !state.vaultFaceIDEnabled {
                if notice.isEmpty { ProgressView().frame(maxWidth: .infinity).padding() } else { Button("Retry sync") { unlockEntry() }.kelvinGlass().disabled(unlocking) }
            } else if !unlocked {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "lock.shield").font(.system(size: 34, weight: .medium)).foregroundStyle(Color.accentColor)
                    Text(LocalizedStringKey(entryCategory?.title ?? "Private Vault")).font(.title.weight(.semibold))
                    Text("Your Vault is locked").font(.subheadline).foregroundStyle(.secondary)
                    KelvinPrimaryButton(title: "Unlock Vault") { unlockEntry() }.disabled(unlocking)
                    if unlocking { ProgressView().frame(maxWidth: .infinity) }
                }.kelvinCard()
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(KelvinVaultCategory.allCases, id: \.self) { category in
                        KelvinVaultCategoryTile(category: category) { unlockCategory(category) }.disabled(unlocking)
                    }
                }
            } else {
                KelvinGlassSearch(prompt: KelvinLanguage.text("Search Vault", locale: locale), text: $search) { semanticSearch() }
                if !searchQuery.isEmpty && !documentFilter && semanticJob == nil {
                    Text("Search runs on your device, without ChatGPT.").font(.caption).foregroundStyle(.secondary)
                }
                if semanticJob != nil || !semanticNotice.isEmpty {
                    HStack {
                        if semanticJob != nil { ProgressView().controlSize(.small) }
                        Text(semanticNotice).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if semanticJob != nil { Button("Cancel") { semanticJob?.cancel(); semanticJob = nil; semanticIDs = nil; semanticNotice = "" }.font(.caption) }
                    }
                }
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Image(systemName: "shield.checkered").font(.title2)
                        Spacer()
                        Label(LocalizedStringKey(state.vaultCloudEnabled ? "Encrypted Vault" : "On device"), systemImage: "lock.fill").font(.caption)
                    }
                    Text("Only yours.").font(.title2.weight(.semibold))
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        KelvinLocalizedNumber(number: items.count + documents.count).font(.title.weight(.semibold)).monospacedDigit()
                        Text("Items").font(.caption).foregroundStyle(.secondary)
                        Spacer()

                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.white).environment(\.colorScheme, .dark)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous))
                    .accessibilityIdentifier("kelvin.vault.summary")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    categoryTile(.passwords, count: items.filter { $0.kind == .password }.count, selected: !documentFilter && filter == .password) { documentFilter = false; filter = filter == .password ? nil : .password }
                    categoryTile(.notes, count: items.filter { $0.kind == .secureNote }.count, selected: !documentFilter && filter == .secureNote) { documentFilter = false; filter = filter == .secureNote ? nil : .secureNote }
                    categoryTile(.accessKeys, count: items.filter { $0.kind == .apiKey }.count, selected: !documentFilter && filter == .apiKey) { documentFilter = false; filter = filter == .apiKey ? nil : .apiKey }
                    categoryTile(.documents, count: documents.count, selected: documentFilter) { filter = nil; documentFilter.toggle() }
                }
                HStack {
                    Text(LocalizedStringKey(documentFilter ? "Documents" : filter.map(label) ?? "Recent items")).font(.title3.weight(.semibold))
                    Spacer()
                    if !rootDashboard { addMenu }
                }
                let visible = items.filter { !documentFilter && (filter == nil || $0.kind == filter) && (semanticIDs?.contains($0.id) ?? localMatch($0)) }
                if documentFilter {
                    Picker("Category", selection: $documentCategory) {
                        Text("All files").tag(Optional<VaultDocumentCategory>.none)
                        ForEach(VaultDocumentCategory.allCases, id: \.self) { category in Text(KelvinLanguage.text(category.rawValue.capitalized, locale: locale)).tag(Optional(category)) }
                    }.pickerStyle(.menu)
                }
                let visibleDocuments = documents.filter { (documentFilter || filter == nil) && $0.matches(searchQuery) && (!documentFilter || documentCategory == nil || $0.resolvedCategory == documentCategory) }
                if visible.isEmpty && visibleDocuments.isEmpty && semanticJob == nil {
                    VStack(spacing: 8) {
                        Image(systemName: searchQuery.isEmpty ? "lock.shield" : "magnifyingglass").font(.title2).foregroundStyle(.tertiary)
                        Text(LocalizedStringKey(searchQuery.isEmpty ? "No protected items here yet." : "No matching protected items.")).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity).padding(.vertical, 16)
                }
                ForEach(visible) { item in
                    SecureVaultNativeCard(state: state, item: item)
                        .contextMenu { Button("Edit") { editingMetadata = item }; Button("Delete", role: .destructive) { deleting = item } }
                }
                if documentFilter || filter == nil {
                    ForEach(visibleDocuments) { document in
                        HStack(spacing: 10) {
                            Button { openDocument(document) } label: { HStack { Image(systemName: "doc.text").font(.title2); VStack(alignment: .leading, spacing: 4) { Text(document.cardTitle ?? document.title).font(.headline); Text(document.title).font(.caption).foregroundStyle(.secondary); KelvinLocalizedByteCount(bytes: Int64(document.byteCount)).font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "lock").font(.caption) } }.buttonStyle(.plain).disabled(busy)
                            Button { deletingDocument = document } label: { Image(systemName: "trash").font(.body).frame(width: 44, height: 44) }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Delete").disabled(busy)
                        }.kelvinCard()
                    }
                }
            }
            if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary) }
        }
        .toolbar {
            if rootDashboard && unlocked {
                ToolbarItem(placement: .topBarTrailing) { addMenu }
            }
        }
        .task {
            if !didRequestEntry { didRequestEntry = true; if !state.vaultFaceIDEnabled || state.vaultAuthorized || entryCategory != nil { unlockEntry() } }
        }
        .sheet(isPresented: $adding, onDismiss: { secret = ""; username = ""; title = "" }) {
            NavigationStack { Form {
                Section { KelvinChoiceField(title: "Type", symbol: "square.stack", selection: $kind, options: VaultItem.Kind.allCases.map { ($0, label($0)) }); TextField("Name",text:$title); TextField("Username (optional)",text:$username).textInputAutocapitalization(.never).autocorrectionDisabled(); SecureField("Secret",text:$secret).textInputAutocapitalization(.never).autocorrectionDisabled() }
                Section { Text("This entry stays in the local Keychain. You can enable app entry protection in Privacy settings.").font(.footnote).foregroundStyle(.secondary) }
            }.navigationTitle("Protected item").navigationBarTitleDisplayMode(.inline).toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { adding = false }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { let t = title,u = username,s = secret,k = kind; secret = ""; perform { try await state.addVaultItem(workspace:workspace,kind:k,title:t,username:u,secret:s); adding = false } }.disabled(title.isEmpty || secret.isEmpty || busy) }
            }.interactiveDismissDisabled(busy) }
        }
        
        .sheet(item: $editingMetadata) { item in
            KelvinVaultMetadataEditor(state: state, item: item) { Task { await reload() } }
        }
        .fileImporter(isPresented: $importingDocument, allowedContentTypes: [.item]) { result in
            do {
                let url = try result.get(); let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
                let bytes = try file.read(upToCount: VaultDocument.maximumBytes + 1) ?? Data()
                let document = try VaultDocument(workspace: workspace, title: url.lastPathComponent, mediaType: type, bytes: bytes)
                guard unlocked else { return }; perform { try await state.addVaultDocument(document) }
            } catch { notice = "Choose a file under 50 MB." }
        }
        .fullScreenCover(item: $previewDocument) { document in KelvinPassDocumentViewer(document: document) }
        .confirmationDialog("Delete this private document?", isPresented: Binding(get: { deletingDocument != nil }, set: { if !$0 { deletingDocument = nil } })) {
            Button("Delete", role: .destructive) { if let document = deletingDocument { perform { try await state.removeVaultDocument(document.id, workspace: workspace) } }; deletingDocument = nil }
            Button("Cancel", role: .cancel) { deletingDocument = nil }
        }
        .onChange(of:scenePhase) { _, phase in if phase == .background { lockVault(); secret = "" } else if phase == .active { if !state.vaultFaceIDEnabled || state.vaultAuthorized { unlockEntry() } } else if phase != .active { if revealed != nil { hide() }; previewDocument = nil } }
        .onChange(of: state.vaultFaceIDEnabled) { _, enabled in lockVault(); if !enabled { unlockEntry() } }
        .onChange(of: state.vaultAuthorized) { _, allowed in if !allowed && state.vaultFaceIDEnabled { lockVault() } }
        .onChange(of: search) { _, _ in semanticJob?.cancel(); semanticJob = nil; semanticIDs = nil; semanticNotice = "" }
        .onChange(of: documentFilter) { _, _ in search = ""; semanticJob?.cancel(); semanticJob = nil; semanticIDs = nil; semanticNotice = "" }
        .onChange(of: filter) { _, _ in semanticJob?.cancel(); semanticJob = nil; semanticIDs = nil; semanticNotice = "" }
        .onChange(of: state.vaultDocumentGeneration) { _, _ in if unlocked { Task { await reload() } } }
        .onChange(of: state.vaultCloudGeneration) { _, _ in if unlocked { hide(); Task { await reload() } } }
        .onDisappear { lockVault(); secret = ""; didRequestEntry = false }
        .confirmationDialog("Delete protected item?",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }})) {
            Button("Delete",role:.destructive) { if let item = deleting { hide(); perform { try await state.removeVaultItem(item.id,workspace:workspace) } }; deleting = nil }
            Button("Cancel",role:.cancel) { deleting = nil }
        }
    }
    private func unlockEntry() {
        if let entryCategory { unlockCategory(entryCategory) } else { unlock() }
    }
    private func unlockCategory(_ category: KelvinVaultCategory) {
        switch category {
        case .passwords: unlock(preferred: .password)
        case .accessKeys: unlock(preferred: .apiKey)
        case .notes: unlock(preferred: .secureNote)
        case .documents: unlock(documents: true)
        }
    }
    private func unlock(preferred: VaultItem.Kind? = nil, documents showDocuments: Bool = false) {
        guard !unlocking, !unlocked else { return }
        unlocking = true; notice = ""; let attempt = UUID(); generation = attempt
        Task {
            defer { if generation == attempt { unlocking = false } }
            do {
                try await state.authorizeVaultAccess()
                guard generation == attempt, scenePhase == .active, state.workspace == workspace else { return }
                unlocked = true; filter = preferred; documentFilter = showDocuments
                await reload()
                if unlocked, generation == attempt { applyRequest() }
            } catch { if generation == attempt { notice = "Authentication was not completed." } }
        }
    }
    private func applyRequest() {
        switch request {
        case .savePassword: kind = .password; filter = .password; adding = true
        case .saveAccess: kind = .apiKey; filter = .apiKey; adding = true
        case .saveNote: kind = .secureNote; filter = .secureNote; adding = true
        case .saveDocument: documentFilter = true; filter = nil; importingDocument = true
        case .browse, nil: break
        }
    }
    private func reload() async { do { items = try await state.listVaultItems(workspace:workspace); documents = try state.listVaultDocuments(workspace: workspace); if !unlocked { items = []; documents = [] } } catch { notice = "Vault unavailable" } }
    private func semanticSearch() {
        guard semanticJob == nil, unlocked, !documentFilter, !state.busy, !items.isEmpty else { return }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        semanticIDs = nil; semanticNotice = KelvinLanguage.text("Searching Vault by meaning…")
        semanticJob = Task { @MainActor in
            do {
                let result = try await state.searchVaultCards(query, workspace: workspace, model: nil, persist: false)
                try Task.checkCancellation()
                guard unlocked, scenePhase == .active, search.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                semanticIDs = Set(result.map(\.id)); semanticNotice = result.isEmpty ? KelvinLanguage.text("No precise match. Describe the credential more specifically.") : ""
                semanticJob = nil
            } catch {
                if !Task.isCancelled { semanticNotice = KelvinLanguage.text("Request blocked or failed. Check your text and connection."); semanticJob = nil }
            }
        }
    }
    private func lockVault() { semanticJob?.cancel(); semanticJob = nil; semanticIDs = nil; semanticNotice = ""; editingMetadata = nil; unlocked = false; unlocking = false; items = []; documents = []; previewDocument = nil; search = ""; hide() }
    private func hide() { generation = UUID(); timer?.cancel(); timer = nil; revealed = nil; revealID = nil }
    private func perform(_ operation:@escaping @MainActor () async throws -> Void) { busy = true; Task { defer {busy = false}; do {try await operation(); notice = ""; await reload()} catch {notice = "Operation not authorized or unavailable"} } }
    private func openDocument(_ document: VaultDocumentSummary) {
        hide(); let request = generation
        perform { let result = try await state.revealVaultDocument(document.id, workspace: workspace); guard unlocked, generation == request, scenePhase == .active, state.workspace == workspace else { return }; previewDocument = result }
    }
    private func reveal(_ item:VaultItemSummary) {
        hide(); let request = generation
        perform {
            let value = try await state.revealVaultItem(item.id,workspace:workspace)
            guard unlocked, generation == request, scenePhase == .active, state.workspace == workspace else { return }
            revealed = value; revealID = item.id
            timer = Task { try? await Task.sleep(nanoseconds:30_000_000_000); if !Task.isCancelled, generation == request { hide() } }
        }
    }
}

private struct KelvinVaultPDF: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView { let view = PDFView(); view.autoScales = true; view.document = PDFDocument(data: data); return view }
    func updateUIView(_ view: PDFView, context: Context) { if view.document == nil { view.document = PDFDocument(data: data) } }
    static func dismantleUIView(_ uiView: PDFView, coordinator: ()) { uiView.document = nil }
}

@MainActor struct VaultIntentSheet: View {
    @ObservedObject var state: AppState
    let workspace: UUID
    let intent: VaultIntent
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack { ScrollView { VStack(alignment: .leading, spacing: 16) {
            Text("This request stays on your device. Enter protected information here, never in a chat.").font(.subheadline).foregroundStyle(.secondary)
            VaultItemSections(state: state, workspace: workspace, request: intent)
        }.padding(20) }.navigationTitle("Private Vault").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } } }.privacySensitive()
    }
}

// MARK: - Native secure chat attachments (never part of ComposerSubmission or cloud memory)
import PhotosUI
import Vision

@MainActor final class SecureVaultFlow: ObservableObject {
    @Published var fields: [VaultSecretField] = []
    @Published var hint = ""
    @Published var capture = false
    @Published var openPhoto = false
    func clearDraft() { fields = []; hint = ""; capture = false; openPhoto = false }
    func reset() { clearDraft() }
}

// A transcript row holds only IDs; it resolves the current metadata from this account's Vault.
@MainActor struct SecureVaultMessageCards: View {
    @ObservedObject var state: AppState
    let message: Message
    var compact = false
    var body: some View {
        if let count = message.protectedAttachmentCount, count > 0 {
            HStack { Spacer(); Label("Protected attachment", systemImage: "lock.shield.fill"); KelvinLocalizedNumber(number: count).font(.caption.monospacedDigit()) }
                .font(.caption).foregroundStyle(.secondary)
        }
        if let workspace = state.workspace {
            ForEach(message.vaultCardIDs ?? [], id: \.self) { id in
                if let item = state.vaultCardSummary(id, workspace: workspace) {
                    SecureVaultNativeCard(state: state, item: item, compact: compact).id(id)
                } else {
                    Label("Protected card unavailable — restore or unlock your Vault", systemImage: "lock.shield")
                        .font(.caption).foregroundStyle(.secondary).kelvinCard()
                }
            }
        }
    }
}

@MainActor struct SecureVaultAttachmentChip: View {
    @ObservedObject var flow: SecureVaultFlow
    var body: some View {
        if !flow.fields.isEmpty {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield.fill")
                Button { flow.capture = true } label: { VStack(alignment: .leading) { Text("Protected attachment").font(.subheadline.weight(.semibold)); HStack(spacing: 4) { KelvinLocalizedNumber(number: flow.fields.count); Text(verbatim: "·"); Text("Hidden values") }.font(.caption).foregroundStyle(.secondary) } }.buttonStyle(.plain)
                Spacer()
                Button { flow.clearDraft() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("Remove protected attachment")
            }.padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 18)).padding(.horizontal, 20)
        }
    }
}

@MainActor struct SecureVaultNativeCard: View {
    @ObservedObject var state: AppState
    let item: VaultItemSummary
    var compact = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var owner = UUID()
    @State private var window = VaultRevealWindow()
    @State private var value: String?
    @State private var task: Task<Void,Never>?
    @State private var timeout: Task<Void,Never>?
    @State private var copyFeedback: Task<Void,Never>?
    @State private var copied = false
    @State private var notice = false
    private var accent: Color { KelvinDesign.adaptive(0x7948C5, 0xB99AF5) }
    private var accessible: Bool {
        phase == .active && state.vaultAuthorized && state.workspace == item.workspaceID && !state.sessionExpired && UIApplication.shared.isProtectedDataAvailable
    }
    private var symbol: String {
        if item.kind == .apiKey { return "key.fill" }
        if item.kind == .secureNote { return "note.text" }
        return "person.crop.circle.badge.checkmark"
    }
    private func revealed(_ field: UUID) -> Bool {
        accessible && state.vaultRevealOwner == owner && value != nil && window.permits(field)
    }
    var body: some View {
        cardLifecycle
    }
    private var cardContent: some View {
        Group {
            if accessible {
                VStack(alignment: .leading, spacing: compact ? 8 : 12) {
                    HStack(spacing: 10) {
                        Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(accent)
                            .frame(width: 40, height: 40).background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                            let subtitle = [item.serviceName ?? "", item.projectName ?? ""].filter { !$0.isEmpty && $0 != item.title }.joined(separator: " · ")
                            if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "lock.shield.fill").font(.caption).foregroundStyle(accent).accessibilityHidden(true)
                    }
                    if let purpose = item.purpose, !purpose.isEmpty { Text(purpose).font(.caption).foregroundStyle(.secondary) }
                    if !item.username.isEmpty { Text(item.username).font(.subheadline).textSelection(.disabled) }
                    ForEach(item.fields) { field in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(LocalizedStringKey(field.label)).font(.caption).foregroundStyle(.secondary)
                            HStack(spacing: 0) {
                                Button { toggle(field) } label: {
                                    Text(revealed(field.id) ? (value ?? "") : "••••••••••••")
                                        .font(.system(.subheadline, design: .monospaced))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                        .padding(.leading, 10).contentShape(Rectangle()).privacySensitive()
                                }.accessibilityLabel(revealed(field.id) ? Text("Hide protected value") : Text("Reveal securely"))
                                    .accessibilityValue(Text(LocalizedStringKey(field.label)))
                                Button { toggle(field) } label: {
                                    Image(systemName: revealed(field.id) ? "eye.slash" : "eye").frame(width: 44, height: 44)
                                }.accessibilityLabel(revealed(field.id) ? Text("Hide protected value") : Text("Reveal securely"))
                                Button { copy(field) } label: {
                                    Image(systemName: copied && revealed(field.id) ? "checkmark" : "doc.on.doc")
                                        .foregroundStyle(revealed(field.id) ? accent : Color.secondary)
                                        .frame(width: 44, height: 44)
                                }.accessibilityLabel(Text("Copy securely")).disabled(!revealed(field.id))
                            }.buttonStyle(.plain).disabled(task != nil)
                                .background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                    if task != nil { ProgressView().controlSize(.small).frame(maxWidth: .infinity, alignment: .leading) }
                    if notice { Text("Operation not authorized or unavailable").font(.caption).foregroundStyle(.secondary) }
                    if copied { Label("Protected value copied", systemImage: "checkmark").font(.caption).foregroundStyle(accent) }
                    else { Label(LocalizedStringKey(state.vaultCloudEnabled ? "Protected on this device" : "Stored on this device"), systemImage: "checkmark.shield").font(.caption2).foregroundStyle(.secondary) }
                }
            } else { Label("Protected card unavailable — restore or unlock your Vault", systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary) }
        }.padding(compact ? 10 : 14).frame(maxWidth: compact ? 340 : .infinity, alignment: .leading)
            .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: compact ? 18 : 22, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: compact ? 18 : 22, style: .continuous).strokeBorder(KelvinDesign.line, lineWidth: 0.5).allowsHitTesting(false) }
            .privacySensitive()
    }
    private var cardLifecycle: some View {
        cardContent
            .onChange(of: phase) { _, phase in if phase != .active { hide() } }
            .onChange(of: state.workspace) { _, _ in hide() }
            .onChange(of: state.vaultAuthorized) { _, authorized in if !authorized { hide() } }
            .onChange(of: state.sessionExpired) { _, expired in if expired { hide() } }
            .onChange(of: state.vaultCloudGeneration) { _, _ in hide() }
            .onChange(of: item) { _, _ in hide() }
            .onChange(of: state.vaultRevealOwner) { _, current in if current != owner { hide() } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in hide() }
            .onDisappear { hide() }
    }
    private func hide() {
        // No animation on concealment: do not leave plaintext in a transition snapshot.
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { window.reset(); value = nil; copied = false; notice = false }
        task?.cancel(); task = nil; timeout?.cancel(); timeout = nil; copyFeedback?.cancel(); copyFeedback = nil
    }
    private func toggle(_ field: VaultFieldSummary) {
        if revealed(field.id) { hide(); return }
        hide(); guard accessible, UIApplication.shared.applicationState == .active else { return }
        state.claimVaultReveal(owner)
        let token = window.begin(field.id)
        task = Task { @MainActor in
            defer { if window.token == token { task = nil } }
            do {
                let secret = try await state.revealVaultField(item.id, field: field.id, workspace: item.workspaceID)
                guard !Task.isCancelled, accessible, state.vaultRevealOwner == owner, UIApplication.shared.applicationState == .active, window.complete(token) else { return }
                value = secret
                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                timeout = Task { @MainActor in
                    do { try await Task.sleep(for: .seconds(VaultRevealWindow.duration)) } catch { return }
                    if window.token == token { hide() }
                }
            } catch { if window.token == token && !Task.isCancelled { notice = true } }
        }
    }
    private func copy(_ field: VaultFieldSummary) {
        guard revealed(field.id), UIApplication.shared.applicationState == .active, let value else { hide(); return }
        // Recheck live record existence and session before exposing an already revealed value.
        guard state.vaultCardSummary(item.id, workspace: item.workspaceID)?.fields.contains(where: { $0.id == field.id }) == true else { hide(); return }
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: value]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(30)])
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let token = window.token
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { copied = true }
        copyFeedback?.cancel(); copyFeedback = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if window.token == token { copied = false }
        }
    }
}

@MainActor struct SecureVaultCapture: View {
    @ObservedObject var flow: SecureVaultFlow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var fields: [VaultSecretField] = [.init()]
    @State private var hint = ""
    @State private var photo: PhotosPickerItem?
    @State private var pickerPresented = false
    @State private var reading = false
    @State private var notice = ""
    @State private var task: Task<Void,Never>?
    private let labels = ["Password", "Client ID", "Client Secret", "API Key", "Access token", "Private key", "Recovery phrase", "Other"]
    var body: some View {
        NavigationStack {
            Form {
                Section { Text("Values are never sent to ChatGPT. Add a screenshot here, not in the regular chat.").font(.footnote).foregroundStyle(.secondary) }
                Section("Protected values") {
                    ForEach($fields) { $field in
                        VStack(alignment: .leading) {
                            KelvinChoiceField(title: "Type", symbol: "tag", selection: $field.label, options: labels.map { ($0, $0) })
                            SecureField("Secret", text: $field.value).textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                            if fields.count > 1 { Button("Remove", role: .destructive) { let id = field.id; fields.removeAll { $0.id == id } } }
                        }
                    }
                    Button { fields.append(.init()) } label: { Label("Add field", systemImage: "plus") }.disabled(fields.count >= 12)
                }
                Section("Screenshot") {
                    PhotosPicker(selection: $photo, matching: .images) { Label("Read screenshot privately", systemImage: "photo") }.disabled(reading)
                    if reading { ProgressView() }
                    if !hint.isEmpty { Text(hint).font(.caption) }
                    if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.caption).foregroundStyle(.secondary) }
                }
            }.navigationTitle("Add password").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Attach") { flow.fields = fields.filter { !$0.value.isEmpty }; flow.hint = hint; dismiss() }.disabled(reading || !fields.contains { !$0.value.isEmpty } || fields.contains { $0.value.utf8.count > 8192 }) }
                }
        }.privacySensitive()
        .photosPicker(isPresented: $pickerPresented, selection: $photo, matching: .images)
        .onAppear { if !flow.fields.isEmpty { fields = flow.fields; hint = flow.hint }; if flow.openPhoto { flow.openPhoto = false; pickerPresented = true } }
        .onChange(of: photo) { _, item in if let item { read(item) } }
        .onChange(of: phase) { _, value in if value == .background { clear(); dismiss() } }
        .onDisappear { clear() }
    }
    private func clear() { task?.cancel(); task = nil; fields = []; photo = nil; hint = "" }
    private func read(_ item: PhotosPickerItem) {
        task?.cancel(); reading = true; notice = ""
        task = Task { @MainActor in
            defer { if !Task.isCancelled { reading = false; photo = nil } }
            do {
                guard let data = try await item.loadTransferable(type: Data.self), data.count <= 25_000_000 else { throw KelvinError.invalidInput }
                let output = try await Task.detached(priority: .userInitiated) { try SecureScreenshot.read(data) }.value
                guard !Task.isCancelled else { return }
                hint = output.hint
                for value in output.fields where fields.count < 12 {
                    if fields.contains(where: { $0.value == value.value }) { continue }
                    if let index = fields.firstIndex(where: { $0.value.isEmpty && ($0.label == value.label || $0.label == "Password") }) { fields[index] = value }
                    else { fields.append(value) }
                }
                // Assign a single attached value a recognized label only when unambiguous.
                if output.labels.count == 1, fields.count == 1, fields[0].label == "Password" { fields[0].label = output.labels[0] }
                notice = "Review extracted fields. Unrecognized or masked values must be entered manually."
            } catch { if !Task.isCancelled { notice = "Screenshot could not be read privately." } }
        }
    }
}

enum SecureScreenshot {
    struct Output: Sendable { let hint: String; let labels: [String]; let fields: [VaultSecretField] }
    static func read(_ data: Data) throws -> Output {
        let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate; request.usesLanguageCorrection = false
        try VNImageRequestHandler(data: data, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let all = lines.joined(separator: "\n").lowercased()
        let services = [("app store connect", "App Store Connect"), ("google play", "Google Play"), ("google cloud", "Google Cloud"), ("cloudflare", "Cloudflare"), ("github", "GitHub"), ("google", "Google")]
        let service = services.first { all.contains($0.0) }?.1 ?? ""
        let types = [("client secret", "Client Secret"), ("client id", "Client ID"), ("api key", "API Key"), ("access token", "Access token"), ("private key", "Private key"), ("password", "Password")]
        var found: [VaultSecretField] = []; var labels: [String] = []
        for (index,line) in lines.enumerated() {
            let lower = line.lowercased()
            guard let type = types.first(where: { lower.hasPrefix($0.0) }) else { continue }
            if !labels.contains(type.1) { labels.append(type.1) }
            let suffix = String(line.dropFirst(type.0.count)).trimmingCharacters(in: CharacterSet(charactersIn: " :\t="))
            let candidate = suffix.isEmpty && index + 1 < lines.count ? lines[index+1].trimmingCharacters(in: .whitespacesAndNewlines) : suffix
            // Only auto-import unmistakable token formats; other values require explicit secure entry.
            let patterns = [#"^[A-Za-z0-9_-]+\.apps\.googleusercontent\.com$"#, #"^GOCSPX-[A-Za-z0-9_-]{10,}$"#, #"^AIza[A-Za-z0-9_-]{30,}$"#, #"^gh[pousr]_[A-Za-z0-9_]{12,}$"#]
            if patterns.contains(where: { candidate.range(of: $0, options: .regularExpression) != nil }), !found.contains(where: { $0.value == candidate }) { found.append(.init(label: type.1, value: candidate)) }
        }
        return .init(hint: ([service] + labels).filter { !$0.isEmpty }.joined(separator: " · "), labels: labels, fields: Array(found.prefix(12)))
    }
}

// This view never uses the chat composer, model broker, or cloud memory serialization.
@MainActor struct KelvinVaultCloudSettings: View {
    @ObservedObject var state: AppState
    @Environment(\.scenePhase) private var phase
    @State private var generated = ""
    @State private var entered = ""
    @State private var restoring = false
    @State private var notice = ""
    @State private var task: Task<Void, Never>?
    var body: some View {
        Form {
            Section("Secure Vault Cloud") {
                Label(LocalizedStringKey(state.vaultCloudStatus), systemImage: "lock.icloud").foregroundStyle(.secondary)
                Text("Only encrypted credentials leave this device. Your recovery code is required on a new device. Kelvin ID alone cannot decrypt the Vault.").font(.footnote)
                if state.vaultCloudEnabled {
                    Button("Sync encrypted Vault now") { Task { await state.syncVaultCloud() } }.disabled(state.vaultCloudBusy)
                } else {
                    Button("Enable encrypted Vault") { generated = KelvinVaultCrypto.recoveryCode(); entered = ""; restoring = false; notice = "" }.disabled(state.vaultCloudBusy || task != nil)
                }
                Button("Restore with recovery code") { generated = ""; entered = ""; restoring = true; notice = "" }.disabled(state.vaultCloudBusy || task != nil)
                if state.vaultCloudBusy { ProgressView() }
            }
            if !generated.isEmpty || restoring {
                Section(LocalizedStringKey(restoring ? "Restore encrypted Vault" : "Save your recovery code")) {
                    if !generated.isEmpty {
                        Text(verbatim: generated).environment(\.layoutDirection, .leftToRight).font(.system(.body, design: .monospaced)).privacySensitive()
                        Text("Write this code down or store it offline. Enter it again to confirm. Never paste it into a chat. Losing the code and all enrolled devices makes recovery impossible.").font(.footnote).foregroundStyle(.secondary)
                    } else { Text("Use the code from your original Vault. Existing local cards are merged, not replaced.").font(.footnote) }
                    SecureField("Recovery code", text: $entered).environment(\.layoutDirection, .leftToRight).textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                    Button(LocalizedStringKey(restoring ? "Restore securely" : "Confirm and enable")) { submit() }.disabled(state.vaultCloudBusy || task != nil || entered.isEmpty || (!restoring && entered != generated))
                    Button("Cancel", role: .cancel) { clear() }.disabled(state.vaultCloudBusy)
                }
            }
            if !notice.isEmpty { Section { Text(LocalizedStringKey(notice)).foregroundStyle(.secondary) } }
            Section { Text("Documents and provider sessions are excluded. Keep the recovery code offline. Sync requires a supported device with Secure Enclave and an available Kelvin backend.").font(.footnote).foregroundStyle(.secondary) }
        }.kelvinSettingsList().kelvinSettingsPage("Encrypted Vault").privacySensitive()
        .onChange(of: phase) { _, value in if value == .background { clear(); task?.cancel() } }
        .onDisappear { clear(); task?.cancel() }
    }
    private func clear() { generated = ""; entered = ""; restoring = false }
    private func submit() {
        let code = entered, restore = restoring
        guard restore || (!generated.isEmpty && code == generated) else { return }
        clear(); notice = ""
        task = Task { @MainActor in
            defer { task = nil }
            do { try await state.configureVaultCloud(code: code, restoring: restore) }
            catch { if !Task.isCancelled { notice = "Vault setup failed. Check the recovery code, existing cloud Vault and connection. Local data preserved." } }
        }
    }
}


@MainActor private struct KelvinVaultMetadataEditor: View {
    @ObservedObject var state: AppState
    let item: VaultItemSummary
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var service: String
    @State private var project: String
    @State private var purpose: String
    @State private var saving = false
    @State private var failed = false
    init(state: AppState, item: VaultItemSummary, onSave: @escaping () -> Void) {
        self.state = state; self.item = item; self.onSave = onSave
        _title = State(initialValue: item.title); _service = State(initialValue: item.serviceName ?? "")
        _project = State(initialValue: item.projectName ?? ""); _purpose = State(initialValue: item.purpose ?? "")
    }
    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $title)
                TextField("Service", text: $service)
                TextField("Project", text: $project)
                TextField("Purpose", text: $purpose)
                if failed { Text("Unable to save protected entry.").foregroundStyle(.secondary) }
            }.navigationTitle("Edit").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                    ToolbarItem(placement: .confirmationAction) { Button("Save") {
                        saving = true
                        Task { @MainActor in
                            defer { saving = false }
                            do { try await state.editVaultMetadata(item.id, workspace: item.workspaceID, title: title, service: service, project: project, purpose: purpose); onSave(); dismiss() }
                            catch { failed = true }
                        }
                    }.disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                }.interactiveDismissDisabled(saving)
        }.privacySensitive()
    }
}
