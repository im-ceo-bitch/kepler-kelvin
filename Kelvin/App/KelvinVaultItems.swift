import SwiftUI

@MainActor struct VaultItemSections: View {
    @ObservedObject var state: AppState
    let workspace: UUID
    @Environment(\.scenePhase) private var scenePhase
    @State private var items: [VaultItemSummary] = []
    @State private var title = "", username = "", secret = "", notice = ""
    @State private var kind: VaultItem.Kind = .password
    @State private var revealed: String?
    @State private var revealID: UUID?
    @State private var generation = UUID()
    @State private var timer: Task<Void,Never>?
    @State private var deleting: VaultItemSummary?
    @State private var busy = false
    var body: some View {
        Section("Personal Vault") {
            Picker("Type",selection:$kind) { ForEach(VaultItem.Kind.allCases,id:\.self) { Text($0.rawValue).tag($0) } }
            TextField("Name",text:$title); TextField("Username (optional)",text:$username).textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("Secret",text:$secret).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Save protected item") { let t = title,u = username,s = secret,k = kind; secret = ""; perform { try await state.addVaultItem(workspace:workspace,kind:k,title:t,username:u,secret:s); title = ""; username = "" } }.disabled(title.isEmpty || secret.isEmpty || busy)
            ForEach(items) { item in
                VStack(alignment:.leading,spacing:8) {
                    Text(item.title); Text(item.kind.rawValue + (item.username.isEmpty ? "" : " · " + item.username)).font(.caption).foregroundStyle(.secondary)
                    if let date = item.lastRevealedAt { Text("Last revealed: \(date.formatted())").font(.caption).foregroundStyle(.secondary) }
                    if revealID == item.id, let revealed { Text(revealed).privacySensitive(); Button("Lock") { hide() } }
                    else { Button("Reveal with device authentication") { reveal(item) }.disabled(busy) }
                    Button("Delete",role:.destructive) { deleting = item }.disabled(busy)
                }
            }
            if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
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
