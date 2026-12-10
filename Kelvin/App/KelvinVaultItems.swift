import SwiftUI
import UniformTypeIdentifiers
import PDFKit
import UIKit

@MainActor struct VaultItemSections: View {
    @ObservedObject var state: AppState
    let workspace: UUID
    var request: VaultIntent? = nil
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
            if !unlocked {
                VStack(alignment: .leading, spacing: 16) {
                    HStack { Text("Private space").font(.caption.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 7).background(.white.opacity(0.12), in: Capsule()); Spacer(); Image(systemName: "lock.shield").font(.title2) }
                    Text("Your privacy.").font(.largeTitle.weight(.semibold)).tracking(-1).padding(.top, 18)
                    Text("Your Vault is locked").font(.subheadline).foregroundStyle(.white.opacity(0.72))
                    Button { unlock() } label: { HStack(spacing: 10) { if unlocking { ProgressView().tint(.black) }; Text("Unlock Vault").font(.headline); Image(systemName: "lock") }.foregroundStyle(.black).padding(.horizontal, 20).frame(minHeight: 46).background(.white, in: Capsule()) }.buttonStyle(.plain).disabled(unlocking)
                }.foregroundStyle(.white).padding(22).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(red: 0.105, green: 0.105, blue: 0.115), in: RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                    ForEach(VaultItem.Kind.allCases, id: \.self) { k in
                        Button { unlock(preferred: k) } label: { VStack(alignment: .leading, spacing: 16) { Image(systemName: symbol(k)).font(.title2); Text(LocalizedStringKey(label(k))).font(.headline); Text("Protected").font(.caption).foregroundStyle(.secondary) }.frame(minHeight: 90, alignment: .leading).kelvinCard() }.buttonStyle(.plain).disabled(unlocking)
                    }
                    Button { unlock(documents: true) } label: { VStack(alignment: .leading, spacing: 16) { Image(systemName: "folder").font(.title2); Text("Documents").font(.headline); Text("Protected").font(.caption).foregroundStyle(.secondary) }.frame(minHeight: 90, alignment: .leading).kelvinCard() }.buttonStyle(.plain).disabled(unlocking)
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    HStack { Image(systemName: "shield.checkered").font(.title2); Spacer(); Label("On device", systemImage: "lock.fill").font(.caption) }
                    Text("Only yours.").font(.title2.weight(.semibold)); Text("Private items are stored on this device.").font(.subheadline).foregroundStyle(.secondary)
                    HStack { VStack(alignment: .leading) { Text("\(items.count + documents.count)").font(.title.weight(.semibold)); Text("Items").font(.caption).foregroundStyle(.secondary) }; Spacer(); Button("Lock") { lockVault() }.kelvinGlass() }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius))
                LazyVGrid(columns:[GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(VaultItem.Kind.allCases, id: \.self) { k in
                        Button { documentFilter = false; filter = filter == k ? nil : k } label: {
                            VStack(alignment: .leading, spacing: 12) { HStack { Image(systemName: symbol(k)).font(.title2); Spacer(); Text("\(items.filter { $0.kind == k }.count)").font(.headline) }; Text(LocalizedStringKey(label(k))).font(.subheadline.weight(.medium)) }.kelvinCard().overlay { RoundedRectangle(cornerRadius: KelvinDesign.radius).strokeBorder(!documentFilter && filter == k ? Color.primary : Color.clear, lineWidth: 1) }
                        }.buttonStyle(.plain)
                    }
                    Button { filter = nil; documentFilter.toggle() } label: {
                        VStack(alignment: .leading, spacing: 12) { HStack { Image(systemName: "folder").font(.title2); Spacer(); Text("\(documents.count)").font(.headline) }; Text("Documents").font(.subheadline.weight(.medium)) }.kelvinCard().overlay { RoundedRectangle(cornerRadius: KelvinDesign.radius).strokeBorder(documentFilter ? Color.primary : Color.clear, lineWidth: 1) }
                    }.buttonStyle(.plain)
                }
                HStack { Text(LocalizedStringKey(documentFilter ? "Documents" : filter.map(label) ?? "Recent items")).font(.title3.weight(.semibold)); Spacer(); KelvinIconButton(symbol: "plus", label: "Add protected item", prominent: true) { if documentFilter { importingDocument = true } else { title = ""; username = ""; secret = ""; adding = true } }.disabled(busy) }
                TextField("Search Vault", text: $search).padding(12).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 14))
                let visible = items.filter { !documentFilter && (filter == nil || $0.kind == filter) && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)) }
                if visible.isEmpty && !documentFilter && documents.isEmpty { Text("No protected items here yet.").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 12) }
                if !documentFilter && (filter == nil || filter == .apiKey) {
                    ForEach(Provider.directCatalog.filter { state.hasSavedAccess($0, workspace: workspace) && (search.isEmpty || $0.displayName.localizedCaseInsensitiveContains(search)) }, id: \.self) { provider in
                        HStack { Image(systemName: "key.fill"); VStack(alignment: .leading) { Text(provider.displayName).font(.headline); Text("Saved connection · use through service").font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "lock") }.kelvinCard()
                    }
                }
                ForEach(visible) { item in
                    VStack(alignment:.leading,spacing:12) {
                        HStack { Image(systemName: symbol(item.kind)).font(.title3).frame(width: 34); VStack(alignment:.leading,spacing:4) { Text(item.title).font(.headline); Text(LocalizedStringKey(label(item.kind))).font(.caption).foregroundStyle(.secondary) }; Spacer(); Menu { Button("Delete", role:.destructive) { deleting = item } } label: { Image(systemName:"ellipsis.circle") }.disabled(busy) }
                        if revealID == item.id, let revealed { Text(revealed).privacySensitive(); Button("Lock item") { hide() }.kelvinGlass() }
                        else { Button("Reveal securely") { reveal(item) }.kelvinGlass().disabled(busy) }
                    }.kelvinCard()
                }
                if documentFilter || filter == nil {
                    if documentFilter && documents.isEmpty { Text("Keep PDF files and images in your private space.").font(.subheadline).foregroundStyle(.secondary) }
                    ForEach(documents.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { document in
                        HStack(spacing: 10) {
                            Button { openDocument(document) } label: { HStack { Image(systemName: "doc.text").font(.title2); VStack(alignment: .leading, spacing: 4) { Text(document.title).font(.headline); Text(ByteCountFormatter.string(fromByteCount: Int64(document.byteCount), countStyle: .file)).font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "lock").font(.caption) } }.buttonStyle(.plain).disabled(busy)
                            Menu { Button("Delete", role: .destructive) { deletingDocument = document } } label: { Image(systemName: "ellipsis.circle") }.disabled(busy)
                        }.kelvinCard()
                    }
                    Button { importingDocument = true } label: { Label("Add a document", systemImage: "plus") }.kelvinGlass().disabled(busy)
                }
            }
            if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary) }
        }
        .sheet(isPresented: $adding, onDismiss: { secret = ""; username = ""; title = "" }) {
            NavigationStack { Form {
                Section { Picker("Type",selection:$kind) { ForEach(VaultItem.Kind.allCases,id:\.self) { Text(label($0)).tag($0) } }; TextField("Name",text:$title); TextField("Username (optional)",text:$username).textInputAutocapitalization(.never).autocorrectionDisabled(); SecureField("Secret",text:$secret).textInputAutocapitalization(.never).autocorrectionDisabled() }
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
        .onChange(of:scenePhase) { _, phase in if phase == .background { lockVault(); secret = "" } else if phase != .active { if revealed != nil { hide() }; previewDocument = nil } }
        .onDisappear { lockVault(); secret = "" }
        .confirmationDialog("Delete protected item?",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }})) {
            Button("Delete",role:.destructive) { if let item = deleting { hide(); perform { try await state.removeVaultItem(item.id,workspace:workspace) } }; deleting = nil }
            Button("Cancel",role:.cancel) { deleting = nil }
        }
    }
    private func unlock(preferred: VaultItem.Kind? = nil, documents showDocuments: Bool = false) {
        guard !unlocking, !unlocked else { return }
        unlocking = true; notice = ""; let attempt = UUID(); generation = attempt
        Task {
            defer { if generation == attempt { unlocking = false } }
            do {
                try await AppleVault.authorizeManagement()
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
