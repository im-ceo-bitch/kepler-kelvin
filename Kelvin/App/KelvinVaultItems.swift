import SwiftUI
import UniformTypeIdentifiers
import PDFKit
import UIKit

@MainActor struct VaultItemSections: View {
    @ObservedObject var state: AppState
    let workspace: UUID
    var request: VaultIntent? = nil
    var entryCategory: KelvinVaultCategory? = nil
    var onAddCredential: (() -> Void)? = nil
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
    @State private var documents: [VaultDocumentSummary] = []
    @State private var documentFilter = false
    @State private var importingDocument = false
    @State private var previewDocument: VaultDocument?
    @State private var deletingDocument: VaultDocumentSummary?
    private func label(_ k: VaultItem.Kind) -> String { switch k { case .password: return "Passwords"; case .secureNote: return "Secure notes"; case .apiKey: return "Access keys" } }
    private func symbol(_ k: VaultItem.Kind) -> String { switch k { case .password: return "lock"; case .secureNote: return "note.text"; case .apiKey: return "key" } }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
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
                VStack(alignment: .leading, spacing: 16) {
                    HStack { Image(systemName: "shield.checkered").font(.title2); Spacer(); Label("On device", systemImage: "lock.fill").font(.caption) }
                    Text("Only yours.").font(.title2.weight(.semibold)); Text(LocalizedStringKey(state.vaultCloudEnabled ? "Credentials sync encrypted; documents stay local." : "Private items are stored on this device.")).font(.subheadline).foregroundStyle(.secondary)
                    HStack { VStack(alignment: .leading) { Text("\(items.count + documents.count)").font(.title.weight(.semibold)); Text("Items").font(.caption).foregroundStyle(.secondary) }; Spacer(); if state.vaultFaceIDEnabled { Button("Lock") { state.lockVaultAccess(); lockVault() }.kelvinGlass() } }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius))
                LazyVGrid(columns:[GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(VaultItem.Kind.allCases, id: \.self) { k in
                        Button { documentFilter = false; filter = filter == k ? nil : k } label: {
                            VStack(alignment: .leading, spacing: 12) { HStack { Image(systemName: symbol(k)).font(.title2).foregroundStyle(k == .password ? KelvinVaultCategory.passwords.color : k == .apiKey ? KelvinVaultCategory.accessKeys.color : KelvinVaultCategory.notes.color); Spacer(); Text("\(items.filter { $0.kind == k }.count)").font(.headline) }; Text(LocalizedStringKey(label(k))).font(.subheadline.weight(.medium)) }.kelvinCard().overlay { RoundedRectangle(cornerRadius: KelvinDesign.radius).strokeBorder(!documentFilter && filter == k ? Color.primary : Color.clear, lineWidth: 1) }
                        }.buttonStyle(.plain)
                    }
                    Button { filter = nil; documentFilter.toggle() } label: {
                        VStack(alignment: .leading, spacing: 12) { HStack { Image(systemName: KelvinVaultCategory.documents.symbol).font(.title2).foregroundStyle(KelvinVaultCategory.documents.color); Spacer(); Text("\(documents.count)").font(.headline) }; Text("Documents").font(.subheadline.weight(.medium)) }.kelvinCard().overlay { RoundedRectangle(cornerRadius: KelvinDesign.radius).strokeBorder(documentFilter ? Color.primary : Color.clear, lineWidth: 1) }
                    }.buttonStyle(.plain)
                }
                HStack { Text(LocalizedStringKey(documentFilter ? "Documents" : filter.map(label) ?? "Recent items")).font(.title3.weight(.semibold)); Spacer(); KelvinIconButton(symbol: "plus", label: "Add protected item", prominent: true) { if documentFilter { importingDocument = true } else if filter != .secureNote, let onAddCredential { onAddCredential() } else { title = ""; username = ""; secret = ""; kind = filter ?? .password; adding = true } }.disabled(busy || state.busy) }
                TextField("Search Vault", text: $search).padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 14))
                let visible = items.filter { !documentFilter && (filter == nil || $0.kind == filter) && (search.isEmpty || !VaultSearch.rank([$0], query: search).isEmpty) }
                if visible.isEmpty && !documentFilter && documents.isEmpty { Text("No protected items here yet.").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 12) }
                ForEach(visible) { item in
                    SecureVaultNativeCard(state: state, item: item)
                        .contextMenu { Button("Delete", role: .destructive) { deleting = item } }
                }
                if documentFilter || filter == nil {
                    if documentFilter && documents.isEmpty { Text("Keep PDF files and images in your private space.").font(.subheadline).foregroundStyle(.secondary) }
                    ForEach(documents.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { document in
                        HStack(spacing: 10) {
                            Button { openDocument(document) } label: { HStack { Image(systemName: "doc.text").font(.title2); VStack(alignment: .leading, spacing: 4) { Text(document.title).font(.headline); Text(ByteCountFormatter.string(fromByteCount: Int64(document.byteCount), countStyle: .file)).font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "lock").font(.caption) } }.buttonStyle(.plain).disabled(busy)
                            Button { deletingDocument = document } label: { Image(systemName: "trash").font(.body).frame(width: 44, height: 44) }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Delete").disabled(busy)
                        }.kelvinCard()
                    }
                    Button { importingDocument = true } label: { Label("Add a document", systemImage: "plus") }.kelvinGlass().disabled(busy)
                }
            }
            if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary) }
        }
        .task {
            if !didRequestEntry { didRequestEntry = true; if !state.vaultFaceIDEnabled || state.vaultAuthorized || entryCategory != nil { unlockEntry() } }
        }
        .sheet(isPresented: $adding, onDismiss: { secret = ""; username = ""; title = "" }) {
            NavigationStack { Form {
                Section { KelvinChoiceField(title: "Type", symbol: "square.stack", selection: $kind, options: VaultItem.Kind.allCases.map { ($0, label($0)) }); TextField("Name",text:$title); TextField("Username (optional)",text:$username).textInputAutocapitalization(.never).autocorrectionDisabled(); SecureField("Secret",text:$secret).textInputAutocapitalization(.never).autocorrectionDisabled() }
                Section { Text("This entry stays in the local Keychain. Device authentication is required to save or reveal it.").font(.footnote).foregroundStyle(.secondary) }
            }.navigationTitle("Protected item").navigationBarTitleDisplayMode(.inline).toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { adding = false }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { let t = title,u = username,s = secret,k = kind; secret = ""; perform { try await state.addVaultItem(workspace:workspace,kind:k,title:t,username:u,secret:s); adding = false } }.disabled(title.isEmpty || secret.isEmpty || busy) }
            }.interactiveDismissDisabled(busy) }
        }
        
        .fileImporter(isPresented: $importingDocument, allowedContentTypes: [.pdf, .png, .jpeg]) { result in
            do {
                let url = try result.get(); let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let type = url.pathExtension.lowercased() == "pdf" ? "application/pdf" : url.pathExtension.lowercased() == "png" ? "image/png" : "image/jpeg"
                let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
                let bytes = try file.read(upToCount: VaultDocument.maximumBytes + 1) ?? Data()
                let document = try VaultDocument(workspace: workspace, title: url.lastPathComponent, mediaType: type, bytes: bytes)
                guard unlocked else { return }; perform { try await state.addVaultDocument(document) }
            } catch { notice = "Choose a supported PDF or image under 10 MB." }
        }
        .sheet(isPresented: Binding(get: { previewDocument != nil }, set: { if !$0 { previewDocument = nil } })) {
            NavigationStack { Group { if let document = previewDocument { if document.mediaType == "application/pdf" { KelvinVaultPDF(data: document.bytes) } else if let image = UIImage(data: document.bytes) { Image(uiImage: image).resizable().scaledToFit().padding() } else { Text("Unable to open document") } } else { Color.clear } }.privacySensitive().navigationTitle("Private document").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { previewDocument = nil } } } }
        }
        .confirmationDialog("Delete this private document?", isPresented: Binding(get: { deletingDocument != nil }, set: { if !$0 { deletingDocument = nil } })) {
            Button("Delete", role: .destructive) { if let document = deletingDocument { perform { try await state.removeVaultDocument(document.id, workspace: workspace) } }; deletingDocument = nil }
            Button("Cancel", role: .cancel) { deletingDocument = nil }
        }
        .onChange(of:scenePhase) { _, phase in if phase == .background { lockVault(); secret = "" } else if phase == .active { if !state.vaultFaceIDEnabled || state.vaultAuthorized { unlockEntry() } } else if phase != .active { if revealed != nil { hide() }; previewDocument = nil } }
        .onChange(of: state.vaultFaceIDEnabled) { _, enabled in lockVault(); if !enabled { unlockEntry() } }
        .onChange(of: state.vaultAuthorized) { _, allowed in if !allowed && state.vaultFaceIDEnabled { lockVault() } }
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
        case .saveDocument: documentFilter = true; filter = nil
        case .browse, nil: break
        }
    }
    private func reload() async { do { items = try await state.listVaultItems(workspace:workspace); documents = try state.listVaultDocuments(workspace: workspace); if !unlocked { items = []; documents = [] } } catch { notice = "Vault unavailable" } }
    private func lockVault() { unlocked = false; unlocking = false; items = []; documents = []; previewDocument = nil; search = ""; hide() }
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

struct VaultCardMetadata: Codable {
    var title: String = "Protected credentials"
    var service: String = ""
    var project: String = ""
}

@MainActor final class SecureVaultFlow: ObservableObject {
    struct Result: Identifiable { let id = UUID(); let workspace: UUID; let items: [VaultItemSummary]; let message: String }
    @Published var fields: [VaultSecretField] = []
    @Published var hint = ""
    @Published var capture = false
    @Published var openPhoto = false
    @Published var review = false
    @Published var description = ""
    @Published var results: [Result] = []
    @Published var searching = false
    private var searchTask: Task<Void,Never>?
    private var generation = UUID()
    func clearDraft() { fields = []; hint = ""; description = ""; capture = false; openPhoto = false; review = false }
    func reset() { generation = UUID(); searchTask?.cancel(); searchTask = nil; searching = false; clearDraft(); results = [] }
    func prepare(_ text: String) { description = text; review = true }
    func saved(_ item: VaultItemSummary) { results.append(.init(workspace: item.workspaceID, items: [item], message: "Credentials saved securely.")); clearDraft() }
    func search(_ query: String, state: AppState, model: String?) {
        guard let workspace = state.workspace, !searching else { return }
        let token = UUID(); generation = token; searching = true
        searchTask = Task { @MainActor in
            defer { if generation == token { searching = false; searchTask = nil } }
            do {
                let items = try await state.searchVaultCards(query, workspace: workspace, model: model)
                guard generation == token, !Task.isCancelled, state.workspace == workspace else { return }
                results.append(.init(workspace: workspace, items: Array(items.prefix(20)), message: items.isEmpty ? "No matching credentials." : "Matching protected credentials:"))
            } catch { if generation == token && !Task.isCancelled { results.append(.init(workspace: workspace, items: [], message: "Vault access cancelled or unavailable.")) } }
        }
    }
}

@MainActor struct SecureVaultAttachmentChip: View {
    @ObservedObject var flow: SecureVaultFlow
    var body: some View {
        if !flow.fields.isEmpty {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield.fill")
                Button { flow.capture = true } label: { VStack(alignment: .leading) { Text("Protected attachment").font(.subheadline.weight(.semibold)); Text("\(flow.fields.count) · \(KelvinLanguage.text("Hidden values"))").font(.caption).foregroundStyle(.secondary) } }.buttonStyle(.plain)
                Spacer()
                Button { flow.clearDraft() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("Remove protected attachment")
            }.padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 18)).padding(.horizontal, 20)
        }
    }
}

@MainActor struct SecureVaultResults: View {
    @ObservedObject var state: AppState
    @ObservedObject var flow: SecureVaultFlow
    var body: some View {
        ForEach(flow.results) { result in
            if state.workspace == result.workspace {
                VStack(alignment: .leading, spacing: 10) {
                    Text(LocalizedStringKey(result.message)).font(.subheadline)
                    ForEach(result.items) { item in SecureVaultNativeCard(state: state, item: item) }
                }
            }
        }
        if flow.searching { HStack { ProgressView(); Text("Searching Vault…") }.font(.subheadline) }
    }
}

@MainActor struct SecureVaultNativeCard: View {
    @ObservedObject var state: AppState
    let item: VaultItemSummary
    @Environment(\.scenePhase) private var phase
    @State private var shown: [UUID:String] = [:]
    @State private var task: Task<Void,Never>?
    @State private var timeout: Task<Void,Never>?
    @State private var notice = false
    @State private var generation = UUID()
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                Image(systemName: item.kind == .password ? "lock" : item.kind == .apiKey ? "key" : "note.text").font(.title2).foregroundStyle(item.kind == .password ? KelvinVaultCategory.passwords.color : item.kind == .apiKey ? KelvinVaultCategory.accessKeys.color : KelvinVaultCategory.notes.color)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.headline)
                    Text([item.serviceName ?? "",item.projectName ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }; Spacer(); Image(systemName: "lock.fill").foregroundStyle(.secondary)
            }
            if !item.username.isEmpty { Text(item.username).font(.caption).foregroundStyle(.secondary) }
            ForEach(item.fields) { field in
                VStack(alignment: .leading, spacing: 5) {
                    Text(LocalizedStringKey(field.label)).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Text(shown[field.id] ?? "••••••••••••••••").font(.system(.subheadline, design: .monospaced)).lineLimit(3).privacySensitive().frame(maxWidth: .infinity, alignment: .leading)
                        Button { if shown[field.id] != nil { hide() } else { access(field, copy: false) } } label: { Image(systemName: shown[field.id] == nil ? "eye" : "eye.slash") }.accessibilityLabel("Reveal securely").disabled(task != nil)
                        Button { access(field, copy: true) } label: { Image(systemName: "doc.on.doc") }.accessibilityLabel("Copy securely").disabled(task != nil)
                    }.padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 12)).buttonStyle(.plain)
                }
            }
            if notice { Text("Operation not authorized or unavailable").font(.caption).foregroundStyle(.secondary) }
            Label(LocalizedStringKey(state.vaultCloudEnabled ? "Protected on this device" : "Stored on this device"), systemImage: "checkmark.shield").font(.caption).foregroundStyle(.secondary)
        }.kelvinCard().privacySensitive()
        .onChange(of: phase) { _, value in if value == .background { hide() } else if value != .active { shown = [:] } }
        .onChange(of: state.workspace) { _, _ in hide() }
        .onChange(of: state.vaultCloudGeneration) { _, _ in hide() }
        .onDisappear { hide() }
    }
    private func hide() { generation = UUID(); shown = [:]; task?.cancel(); task = nil; timeout?.cancel(); timeout = nil }
    private func access(_ field: VaultFieldSummary, copy: Bool) {
        hide(); notice = false; let token = generation
        task = Task { @MainActor in
            defer { if generation == token { task = nil } }
            do {
                let value = try await state.revealVaultField(item.id, field: field.id, workspace: item.workspaceID)
                guard !Task.isCancelled, generation == token, state.workspace == item.workspaceID, phase == .active else { return }
                if copy { UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: value]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(30)]) }
                else { shown[field.id] = value; timeout = Task { try? await Task.sleep(for: .seconds(30)); if !Task.isCancelled && generation == token { shown = [:] } } }
            } catch { if generation == token && !Task.isCancelled { notice = true } }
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

@MainActor struct SecureVaultReview: View {
    @ObservedObject var state: AppState
    @ObservedObject var flow: SecureVaultFlow
    let workspace: UUID
    let model: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var metadata = VaultCardMetadata()
    @State private var busy = false
    @State private var notice = ""
    @State private var task: Task<Void,Never>?
    @State private var description = ""
    var body: some View {
        NavigationStack { Form {
            Section("Description for AI") {
                TextField("Service and purpose only", text: $description, axis: .vertical).autocorrectionDisabled()
                if !flow.hint.isEmpty { Text(flow.hint).font(.caption) }
                Text("Only this description and field labels are sent if you choose AI classification. Never include secret values here.").font(.footnote).foregroundStyle(.secondary)
                Button("Classify with ChatGPT") { classify() }.disabled(busy || model == nil || (description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && flow.hint.isEmpty))
            }
            Section("Card details") {
                TextField("Name", text: $metadata.title)
                TextField("Service", text: $metadata.service)
                TextField("Project", text: $metadata.project)
                ForEach($flow.fields) { $field in HStack { TextField("Field name", text: $field.label); Spacer(); Text("••••••••").foregroundStyle(.secondary) } }
            }
            if busy { ProgressView() }
            if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.caption).foregroundStyle(.secondary) }
            Section { Button("Save securely") { save() }.disabled(busy || metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || flow.fields.isEmpty) }
        }.disabled(busy).navigationTitle("Review protected card").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
        }.privacySensitive().interactiveDismissDisabled(busy)
        .onAppear { description = flow.description; prefill() }
        .onChange(of: phase) { _, value in if value == .background { task?.cancel(); flow.clearDraft(); dismiss() } }
        .onDisappear { task?.cancel(); description = ""; metadata = VaultCardMetadata() }
    }
    private func prefill() {
        let text = description.lowercased() + " " + flow.hint.lowercased()
        let services = [("app store connect","App Store Connect"),("google play","Google Play"),("google","Google"),("гугл","Google"),("cloudflare","Cloudflare"),("github","GitHub"),("apple","Apple")]
        metadata.service = services.first { text.contains($0.0) }?.1 ?? ""
        let projects = [("kelvin","Kelvin"),("келвин","Kelvin"),("iumrah","iumrah"),("spyder","Spyder"),("spector","Spector")]
        metadata.project = projects.first { text.contains($0.0) }?.1 ?? ""
        if flow.fields.count == 1 && flow.fields[0].label == "Password" {
            if text.contains("client id") { flow.fields[0].label = "Client ID" }
            else if text.contains("client secret") { flow.fields[0].label = "Client Secret" }
            else if text.contains("api key") || text.contains("api-ключ") { flow.fields[0].label = "API Key" }
        }
        let auth = text.contains("oauth") || text.contains("аутентификац") || text.contains("авторизац") || flow.fields.contains { ["Client ID","Client Secret"].contains($0.label) }
        metadata.title = ([metadata.service, auth ? "OAuth" : flow.fields.first?.label ?? "Credentials", metadata.project].filter { !$0.isEmpty }).joined(separator: " · ")
    }
    private func classify() {
        guard let model else { return }; busy = true; notice = ""
        task = Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await state.classifyVaultCard(description: description, hint: flow.hint, labels: flow.fields.map(\.label), stagedValues: flow.fields.map(\.value), workspace: workspace, model: model)
                if !Task.isCancelled { metadata = result }
            } catch { if !Task.isCancelled { notice = "AI classification unavailable or blocked. Review card details locally." } }
        }
    }
    private func save() {
        busy = true; notice = ""
        task = Task { @MainActor in
            defer { busy = false }
            do { let item = try await state.saveVaultCard(workspace: workspace, metadata: metadata, fields: flow.fields); guard !Task.isCancelled else { return }; flow.saved(item); dismiss() }
            catch { if !Task.isCancelled { notice = "Operation not authorized or unavailable" } }
        }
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
                        Text(generated).font(.system(.body, design: .monospaced)).privacySensitive()
                        Text("Write this code down or store it offline. Enter it again to confirm. Never paste it into a chat. Losing the code and all enrolled devices makes recovery impossible.").font(.footnote).foregroundStyle(.secondary)
                    } else { Text("Use the code from your original Vault. Existing local cards are merged, not replaced.").font(.footnote) }
                    SecureField("Recovery code", text: $entered).textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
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
