import SwiftUI

@MainActor struct VaultItemSections: View {
    @ObservedObject var state: AppState
    let workspace: UUID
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
    private func label(_ k: VaultItem.Kind) -> String { switch k { case .password: return "Passwords"; case .secureNote: return "Secure notes"; case .apiKey: return "Access keys" } }
    private func symbol(_ k: VaultItem.Kind) -> String { switch k { case .password: return "lock"; case .secureNote: return "note.text"; case .apiKey: return "key" } }
    var body: some View {
        Section("Personal Vault") {
            Button { title = ""; username = ""; secret = ""; adding = true } label: { Label("Add protected item", systemImage: "plus.circle") }.disabled(busy)
            Picker("Category", selection: $filter) {
                Text("All items").tag(nil as VaultItem.Kind?)
                ForEach(VaultItem.Kind.allCases, id: \.self) { k in Text(label(k)).tag(Optional(k)) }
            }
            if items.filter({ filter == nil || $0.kind == filter }).isEmpty { Text("No saved items in this category").font(.subheadline).foregroundStyle(.secondary) }
            ForEach(items.filter { filter == nil || $0.kind == filter }) { item in
                VStack(alignment:.leading,spacing:8) {
                    Label(item.title, systemImage: symbol(item.kind)).font(.headline); Text(label(item.kind) + (item.username.isEmpty ? "" : " · " + item.username)).font(.caption).foregroundStyle(.secondary)
                    if let date = item.lastRevealedAt { Text("Last revealed: \(date.formatted())").font(.caption).foregroundStyle(.secondary) }
                    if revealID == item.id, let revealed { Text(revealed).privacySensitive(); Button("Lock") { hide() } }
                    else { Button("Reveal with device authentication") { reveal(item) }.disabled(busy) }
                    Button("Delete",role:.destructive) { deleting = item }.disabled(busy)
                }
            }
            if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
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
        .task { await reload() }
        .onChange(of:scenePhase) { _, phase in if phase == .background || (phase != .active && revealed != nil) { hide(); secret = "" } }
        .onDisappear { hide(); secret = "" }
        .confirmationDialog("Delete protected item?",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }})) {
            Button("Delete",role:.destructive) { if let item = deleting { hide(); perform { try await state.removeVaultItem(item.id,workspace:workspace) } }; deleting = nil }
            Button("Cancel",role:.cancel) { deleting = nil }
        }
    }
    private func reload() async { do { items = try await state.listVaultItems(workspace:workspace) } catch { notice = "Vault unavailable" } }
    private func hide() { generation = UUID(); timer?.cancel(); timer = nil; revealed = nil; revealID = nil }
    private func perform(_ operation:@escaping @MainActor () async throws -> Void) { busy = true; Task { defer {busy = false}; do {try await operation(); notice = ""; await reload()} catch {notice = "Operation not authorized or unavailable"} } }
    private func reveal(_ item:VaultItemSummary) {
        hide(); let request = generation
        perform {
            let value = try await state.revealVaultItem(item.id,workspace:workspace)
            guard generation == request, scenePhase == .active, state.workspace == workspace else { return }
            revealed = value; revealID = item.id
            timer = Task { try? await Task.sleep(nanoseconds:30_000_000_000); if !Task.isCancelled, generation == request { hide() } }
        }
    }
}
