import SwiftUI
import UniformTypeIdentifiers
import PDFKit
import UIKit
import KelvinPassKit

/// Local matching produces only identifiers. Results are usable solely with
/// the same authorized snapshot and query, including after a forced refresh.
private struct KelvinVaultMatches: Sendable {
    struct Request: Equatable, Sendable {
        let revision: UUID
        let query: String
    }
    let request: Request
    let items: Set<UUID>
    let documents: Set<UUID>
    static func kindLabel(_ kind: VaultItem.Kind) -> String {
        switch kind {
        case .password: return "Passwords"
        case .secureNote: return "Secure notes"
        case .apiKey: return "Access keys"
        }
    }
    init(request: Request, snapshot: KelvinVaultBrowseSnapshot) throws {
        self.request = request
        var cards = Set<UUID>()
        var files = Set<UUID>()
        for item in snapshot.items {
            try Task.checkCancellation()
            let fields = [item.title, item.serviceName ?? "", item.projectName ?? "", item.purpose ?? "",
                          Self.kindLabel(item.kind)] + item.fields.map(\.label)
            if LocalVaultIntelligence.score(request.query, fields) > 0 { cards.insert(item.id) }
        }
        for file in snapshot.documents {
            try Task.checkCancellation()
            if file.matches(request.query) { files.insert(file.id) }
        }
        items = cards
        documents = files
    }
}

/// The view retains only a permutation of one authorized snapshot. A new
/// snapshot, even at the same Cloud revision, cannot reuse those offsets.
private struct KelvinVaultOrder: Sendable {
    struct Request: Equatable, Sendable {
        let revision: UUID
        let sort: String
        let reverse: Bool
        let pins: Set<UUID>
        let locale: String
    }
    let request: Request
    let indices: [Int]

    init(request: Request, snapshot: KelvinVaultBrowseSnapshot) throws {
        self.request = request
        let files = snapshot.documents
        // Repeated extensions should incur one collation per distinct type,
        // not another localized string comparison at each sort step.
        var ranks = [String: Int]()
        if request.sort == "type" {
            let types = Set(snapshot.fileIdentities.values.map(\.format))
            let sorted = try types.sorted {
                try Task.checkCancellation()
                return $0.localizedStandardCompare($1) == .orderedAscending
            }
            var previous: String?
            var rank = 0
            for format in sorted {
                if let previous, previous.localizedStandardCompare(format) != .orderedSame { rank += 1 }
                ranks[format] = rank
                previous = format
            }
        }
        let keys = try files.map { file -> (pin: Bool, rank: Int, tie: String) in
            try Task.checkCancellation()
            let format = snapshot.fileIdentities[file.id]?.format ?? ""
            return (request.pins.contains(file.id), ranks[format] ?? 0, file.id.uuidString)
        }
        indices = try files.indices.sorted { a, b in
            try Task.checkCancellation()
            let left = keys[a], right = keys[b]
            if left.pin != right.pin { return left.pin }
            let order: ComparisonResult
            switch request.sort {
            case "name": order = files[a].title.localizedStandardCompare(files[b].title)
            case "size":
                let lhs = files[a].byteCount, rhs = files[b].byteCount
                order = lhs == rhs ? .orderedSame : lhs < rhs ? .orderedAscending : .orderedDescending
            case "type":
                order = left.rank == right.rank ? .orderedSame : left.rank < right.rank ? .orderedAscending : .orderedDescending
            default:
                let lhs = files[a].createdAt, rhs = files[b].createdAt
                order = lhs == rhs ? .orderedSame : lhs > rhs ? .orderedAscending : .orderedDescending
            }
            if order == .orderedSame { return left.tie < right.tie }
            return request.reverse ? order == .orderedDescending : order == .orderedAscending
        }
    }
}

@MainActor struct VaultItemSections: View {
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicType
    @AppStorage("kelvin.ui.accent") private var accentName = KelvinDesign.defaultAccent
    private var largeText: Bool { dynamicType.isAccessibilitySize }
    private var categoryColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: dynamicType >= .xxLarge ? 1 : 2)
    }
    @ObservedObject var state: AppState
    let workspace: UUID
    @Binding var search: String
    var request: VaultIntent? = nil
    var entryCategory: KelvinVaultCategory? = nil
    var onAddCredential: (() -> Void)? = nil
    var rootDashboard = false
    var rootActive = true
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorizedEpoch: UUID?
    @State private var entryGeneration = UUID()
    @State private var entryTask: Task<Void, Never>?
    @State private var didApplyRequest = false
    @State private var isRefreshing = false
    @State private var loadFailed = false
    @State private var attached = true
    private var snapshot: KelvinVaultBrowseSnapshot? {
        guard attached, rootActive, scenePhase == .active else { return nil }
        return state.visibleVaultBrowseSnapshot(workspace: workspace)
    }
    private var items: [VaultItemSummary] { snapshot?.items ?? [] }
    private var documents: [VaultDocumentSummary] { snapshot?.documents ?? [] }
    private var unlocked: Bool {
        attached && rootActive && scenePhase == .active && state.workspace == workspace &&
        state.vaultAuthorized && !state.sessionExpired && UIApplication.shared.isProtectedDataAvailable &&
        (authorizedEpoch == state.vaultAuthorizationEpoch || snapshot != nil)
    }
    private var browseLoadKey: KelvinVaultBrowseKey? { unlocked ? state.vaultBrowseKey(workspace: workspace) : nil }
    @State private var title = ""
    @State private var username = ""
    @State private var secret = ""
    @State private var notice = ""
    @State private var kind: VaultItem.Kind = .password
    @State private var revealed: String?
    @State private var revealID: UUID?
    @State private var generation = UUID()
    @State private var reloadGeneration = UUID()
    @State private var timer: Task<Void,Never>?
    @State private var deleting: VaultItemSummary?
    @State private var busy = false
    @State private var adding = false
    @State private var favoritesOnly = false
    @State private var recentOnly = false
    @State private var favoriteIDs: Set<UUID> = []
    private var favoriteKey: String { "kelvin.vault.favorites." + state.session.account.id + "." + workspace.uuidString }
    private func toggleFavorite(_ id: UUID) {
        guard unlocked, !busy, !state.busy else { return }
        if !favoriteIDs.insert(id).inserted { favoriteIDs.remove(id) }
        UserDefaults.standard.set(favoriteIDs.map(\.uuidString).sorted(), forKey: favoriteKey)
    }
    private func resetCategory() { clearFileSelection(); favoritesOnly = false; recentOnly = false; filter = nil; documentFilter = false; documentCategory = nil; fileType = nil; selectingPassRecords = false; selectedPassRecords = []; semanticJob?.cancel(); semanticJob = nil; semanticIDs = nil; semanticNotice = "" }
    @State private var pinnedIDs: Set<UUID> = []
    @State private var selectingFiles = false
    @State private var selectedFiles = Set<UUID>()
    @State private var batchDelete: [UUID] = []
    @State private var moveRequest: FileMoveRequest?
    @State private var fileInfo: VaultDocumentSummary?
    @State private var workspaceEditor: WorkspaceEditRequest?
    @State private var exportRequest: FileExportRequest?
    @State private var exportSession: FileExportSession?
    @State private var exportFolder: URL?
    @State private var moveChoices: [UUID] = []
    @State private var moreFile: VaultDocumentSummary?
    private var pinnedKey: String { "kelvin.vault.pinned." + state.session.account.id + "." + workspace.uuidString }
    private func clearFileSelection() { selectingFiles = false; selectedFiles = [] }
    private func refreshFileFlags() {
        favoriteIDs = Set((UserDefaults.standard.stringArray(forKey: favoriteKey) ?? []).compactMap { UUID(uuidString: $0) })
        pinnedIDs = Set((UserDefaults.standard.stringArray(forKey: pinnedKey) ?? []).compactMap { UUID(uuidString: $0) })
    }
    private func togglePin(_ id: UUID) {
        guard unlocked, !busy, !state.busy else { return }
        if !pinnedIDs.insert(id).inserted { pinnedIDs.remove(id) }
        UserDefaults.standard.set(pinnedIDs.map(\.uuidString).sorted(), forKey: pinnedKey)
    }
    private func toggleFileSelection(_ id: UUID) {
        guard unlocked, !busy, !state.busy else { return }
        if !selectedFiles.insert(id).inserted { selectedFiles.remove(id) }
        KelvinHaptics.selection()
    }
    private func mutateFiles(_ ids: [UUID], action: AppState.VaultFileMutation) {
        guard unlocked, !busy, !state.busy, !ids.isEmpty, Set(ids).isSubset(of: Set(documents.map(\.id))) else { return }
        let token = generation
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let completed = try await state.mutateVaultFiles(ids, workspace: workspace, action: action)
                guard unlocked, generation == token, state.workspace == workspace else { return }
                if case .delete = action {
                    favoriteIDs.subtract(completed); pinnedIDs.subtract(completed)
                    UserDefaults.standard.set(favoriteIDs.map(\.uuidString).sorted(), forKey: favoriteKey)
                    UserDefaults.standard.set(pinnedIDs.map(\.uuidString).sorted(), forKey: pinnedKey)
                }
                refreshFileFlags()
                selectedFiles.subtract(completed)
                if selectedFiles.isEmpty { clearFileSelection() }
                notice = completed.count == ids.count ? "" : "Some files were not processed. Review the remaining files before retrying."
                await reload()
            } catch {
                if unlocked, generation == token {
                    if case .move = action { notice = "Move interrupted. Check both workspaces before retrying." }
                    else { notice = "Operation not authorized or unavailable" }
                    await reload()
                }
            }
        }
    }
    @State private var filter: VaultItem.Kind?
    @State private var unlocking = false
    @State private var editingMetadata: VaultItemSummary?
    @State private var semanticIDs: Set<UUID>?
    @State private var semanticNotice = ""
    @State private var semanticJob: Task<Void, Never>?
    @State private var matches: KelvinVaultMatches?
    @State private var order: KelvinVaultOrder?
    @State private var searchCategoriesExpanded = false
    @State private var documentFilter = false
    @State private var documentCategory: VaultDocumentCategory?
    @State private var fileType: KelvinFileIdentity.Kind?
    @AppStorage("kelvin.vault.layout.photos") private var photoLayout = "grid"
    @AppStorage("kelvin.vault.layout.files") private var fileLayout = "list"
    @AppStorage("kelvin.vault.sort.v3") private var fileSort = "date"
    @AppStorage("kelvin.vault.sort.reverse.v3") private var reverseSort = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var gridLayout: Bool { (fileType == .photos ? photoLayout : fileLayout) == "grid" }
    private let semanticCategories: [VaultDocumentCategory] = [.work, .personal, .travel, .finance, .identity, .recovery]
    private func identity(_ document: VaultDocumentSummary) -> KelvinFileIdentity {
        snapshot?.fileIdentities[document.id] ?? .init(name: document.title, mediaType: document.mediaType)
    }
    private var orderRequest: KelvinVaultOrder.Request? {
        guard unlocked, let snapshot, snapshot.documents.count > 1 else { return nil }
        return .init(revision: snapshot.revision, sort: fileSort, reverse: reverseSort, pins: pinnedIDs, locale: locale.identifier)
    }
    private func sortLocally() async {
        guard let request = orderRequest, let snapshot else { order = nil; return }
        guard order?.request != request else { return }
        do {
            let result = try await KelvinBackground.run { try KelvinVaultOrder(request: request, snapshot: snapshot) }
            guard !Task.isCancelled, orderRequest == request else { return }
            order = result
        } catch {
            if !Task.isCancelled, orderRequest == request { order = nil }
        }
    }
    private func sortedFiles(_ snapshot: KelvinVaultBrowseSnapshot) -> [VaultDocumentSummary] {
        // Keep the displayed order during a sort change. A new snapshot is
        // already newest-first from the store and has its own safe row IDs.
        guard let order, order.request.revision == snapshot.revision else { return snapshot.documents }
        return order.indices.map { snapshot.documents[$0] }
    }
    private func chooseType(_ type: KelvinFileIdentity.Kind?) {
        guard type != fileType else { return }
        clearFileSelection()
        KelvinHaptics.selection()
        fileType = type
    }
    private func chooseCategory(_ category: VaultDocumentCategory?) {
        guard category != documentCategory else { return }
        clearFileSelection()
        KelvinHaptics.selection()
        documentCategory = category
    }
    private func capsule(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(LocalizedStringKey(title)).font(.subheadline.weight(.medium)).fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 16).padding(.vertical, 6).frame(minHeight: KelvinDesign.target)
                .foregroundStyle(selected ? KelvinDesign.accentLabel(accentName) : Color.primary)
                .background(selected ? KelvinDesign.accentFill(accentName) : KelvinDesign.surface, in: Capsule())
                .animation(KelvinMotion.feedback(reduceMotion), value: selected)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private var fileFilters: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Type").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    capsule("All", selected: fileType == nil) { chooseType(nil) }
                    ForEach(KelvinFileIdentity.Kind.allCases, id: \.self) { type in
                        capsule(type.label, selected: fileType == type) { chooseType(type) }
                    }
                }
            }
            Text("Category").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    capsule("All", selected: documentCategory == nil) { chooseCategory(nil) }
                    ForEach(semanticCategories, id: \.self) { category in
                        capsule(category.rawValue.capitalized, selected: documentCategory == category) { chooseCategory(category) }
                    }
                }
            }
            HStack {
                Menu {
                    Picker("Sort by", selection: $fileSort) {
                        Text("Name").tag("name"); Text("Date").tag("date"); Text("Size").tag("size"); Text("Type").tag("type")
                    }
                    Toggle("Reverse order", isOn: $reverseSort)
                } label: { Label("Sort by", systemImage: "arrow.up.arrow.down").font(.subheadline).frame(minHeight: KelvinDesign.target) }
                Spacer()
                Button {
                    KelvinHaptics.selection()
                    let value = gridLayout ? "list" : "grid"
                    if fileType == .photos { photoLayout = value } else { fileLayout = value }
                } label: { Image(systemName: gridLayout ? "list.bullet" : "square.grid.2x2").frame(width: 44, height: 44) }
                    .accessibilityLabel(Text(LocalizedStringKey(gridLayout ? "List view" : "Grid view")))
            }.foregroundStyle(.primary)
        }
    }
    private var workspaceMenu: some View {
        Menu {
            ForEach(state.workspaces) { space in
                Button { Task { await state.select(space.id) } } label: {
                    if space.id == workspace { Label(space.name, systemImage: "checkmark") } else { Text(space.name) }
                }
            }
            Divider()
            Button { workspaceEditor = .init(workspace: nil) } label: { Label("Create workspace", systemImage: "plus") }
            if let current = state.workspaces.first(where: { $0.id == workspace }) {
                Button { workspaceEditor = .init(workspace: current) } label: { Label("Rename workspace", systemImage: "pencil") }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.stack"); Text(state.workspaces.first { $0.id == workspace }?.name ?? "").lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }.font(.subheadline.weight(.medium)).foregroundStyle(.primary).padding(.horizontal, 12).frame(minHeight: KelvinDesign.target)
                .background(KelvinDesign.surface, in: Capsule())
        }.disabled(state.busy || busy).accessibilityLabel("Workspace")
            .accessibilityValue(Text(verbatim: state.workspaces.first { $0.id == workspace }?.name ?? ""))
    }
    private func fileMetadata(_ document: VaultDocumentSummary) -> some View {
        let layout = largeText ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            Text(verbatim: identity(document).format)
            if !largeText { Text(verbatim: "·").accessibilityHidden(true) }
            KelvinLocalizedByteCount(bytes: Int64(document.byteCount))
        }.font(.caption).foregroundStyle(.secondary).lineLimit(largeText ? nil : 1)
    }
    @ViewBuilder private func moveMenu(_ ids: [UUID]) -> some View {
        Menu {
            ForEach(semanticCategories, id: \.self) { category in
                Button(LocalizedStringKey(category.rawValue.capitalized)) { mutateFiles(ids, action: .category(category)) }
            }
            if state.workspaces.contains(where: { $0.id != workspace }) {
                Divider()
                ForEach(state.workspaces.filter { $0.id != workspace }) { target in
                    Button { moveRequest = .init(ids: ids, destination: target) } label: { Label(target.name, systemImage: "square.stack") }
                }
            }
        } label: { Label("Move", systemImage: "folder") }
    }
    @ViewBuilder private func fileActions(_ document: VaultDocumentSummary) -> some View {
        Button { openDocument(document) } label: { Label("Open", systemImage: "lock.open") }
        if isPass(document) {
            Button { openDocument(document, share: true) } label: { Label("Share encrypted file", systemImage: "square.and.arrow.up") }
        } else {
            Button { exportRequest = .init(ids: [document.id], encryptedOnly: false) } label: { Label("Share a copy", systemImage: "square.and.arrow.up") }
        }
        Button { renameText = (document.title as NSString).deletingPathExtension; passRename = document } label: { Label("Rename", systemImage: "pencil") }
        Button { toggleFavorite(document.id) } label: { Label(LocalizedStringKey(favoriteIDs.contains(document.id) ? "Remove from favorites" : "Add to favorites"), systemImage: "star") }
        Button { togglePin(document.id) } label: { Label(LocalizedStringKey(pinnedIDs.contains(document.id) ? "Unpin" : "Pin"), systemImage: "pin") }
        moveMenu([document.id])
        Button { mutateFiles([document.id], action: .duplicate) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        Button { fileInfo = document } label: { Label("File information", systemImage: "info.circle") }
        Button { selectingFiles = true; selectedFiles = [document.id] } label: { Label("Select", systemImage: "checkmark.circle") }
        Button(role: .destructive) { deletingDocument = document } label: { Label("Delete", systemImage: "trash") }
    }
    private func fileActionMenu(_ document: VaultDocumentSummary) -> some View {
        Menu { fileActions(document) } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
            .accessibilityLabel("File actions").disabled(busy || state.busy)
    }
    private func fileTap(_ document: VaultDocumentSummary) {
        if selectingFiles { toggleFileSelection(document.id) } else { openDocument(document) }
    }
    private func fileSelectionIndicator(_ id: UUID) -> some View {
        Image(systemName: selectedFiles.contains(id) ? "checkmark.circle.fill" : "circle")
            .font(.title2).foregroundStyle(selectedFiles.contains(id) ? Color.accentColor : .secondary)
            .accessibilityHidden(true)
    }
    private func fileCard(_ document: VaultDocumentSummary, grid: Bool) -> some View {
        Group {
            if grid {
                VStack(alignment: .leading, spacing: 8) {
                    Button { fileTap(document) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            KelvinFilePreview(state: state, workspace: workspace, document: document, size: 104, previewPixels: 320, thumbnailRequested: documentFilter && (fileType == .photos || fileType == .videos)).frame(maxWidth: .infinity)
                            Text(document.cardTitle ?? document.title).font(.subheadline.weight(.semibold)).lineLimit(largeText ? nil : 2).frame(maxWidth: .infinity, alignment: .leading)
                            fileMetadata(document)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(busy || state.busy)
                        .accessibilityAddTraits(selectingFiles && selectedFiles.contains(document.id) ? .isSelected : [])
                    HStack {
                        Image(systemName: "lock").font(.caption)
                        if pinnedIDs.contains(document.id) { Image(systemName: "pin.fill").font(.caption) }
                        Spacer()
                        if selectingFiles {
                            Button { toggleFileSelection(document.id) } label: {
                                fileSelectionIndicator(document.id).frame(width: 44, height: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("Select")
                                .accessibilityAddTraits(selectedFiles.contains(document.id) ? .isSelected : [])
                                .disabled(busy || state.busy)
                        }
                        else { fileActionMenu(document) }
                    }
                }
            } else {
                HStack(spacing: 4) {
                    Button { fileTap(document) } label: {
                        let row = largeText ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
                        row {
                            if selectingFiles { fileSelectionIndicator(document.id) }
                            KelvinFilePreview(state: state, workspace: workspace, document: document, thumbnailRequested: documentFilter && (fileType == .photos || fileType == .videos))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(document.cardTitle ?? document.title).font(.headline).lineLimit(largeText ? nil : 2)
                                if document.cardTitle != nil { Text(document.title).font(.caption).foregroundStyle(.secondary).lineLimit(largeText ? nil : 1) }
                                fileMetadata(document)
                            }
                            if !largeText { Spacer(minLength: 0) }
                            if pinnedIDs.contains(document.id) { Image(systemName: "pin.fill").font(.caption) }
                            if !largeText { Image(systemName: "lock").font(.caption) }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(busy || state.busy)
                        .accessibilityAddTraits(selectingFiles && selectedFiles.contains(document.id) ? .isSelected : [])
                    if !selectingFiles { fileActionMenu(document) }
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay { if selectingFiles && selectedFiles.contains(document.id) { RoundedRectangle(cornerRadius: 32).strokeBorder(Color.accentColor, lineWidth: 2) } }
        .contextMenu { if unlocked && !selectingFiles && !busy && !state.busy { fileActions(document) } }
        .accessibilityAddTraits(selectingFiles && selectedFiles.contains(document.id) ? .isSelected : [])
        .privacySensitive()
    }
    private func nativeFileRow(_ document: VaultDocumentSummary) -> some View {
        fileCard(document, grid: false)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if !selectingFiles && !busy && !state.busy && unlocked {
                    Button(role: .destructive) { deletingDocument = document } label: { Label("Delete", systemImage: "trash") }
                    Button { toggleFavorite(document.id) } label: { Label("Favorites", systemImage: favoriteIDs.contains(document.id) ? "star.slash" : "star") }.tint(.orange)
                    Button { moreFile = document } label: { Label("More", systemImage: "ellipsis") }.tint(.gray)
                }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                if !selectingFiles && !busy && !state.busy && unlocked {
                    Button { togglePin(document.id) } label: { Label(LocalizedStringKey(pinnedIDs.contains(document.id) ? "Unpin" : "Pin"), systemImage: "pin") }.tint(Color.accentColor)
                    Button { moveChoices = [document.id] } label: { Label("Move", systemImage: "folder") }.tint(.gray)
                }
            }
    }
    private var selectionBar: some View {
        HStack(spacing: 12) {
            let ids = selectedFiles.sorted { $0.uuidString < $1.uuidString }
            Button { favoriteIDs.formUnion(selectedFiles); UserDefaults.standard.set(favoriteIDs.map(\.uuidString).sorted(), forKey: favoriteKey); clearFileSelection() } label: { Image(systemName: "star").frame(width: 44, height: 44) }.accessibilityLabel("Add to favorites")
            moveMenu(ids).labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
            Button { exportRequest = .init(ids: ids, encryptedOnly: documents.filter { selectedFiles.contains($0.id) }.allSatisfy(isPass)) } label: { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }.accessibilityLabel("Share a copy")
            Button(role: .destructive) { batchDelete = ids } label: { Image(systemName: "trash").frame(width: 44, height: 44) }.accessibilityLabel("Delete")
        }.font(.title3).foregroundStyle(.primary).padding(.horizontal, 16).padding(.vertical, 4)
            .kelvinGlass().disabled(selectedFiles.isEmpty || busy || state.busy)
    }
    @State private var importingDocument = false
    @State private var previewDocument: VaultDocument?
    @State private var deletingDocument: VaultDocumentSummary?
    @State private var selectingPassRecords = false
    @State private var selectedPassRecords = Set<UUID>()
    @State private var passCreation: KelvinVaultPassCreationRequest?
    @State private var passPreview: KelvinVaultPassPreviewRequest?
    @State private var passRename: VaultDocumentSummary?
    @State private var renameText = ""
    private func isPass(_ document: VaultDocumentSummary) -> Bool {
        KelvinVaultProjection.claims(name: document.title, mediaType: document.mediaType)
    }
    private func beginPass(_ ids: Set<UUID>) {
        guard unlocked, !busy, !state.busy, !ids.isEmpty else { return }
        hide(); passCreation = .init(ids: ids)
    }
    private func togglePassRecord(_ id: UUID) {
        guard unlocked, !busy, !state.busy else { return }
        if !selectedPassRecords.insert(id).inserted { selectedPassRecords.remove(id) }
        KelvinHaptics.selection()
    }
    private func label(_ k: VaultItem.Kind) -> String { KelvinVaultMatches.kindLabel(k) }
    private func symbol(_ k: VaultItem.Kind) -> String { switch k { case .password: return "lock"; case .secureNote: return "note.text"; case .apiKey: return "key" } }
    private var searchQuery: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matchingRequest: KelvinVaultMatches.Request? {
        guard unlocked, !searchQuery.isEmpty, let snapshot else { return nil }
        return .init(revision: snapshot.revision, query: searchQuery)
    }
    private func matchLocally() async {
        guard let request = matchingRequest, let snapshot else { matches = nil; return }
        guard matches?.request != request else { return }
        do {
            let result = try await KelvinBackground.run {
                try KelvinVaultMatches(request: request, snapshot: snapshot)
            }
            guard !Task.isCancelled, matchingRequest == request else { return }
            matches = result
        } catch {
            // Matching is in memory. Cancellation belongs to a newer query,
            // an authorization change, or a disappearing view.
            if !Task.isCancelled, matchingRequest == request { matches = nil }
        }
    }
    private var addMenu: some View {
        Menu {
            Button { startAdding(.password) } label: { Label("Password", systemImage: "lock") }
            Button { startAdding(.secureNote) } label: { Label("Secure note", systemImage: "note.text") }
            Button { startAdding(.apiKey) } label: { Label("Access key", systemImage: "key") }
            Button { importingDocument = true } label: { Label("Document", systemImage: "doc.text") }
            Button { beginPass(Set(items.map(\.id))) } label: { Label("Create Kelvin Pass", systemImage: "doc.badge.plus") }.disabled(items.isEmpty)
        } label: {
            Image(systemName: "plus").font(.system(size: 22, weight: .medium))
                .accessibilityLabel("Add protected item")
        }.disabled(!unlocked || busy || state.busy).accessibilityIdentifier("kelvin.vault.add")
    }
    private func startAdding(_ selected: VaultItem.Kind) {
        guard unlocked, !busy else { return }
        title = ""; username = ""; secret = ""; kind = selected; adding = true
    }
    private func categoryTile(_ category: KelvinVaultCategory, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        extraTile(category.title, symbol: category.symbol, color: category.color, count: count, selected: selected, action: action)
    }
    private func extraTile(_ title: String, symbol: String, color: Color = .accentColor, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous)
        return Button {
            if !selected { KelvinHaptics.selection() }
            action()
            searchCategoriesExpanded = false
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: symbol).font(.title2.weight(.medium)).foregroundStyle(color).accessibilityHidden(true)
                    Spacer()
                    KelvinLocalizedNumber(number: count).font(.headline).monospacedDigit()
                }
                Text(LocalizedStringKey(title)).font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)
            }.foregroundStyle(.primary).padding(16).frame(maxWidth: .infinity, minHeight: 106, alignment: .topLeading)
                .background(KelvinDesign.surface, in: shape)
                .overlay {
                    shape.strokeBorder(selected ? KelvinDesign.accent(accentName) : Color.clear, lineWidth: 2)
                        .animation(KelvinMotion.feedback(reduceMotion), value: selected)
                }.contentShape(shape)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("kelvin.vault." + title)
    }
    @ViewBuilder private var vaultDashboardRows: some View {
        if loadFailed {
            HStack {
                Text("Vault unavailable").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Retry") { Task { await reload(force: true) } }.font(.subheadline).disabled(isRefreshing)
            }
        }
        if !rootDashboard {
            KelvinGlassSearch(prompt: KelvinLanguage.text("Search Vault", locale: locale), text: $search, onSubmit: { semanticSearch() })
        }
        if !searchQuery.isEmpty && !documentFilter && semanticJob == nil {
            Text("Search runs on your device, without ChatGPT.").font(.caption).foregroundStyle(.secondary)
            if rootDashboard && !items.isEmpty { Button("Search by meaning") { semanticSearch() }.font(.caption).disabled(state.busy) }
        }
        if semanticJob != nil || !semanticNotice.isEmpty {
            HStack {
                if semanticJob != nil { ProgressView().controlSize(.small) }
                Text(semanticNotice).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if semanticJob != nil { Button("Cancel") { semanticJob?.cancel(); semanticJob = nil; semanticIDs = nil; semanticNotice = "" }.font(.caption) }
            }
        }
        let headerLayout = largeText ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
        headerLayout {
            Text("Vault").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if !largeText { Spacer() }
            if isRefreshing { ProgressView().controlSize(.small) }
            if rootDashboard { workspaceMenu }
            else { Label(LocalizedStringKey(state.vaultCloudEnabled ? "Encrypted Vault" : "On device"), systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary) }
        }
        if rootDashboard { Label(LocalizedStringKey(state.vaultCloudEnabled ? "Encrypted Vault" : "On device"), systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary) }
        if let snapshot {
            if searchQuery.isEmpty { categoryGrid(snapshot) }
            else {
                DisclosureGroup("Category", isExpanded: $searchCategoriesExpanded) { categoryGrid(snapshot) }
            }
        }
        headerLayout {
            Text(LocalizedStringKey(favoritesOnly ? "Favorites" : recentOnly ? "Recent items" : documentFilter ? (fileType?.label ?? "All files") : filter.map(label) ?? "All")).font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if !largeText { Spacer() }
            if favoritesOnly || recentOnly || documentFilter || filter != nil { Button("All") { resetCategory() }.font(.subheadline).frame(minHeight: KelvinDesign.target) }
            if !rootDashboard { addMenu }
            if !selectingFiles && (selectingPassRecords || (!documentFilter && !items.isEmpty)) {
                Button(LocalizedStringKey(selectingPassRecords ? "Cancel" : "Select")) {
                    clearFileSelection(); selectingPassRecords.toggle(); selectedPassRecords = []; hide()
                }.font(.subheadline).frame(minHeight: KelvinDesign.target).disabled(busy || state.busy)
            }
        }.buttonStyle(.borderless)
    }
    private func categoryGrid(_ snapshot: KelvinVaultBrowseSnapshot) -> some View {
        LazyVGrid(columns: categoryColumns, spacing: 12) {
            categoryTile(.passwords, count: snapshot.itemCounts[.password, default: 0], selected: !favoritesOnly && !recentOnly && !documentFilter && filter == .password) { resetCategory(); filter = .password }
            categoryTile(.accessKeys, count: snapshot.itemCounts[.apiKey, default: 0], selected: !favoritesOnly && !recentOnly && !documentFilter && filter == .apiKey) { resetCategory(); filter = .apiKey }
            categoryTile(.documents, count: snapshot.fileCounts[.documents, default: 0], selected: documentFilter && fileType == .documents) { resetCategory(); documentFilter = true; fileType = .documents }
            categoryTile(.notes, count: snapshot.itemCounts[.secureNote, default: 0], selected: !favoritesOnly && !recentOnly && !documentFilter && filter == .secureNote) { resetCategory(); filter = .secureNote }
            extraTile("Photos", symbol: "photo", count: snapshot.fileCounts[.photos, default: 0], selected: documentFilter && fileType == .photos) { resetCategory(); documentFilter = true; fileType = .photos }
            extraTile("All files", symbol: "folder", count: snapshot.documents.count, selected: documentFilter && fileType == nil && documentCategory == nil) { resetCategory(); documentFilter = true }
            extraTile("Favorites", symbol: "star", count: favoriteIDs.intersection(snapshot.ids).count, selected: favoritesOnly) { resetCategory(); favoritesOnly = true }
            extraTile("Recent items", symbol: "clock", count: snapshot.recentCount, selected: recentOnly) { resetCategory(); recentOnly = true }
        }
    }
    @ViewBuilder private var vaultResultsRows: some View {
        if let request = matchingRequest, matches?.request != request {
            ProgressView().frame(maxWidth: .infinity, minHeight: 44)
        } else if let snapshot {
            results(snapshot, matching: searchQuery.isEmpty ? nil : matches)
        }
    }
    @ViewBuilder private func results(_ snapshot: KelvinVaultBrowseSnapshot, matching: KelvinVaultMatches?) -> some View {
        let cardIDs = semanticIDs ?? matching?.items
        let matched = snapshot.items.filter { !documentFilter && (filter == nil || $0.kind == filter) && (!favoritesOnly || favoriteIDs.contains($0.id)) && (!recentOnly || $0.lastRevealedAt != nil) && (cardIDs?.contains($0.id) ?? true) }
        let visible = recentOnly ? matched.sorted { ($0.lastRevealedAt ?? .distantPast) > ($1.lastRevealedAt ?? .distantPast) } : matched
        if documentFilter { fileFilters }
        let visibleDocuments = sortedFiles(snapshot).filter { document in
            (documentFilter || filter == nil) && (matching?.documents.contains(document.id) ?? true) &&
            (!documentFilter || KelvinFileIdentity.matches(kind: snapshot.fileIdentities[document.id]?.kind ?? .other, category: document.category?.rawValue, typeFilter: fileType, categoryFilter: documentCategory?.rawValue)) &&
            (!favoritesOnly || favoriteIDs.contains(document.id))
        }
        if visible.isEmpty && visibleDocuments.isEmpty && semanticJob == nil && !isRefreshing && !loadFailed {
            VStack(spacing: 8) {
                Image(systemName: searchQuery.isEmpty ? "lock.shield" : "magnifyingglass").font(.title2).foregroundStyle(.tertiary)
                Text(LocalizedStringKey(searchQuery.isEmpty ? "No protected items here yet." : "No matching protected items.")).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).padding(.vertical, 16)
        }
        if !visibleDocuments.isEmpty && !selectingPassRecords {
            HStack {
                if selectingFiles {
                    Button("Select all shown") { selectedFiles = Set(visibleDocuments.map(\.id)) }
                    Spacer(); KelvinLocalizedNumber(number: selectedFiles.count)
                    Button("Cancel") { clearFileSelection() }
                } else {
                    Spacer(); Button("Select files") { selectingFiles = true; selectedFiles = []; selectingPassRecords = false; selectedPassRecords = [] }
                }
            }.font(.subheadline).buttonStyle(.borderless).disabled(busy || state.busy)
        }
        if selectingPassRecords && !documentFilter {
            HStack {
                Button("Select all shown") { selectedPassRecords.formUnion(visible.map(\.id)) }
                Spacer()
                KelvinLocalizedNumber(number: selectedPassRecords.count).monospacedDigit()
            }.font(.subheadline)
            KelvinPrimaryButton(title: "Create Kelvin Pass") { beginPass(selectedPassRecords) }
                .disabled(selectedPassRecords.isEmpty || busy || state.busy)
        }
        credentialRows(visible)
        documentRows(visibleDocuments)
    }
    @ViewBuilder private func credentialRows(_ visible: [VaultItemSummary]) -> some View {
        ForEach(visible) { item in
            if selectingPassRecords {
                Button { togglePassRecord(item.id) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selectedPassRecords.contains(item.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading) { Text(item.title).font(.headline); Text(LocalizedStringKey(label(item.kind))).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                    }.kelvinCard()
                }.buttonStyle(.plain).accessibilityAddTraits(selectedPassRecords.contains(item.id) ? .isSelected : [])
            } else {
                SecureVaultNativeCard(state: state, item: item)
                    .contextMenu { Button(LocalizedStringKey(favoriteIDs.contains(item.id) ? "Remove from favorites" : "Add to favorites")) { toggleFavorite(item.id) }; Button("Edit") { editingMetadata = item }; Button("Export to Kelvin Pass") { beginPass([item.id]) }; Button("Delete", role: .destructive) { deleting = item } }
            }
        }
    }
    private struct FilePair: Identifiable {
        let id: UUID
        let documents: [VaultDocumentSummary]
    }
    private func documentPairs(_ documents: [VaultDocumentSummary]) -> [FilePair] {
        stride(from: 0, to: documents.count, by: 2).map { offset in
            FilePair(id: documents[offset].id, documents: Array(documents[offset..<min(offset + 2, documents.count)]))
        }
    }
    @ViewBuilder private func documentRows(_ visibleDocuments: [VaultDocumentSummary]) -> some View {
        if (documentFilter || filter == nil) && !selectingPassRecords {
            let containsPass = visibleDocuments.contains(where: isPass)
            if containsPass || (searchQuery.isEmpty && !favoritesOnly && !recentOnly && fileType == nil && documentCategory == nil) {
                HStack {
                    Text("Kelvin Documents").font(.title3.weight(.semibold)); Spacer()
                    Button { beginPass(Set(items.map(\.id))) } label: { Image(systemName: "plus.circle").font(.title2) }.accessibilityLabel("Create Kelvin Pass").disabled(items.isEmpty || busy || state.busy)
                }
                if !containsPass { Text("Create a protected interactive document from your Vault records.").font(.subheadline).foregroundStyle(.secondary).kelvinCard() }
            }
            if gridLayout && documentFilter && dynamicType >= .xxLarge {
                ForEach(visibleDocuments) { document in fileCard(document, grid: true) }
            } else if gridLayout && documentFilter {
                // Keep each pair an independent native list row instead of measuring an unbounded nested grid.
                ForEach(documentPairs(visibleDocuments)) { pair in
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(pair.documents) { document in
                            fileCard(document, grid: true).frame(maxWidth: .infinity)
                        }
                        if pair.documents.count == 1 { Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true) }
                    }
                }
            } else {
                ForEach(visibleDocuments) { document in nativeFileRow(document) }
            }

        }
    }
    private var vaultList: AnyView {
        AnyView(List {
            Group {
            if !unlocked && !state.vaultFaceIDEnabled {
                if unlocking { ProgressView().frame(maxWidth: .infinity).padding() } else { Button("Retry") { unlockEntry() }.kelvinGlass() }
            } else if !unlocked {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "lock.shield").font(.system(size: 34, weight: .medium)).foregroundStyle(Color.accentColor)
                    Text(LocalizedStringKey(entryCategory?.title ?? "Private Vault")).font(.title.weight(.semibold))
                    Text("Your Vault is locked").font(.subheadline).foregroundStyle(.secondary)
                    KelvinPrimaryButton(title: "Unlock Vault") { unlockEntry() }.disabled(unlocking)
                    if unlocking { ProgressView().frame(maxWidth: .infinity) }
                }.kelvinCard()
                LazyVGrid(columns: categoryColumns, spacing: 12) {
                    ForEach(KelvinVaultCategory.allCases, id: \.self) { category in
                        KelvinVaultCategoryTile(category: category) { unlockCategory(category) }.disabled(unlocking)
                    }
                }
            } else if snapshot == nil {
                VStack(spacing: 12) {
                    if isRefreshing || unlocking { ProgressView() }
                    else {
                        if loadFailed { Text("Vault unavailable").font(.subheadline).foregroundStyle(.secondary) }
                        Button("Retry") { Task { await reload(force: true) } }.buttonStyle(.bordered)
                    }
                }.frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                vaultDashboardRows
                vaultResultsRows
            }
            if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary) }
            }.listRowSeparator(.hidden).listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 7, leading: 20, bottom: 7, trailing: 20))
        }.listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 4) { if selectingFiles && unlocked { selectionBar.padding(.bottom, 6) } })
    }
    private var vaultPresentation: AnyView {
        AnyView(vaultList
        .toolbar {
            if rootDashboard && unlocked {
                ToolbarItem(placement: .topBarTrailing) { addMenu }
            }
        }
        .onAppear { attached = true; activateVaultView() }
        .task(id: browseLoadKey) {
            guard browseLoadKey != nil else { return }
            await reload()
        }
        .task(id: matchingRequest) { await matchLocally() }
        .task(id: orderRequest) { await sortLocally() }
        .refreshable {
            if unlocked { await reload(force: true) }
            else { unlockEntry() }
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
            guard unlocked, case let .success(url) = result else { return }
            hide(); let request = generation; let w = workspace
            busy = true
            Task { @MainActor in
                defer { busy = false }
                do {
                    let document = try await KelvinBackground.run { try KelvinVaultFileReader.read(url, workspace: w) }
                    guard unlocked, generation == request, scenePhase == .active, state.workspace == w else { return }
                    try await state.addVaultDocument(document)
                    notice = ""; await reload()
                } catch { if unlocked && generation == request { notice = "File is invalid or exceeds the 50 MB limit." } }
            }
        }
        .fullScreenCover(item: $previewDocument) { document in KelvinPassDocumentViewer(document: document) }
        .sheet(item: $passCreation) { request in
            KelvinVaultPassCreateSheet(state: state, workspace: workspace, ids: request.ids, items: items.filter { request.ids.contains($0.id) }) {
                selectingPassRecords = false; selectedPassRecords = []; documentFilter = true; filter = nil; documentCategory = nil; fileType = nil
                Task { await reload() }
            }
        }
        .sheet(item: $passPreview) { request in KelvinVaultProtectedPassViewer(state: state, document: request.document, shareOnAppear: request.share) }
        .alert("Rename file", isPresented: Binding(get: { passRename != nil }, set: { if !$0 { passRename = nil; renameText = "" } })) {
            TextField("File name", text: $renameText).autocorrectionDisabled()
            Button("Save") { if let target = passRename { let name = renameText; mutateFiles([target.id], action: .rename(name)) }; passRename = nil; renameText = "" }
            Button("Cancel", role: .cancel) { passRename = nil; renameText = "" }
        } message: { Text("Only the file name changes. The encrypted contents stay the same.") }
        .confirmationDialog("Delete this private document?", isPresented: Binding(get: { deletingDocument != nil }, set: { if !$0 { deletingDocument = nil } })) {
            Button("Delete", role: .destructive) { if let document = deletingDocument { mutateFiles([document.id], action: .delete) }; deletingDocument = nil }
            Button("Cancel", role: .cancel) { deletingDocument = nil }
        })
    }
    private var managementPresentation: AnyView {
        AnyView(vaultPresentation
        .confirmationDialog("File actions", isPresented: Binding(get: { moreFile != nil }, set: { if !$0 { moreFile = nil } })) {
            if let file = moreFile {
                Button("Open") { moreFile = nil; openDocument(file) }
                Button("Duplicate") { moreFile = nil; mutateFiles([file.id], action: .duplicate) }
                Button(LocalizedStringKey(pinnedIDs.contains(file.id) ? "Unpin" : "Pin")) { moreFile = nil; togglePin(file.id) }
                Button("Select files") { moreFile = nil; selectingFiles = true; selectedFiles = [file.id] }
            }
            Button("Cancel", role: .cancel) { moreFile = nil }
        }
        .confirmationDialog("Move", isPresented: Binding(get: { !moveChoices.isEmpty }, set: { if !$0 { moveChoices = [] } })) {
            let ids = moveChoices
            ForEach(semanticCategories, id: \.self) { category in
                Button(LocalizedStringKey(category.rawValue.capitalized)) { moveChoices = []; mutateFiles(ids, action: .category(category)) }
            }
            ForEach(state.workspaces.filter { $0.id != workspace }) { target in
                Button(target.name) { moveChoices = []; mutateFiles(ids, action: .move(target.id)) }
            }
            Button("Cancel", role: .cancel) { moveChoices = [] }
        } message: {
            Text("The destination is verified before the original is deleted.")
            Text("Links to the original file may stop working.")
        }
        .confirmationDialog("Delete selected files?", isPresented: Binding(get: { !batchDelete.isEmpty }, set: { if !$0 { batchDelete = [] } })) {
            let ids = batchDelete
            Button("Delete", role: .destructive) { batchDelete = []; mutateFiles(ids, action: .delete) }
            Button("Cancel", role: .cancel) { batchDelete = [] }
        }
        .confirmationDialog("Move to another workspace?", isPresented: Binding(get: { moveRequest != nil }, set: { if !$0 { moveRequest = nil } })) {
            if let move = moveRequest { Button("Move") { moveRequest = nil; mutateFiles(move.ids, action: .move(move.destination.id)) } }
            Button("Cancel", role: .cancel) { moveRequest = nil }
        } message: { if let move = moveRequest { Text(move.destination.name); Text("The destination is verified before the original is deleted."); Text("Links to the original file may stop working.") } }
        .sheet(item: $fileInfo) { document in
            NavigationStack { Form {
                LabeledContent("Name", value: document.title)
                LabeledContent("Type", value: identity(document).format)
                LabeledContent("Size") { KelvinLocalizedByteCount(bytes: Int64(document.byteCount)) }
                LabeledContent("Date") { Text(document.createdAt, style: .date) }
                if let category = document.category { LabeledContent("Category") { Text(LocalizedStringKey(category.rawValue.capitalized)) } }
            }.navigationTitle("File information").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { fileInfo = nil } } } }.privacySensitive()
        }
        .sheet(item: $workspaceEditor) { request in
            KelvinWorkspaceEditor(state: state, request: request)
        }
        .confirmationDialog("Export selected files?", isPresented: Binding(get: { exportRequest != nil }, set: { if !$0 { exportRequest = nil } })) {
            if let request = exportRequest { Button("Share a copy") { exportRequest = nil; prepareFileExport(request) } }
            Button("Cancel", role: .cancel) { exportRequest = nil }
        } message: {
            if exportRequest?.encryptedOnly == true { Text("Kelvin Pass files stay encrypted.") }
            else { Text("Ordinary exported files are not encrypted outside Kelvin.") }
        }
        .sheet(item: $exportSession, onDismiss: { clearFileExport() }) { share in KelvinVaultFileShare(urls: share.urls) })
    }
    var body: some View {
        managementPresentation
        .onChange(of: rootActive) { _, active in
            if active { attached = true; activateVaultView() }
            else { attached = false; lockVault() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { lockVault() }
            else if phase == .active { activateVaultView() }
            else { hide(); previewDocument = nil; fileInfo = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in lockVault() }
        .onChange(of: state.sessionExpired) { _, expired in if expired { lockVault() } }
        .onChange(of: state.workspace) { _, selected in if selected != workspace { lockVault() } }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in lockVault(); activateVaultView() }
        .onChange(of: state.vaultAuthorized) { _, allowed in
            if !allowed && state.vaultFaceIDEnabled { lockVault() }
            else if allowed { activateVaultView() }
        }
        .onChange(of: search) { _, _ in
            searchCategoriesExpanded = false
            clearFileSelection()
            semanticJob?.cancel(); semanticJob = nil; semanticIDs = nil; semanticNotice = ""
        }
        .onChange(of: documentFilter) { _, _ in semanticJob?.cancel(); semanticJob = nil; semanticIDs = nil; semanticNotice = "" }
        .onChange(of: filter) { _, _ in semanticJob?.cancel(); semanticJob = nil; semanticIDs = nil; semanticNotice = "" }
        .onChange(of: state.vaultCloudGeneration) { _, _ in if unlocked { hide() } }
        .onDisappear {
            // A legitimate full-screen document presentation must not dismiss itself.
            if rootActive && (previewDocument != nil || passPreview != nil || passCreation != nil || adding || importingDocument || editingMetadata != nil || fileInfo != nil || workspaceEditor != nil || exportSession != nil) { hide() }
            else { attached = false; lockVault() }
        }
        .confirmationDialog("Delete protected item?",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }})) {
            Button("Delete",role:.destructive) { if let item = deleting { hide(); perform { try await state.removeVaultItem(item.id,workspace:workspace) } }; deleting = nil }
            Button("Cancel",role:.cancel) { deleting = nil }
        }
    }
    private func activateVaultView() {
        guard attached, rootActive, scenePhase == .active, state.workspace == workspace,
              !state.sessionExpired, UIApplication.shared.isProtectedDataAvailable else { return }
        refreshFileFlags()
        if !state.vaultFaceIDEnabled || state.vaultAuthorized || (entryCategory != nil && !didApplyRequest) { unlockEntry() }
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
        guard attached, rootActive, !unlocking, scenePhase == .active, state.workspace == workspace,
              !state.sessionExpired, UIApplication.shared.isProtectedDataAvailable else { return }
        if authorizedEpoch == state.vaultAuthorizationEpoch && unlocked {
            if snapshot == nil || loadFailed { Task { await reload() } }
            return
        }
        unlocking = true; notice = ""
        let attempt = UUID()
        entryGeneration = attempt
        entryTask = Task { @MainActor in
            defer { if entryGeneration == attempt { unlocking = false; entryTask = nil } }
            do {
                try await state.authorizeVaultAccess()
                try Task.checkCancellation()
                guard entryGeneration == attempt, attached, rootActive, scenePhase == .active,
                      state.workspace == workspace, state.vaultAuthorized, !state.sessionExpired else { return }
                authorizedEpoch = state.vaultAuthorizationEpoch
                if !didApplyRequest {
                    didApplyRequest = true
                    if preferred != nil || showDocuments { filter = preferred; documentFilter = showDocuments }
                    applyRequest()
                }
                // The browseLoadKey task is the only automatic loader. Calling
                // reload here as well used to race it during initial entry.
            } catch {
                if !Task.isCancelled && entryGeneration == attempt {
                    if (try? state.requireVaultSession()) == nil { state.invalidateVaultBrowseSnapshot(); authorizedEpoch = nil }
                    notice = "Authentication was not completed."
                }
            }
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
    private func reload(force: Bool = false) async {
        guard unlocked, let key = browseLoadKey else { return }
        if !force, snapshot?.key == key, !loadFailed {
            reconcileSelection()
            return
        }
        let reloadID = UUID()
        reloadGeneration = reloadID
        isRefreshing = true; loadFailed = false
        defer { if reloadGeneration == reloadID { isRefreshing = false } }
        do {
            _ = try await state.loadVaultBrowseSnapshot(workspace: workspace, force: force)
            guard !Task.isCancelled, unlocked, reloadGeneration == reloadID, browseLoadKey == key else { return }
            reconcileSelection()
        } catch {
            guard !Task.isCancelled, unlocked, reloadGeneration == reloadID, browseLoadKey == key else { return }
            // Even cancellation at the same revision must return to a retryable state.
            loadFailed = true
        }
    }
    private func reconcileSelection() {
        let records = selectedPassRecords.intersection(items.map(\.id))
        let files = selectedFiles.intersection(documents.map(\.id))
        if records != selectedPassRecords { selectedPassRecords = records }
        if files != selectedFiles { selectedFiles = files }
    }
    private func semanticSearch() {
        guard semanticJob == nil, unlocked, !documentFilter, !state.busy, !items.isEmpty else { return }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        semanticIDs = nil; semanticNotice = KelvinLanguage.text("Searching Vault by meaning…")
        semanticJob = Task { @MainActor in
            defer { if !Task.isCancelled { semanticJob = nil } }
            do {
                let result = try await state.searchVaultCards(query, workspace: workspace, model: nil, persist: false)
                try Task.checkCancellation()
                guard unlocked, scenePhase == .active, search.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                semanticIDs = Set(result.map(\.id)); semanticNotice = result.isEmpty ? KelvinLanguage.text("No precise match. Describe the credential more specifically.") : ""
            } catch {
                if !Task.isCancelled && unlocked { semanticNotice = KelvinLanguage.text("Request blocked or failed. Check your text and connection.") }
            }
        }
    }
    // Local view teardown only. Account-level cache is revoked by real security boundaries.
    private func lockVault() {
        entryGeneration = UUID(); entryTask?.cancel(); entryTask = nil
        reloadGeneration = UUID(); isRefreshing = false; loadFailed = false; notice = ""
        clearFileSelection(); batchDelete = []; moveChoices = []; moreFile = nil; moveRequest = nil
        fileInfo = nil; workspaceEditor = nil; exportRequest = nil; clearFileExport()
        secret = ""; username = ""; title = ""; adding = false; importingDocument = false
        deleting = nil; deletingDocument = nil; passCreation = nil; passPreview = nil
        passRename = nil; renameText = ""; selectingPassRecords = false; selectedPassRecords = []
        matches = nil; order = nil; searchCategoriesExpanded = false
        semanticJob?.cancel(); semanticJob = nil; semanticIDs = nil; semanticNotice = ""
        editingMetadata = nil; authorizedEpoch = nil; unlocking = false; previewDocument = nil
        if !rootDashboard && !search.isEmpty { search = "" }
        hide()
    }
    private func hide() { generation = UUID(); timer?.cancel(); timer = nil; revealed = nil; revealID = nil }
    private func perform(refresh: Bool = true, _ operation: @escaping @MainActor () async throws -> Void) {
        guard unlocked, !busy else { return }
        let epoch = state.vaultAuthorizationEpoch, entry = entryGeneration
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await operation()
                guard unlocked, state.vaultAuthorizationEpoch == epoch, entryGeneration == entry else { return }
                notice = ""
                if refresh { await reload() }
            } catch {
                if unlocked, state.vaultAuthorizationEpoch == epoch, entryGeneration == entry { notice = "Operation not authorized or unavailable" }
            }
        }
    }
    private func clearFileExport() {
        if let folder = exportFolder { try? FileManager.default.removeItem(at: folder) }
        exportFolder = nil; exportSession = nil
    }
    private func prepareFileExport(_ request: FileExportRequest) {
        guard unlocked, !busy, !state.busy, !request.ids.isEmpty, Set(request.ids).isSubset(of: Set(documents.map(\.id))) else { return }
        let token = generation
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let share = try await state.prepareVaultFileExport(request.ids, workspace: workspace, encryptedOnly: request.encryptedOnly)
                guard unlocked, generation == token, state.workspace == workspace, scenePhase == .active else { try? FileManager.default.removeItem(at: share.folder); return }
                exportFolder = share.folder; exportSession = share
            } catch { if unlocked, generation == token { notice = "Unable to prepare file export." } }
        }
    }
    private func openDocument(_ document: VaultDocumentSummary, share: Bool = false) {
        hide(); let request = generation
        perform(refresh: false) {
            let result = try await state.loadPassDocument(document.id, workspace: workspace)
            guard unlocked, generation == request, scenePhase == .active, state.workspace == workspace else { return }
            if KelvinVaultProjection.claims(result.bytes) || KelvinVaultProjection.claims(name: result.title, mediaType: result.mediaType) {
                passPreview = .init(document: result, share: share)
            } else if !share { previewDocument = result }
        }
    }
    private func reveal(_ item:VaultItemSummary) {
        hide(); let request = generation
        perform(refresh: false) {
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
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack { VaultItemSections(state: state, workspace: workspace, search: $search, request: intent)
            .safeAreaInset(edge: .top) { Text("This request stays on your device. Enter protected information here, never in a chat.").font(.subheadline).foregroundStyle(.secondary).padding(12) }
            .navigationTitle("Private Vault").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } } }.privacySensitive()
    }
}

// MARK: - Native secure chat attachments (never part of ComposerSubmission or cloud memory)
import PhotosUI
import CoreTransferable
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
            HStack {
                Spacer(minLength: 48)
                HStack(spacing: 9) {
                    Image(systemName: "lock.shield.fill").foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Protected attachment").font(.subheadline.weight(.medium))
                        HStack(spacing: 4) { KelvinLocalizedNumber(number: count); Text("Hidden values") }
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 13).padding(.vertical, 10)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(KelvinDesign.line, lineWidth: 0.5) }
            }.privacySensitive()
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
    var descriptionGoesToModel = false
    var body: some View {
        if !flow.fields.isEmpty {
            HStack(spacing: 10) {
                Button { flow.capture = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield.fill").font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 38, height: 38)
                            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("Protected attachment").font(.subheadline.weight(.medium))
                                KelvinLocalizedNumber(number: flow.fields.count).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(LocalizedStringKey(descriptionGoesToModel ? "Only your description goes to ChatGPT" : "Values stay on device"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.frame(minHeight: 48).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Button { flow.clearDraft() } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary).frame(width: 44, height: 44)
                }.buttonStyle(.plain).accessibilityLabel("Remove protected attachment")
            }
            .padding(.leading, 10).padding(.vertical, 5)
            .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(KelvinDesign.line, lineWidth: 0.5) }
            .padding(.horizontal, 18).privacySensitive()
        }
    }
}

@MainActor struct SecureVaultNativeCard: View {
    @ObservedObject var state: AppState
    let item: VaultItemSummary
    var compact = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var owner = UUID()
    @State private var window = VaultRevealWindow()
    @State private var value: String?
    @State private var task: Task<Void,Never>?
    @State private var timeout: Task<Void,Never>?
    @State private var copyFeedback: Task<Void,Never>?
    @State private var copied = false
    @State private var notice = false
    private var accent: Color { Color.accentColor }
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
                    ForEach(item.fields) { field in protectedField(field) }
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
    private func protectedField(_ field: VaultFieldSummary) -> some View {
        let visible = revealed(field.id)
        let layout = dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 0))
        return VStack(alignment: .leading, spacing: 3) {
            Text(LocalizedStringKey(field.label)).font(.caption).foregroundStyle(.secondary)
            layout {
                Button { toggle(field) } label: {
                    HStack(spacing: 0) {
                        Text(verbatim: visible ? (value ?? "") : "••••••••••••")
                            .font(.system(.subheadline, design: .monospaced))
                            .lineLimit(visible ? nil : 1)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.leading, 10).privacySensitive().accessibilityHidden(true)
                        Image(systemName: visible ? "eye.slash" : "eye")
                            .frame(width: 44, height: 44).accessibilityHidden(true)
                    }.contentShape(Rectangle())
                }.accessibilityLabel(visible ? Text("Hide protected value") : Text("Reveal securely"))
                    .accessibilityValue(Text(LocalizedStringKey(field.label)))
                Button { copy(field) } label: {
                    Image(systemName: copied && visible ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(visible ? accent : Color.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(Text("Copy securely")).accessibilityValue(Text(LocalizedStringKey(field.label)))
                    .disabled(!revealed(field.id))
            }.buttonStyle(.plain).disabled(task != nil)
                .background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
    private var cardLifecycle: some View {
        cardContent
            .onChange(of: phase) { _, phase in if phase != .active { hide() } }
            .onChange(of: state.workspace) { _, _ in hide() }
            .onChange(of: state.vaultAuthorized) { _, authorized in if !authorized { hide() } }
            .onChange(of: state.vaultAuthorizationEpoch) { _, _ in hide() }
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
                KelvinHaptics.soft()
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
        KelvinHaptics.success()
        let token = window.token
        withAnimation(KelvinMotion.feedback(reduceMotion)) { copied = true }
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
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "lock.shield.fill").font(.system(size: 22, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 48, height: 48)
                            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                        Text("Values are never sent to ChatGPT. Add a screenshot here, not in the regular chat.")
                            .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(spacing: 0) {
                        ForEach($fields) { $field in
                            VStack(alignment: .leading, spacing: 8) {
                                KelvinChoiceField(title: "Type", symbol: "tag", selection: $field.label, options: labels.map { ($0, $0) })
                                SecureField("Secret", text: $field.value)
                                    .font(.body).textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                                    .padding(12).frame(minHeight: 48)
                                    .background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                                if fields.count > 1 {
                                    Button("Remove", role: .destructive) { let id = field.id; fields.removeAll { $0.id == id } }.font(.caption)
                                }
                            }.padding(14)
                            if field.id != fields.last?.id { Divider().padding(.horizontal, 14) }
                        }
                        Button { fields.append(.init()) } label: {
                            Label("Add field", systemImage: "plus").font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 48)
                        }.buttonStyle(.plain).padding(.horizontal, 14).disabled(fields.count >= 12)
                    }.background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    PhotosPicker(selection: $photo, matching: .images) { [reading] in
                        HStack {
                            Label("Read screenshot privately", systemImage: "photo")
                            Spacer()
                            if reading { ProgressView().controlSize(.small) }
                            else { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                        }.font(.subheadline.weight(.medium)).padding(14).frame(minHeight: 50)
                            .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 16))
                    }.buttonStyle(.plain).disabled(reading)
                    if !hint.isEmpty { Text(hint).font(.caption).foregroundStyle(.secondary) }
                    if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.caption).foregroundStyle(.secondary) }
                }.padding(20)
            }.scrollDismissesKeyboard(.interactively)
                .navigationTitle("Add password").navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Button("Attach") { flow.fields = fields.filter { !$0.value.isEmpty }; flow.hint = hint; dismiss() }
                        .buttonStyle(KelvinCapsuleAction())
                        .disabled(reading || !fields.contains { !$0.value.isEmpty } || fields.contains { $0.value.utf8.count > 8192 })
                        .padding(.horizontal, 20).padding(.vertical, 12)
                        .background(KelvinDesign.background)
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }.privacySensitive()
        .photosPicker(isPresented: $pickerPresented, selection: $photo, matching: .images)
        .onAppear { if !flow.fields.isEmpty { fields = flow.fields; hint = flow.hint }; if flow.openPhoto { flow.openPhoto = false; pickerPresented = true } }
        .onChange(of: photo) { _, item in if let item { read(item) } }
        .onChange(of: phase) { _, value in if value == .background { clear(); dismiss() } }
        .onDisappear { clear() }
    }
    private func clear() { task?.cancel(); task = nil; reading = false; fields = []; photo = nil; hint = "" }
    private func read(_ item: PhotosPickerItem) {
        task?.cancel(); reading = true; notice = ""
        task = Task { @MainActor in
            defer { if !Task.isCancelled { reading = false; photo = nil } }
            do {
                guard let photo = try await item.loadTransferable(type: KelvinPrivatePhoto.self) else { throw KelvinError.invalidInput }
                let output = try await KelvinBackground.run { try SecureScreenshot.read(photo.bytes) }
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

/// PhotosPicker supplies a temporary file; reject size before allocating its bytes.
struct KelvinPrivatePhoto: Transferable, Sendable {
    let bytes: Data
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image, shouldAttemptToOpenInPlace: false) { received in
            let size = try received.file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= 25_000_000 else { throw KelvinError.invalidInput }
            return Self(bytes: try KelvinBoundedFile.read(received.file, expected: size, limit: 25_000_000))
        }
    }
}

enum SecureScreenshot {
    struct Output: Sendable { let hint: String; let labels: [String]; let fields: [VaultSecretField] }
    static func read(_ data: Data) throws -> Output {
        try Task.checkCancellation()
        guard data.count <= 25_000_000, let image = KelvinImageBudget.thumbnail(data, pixels: 4096) else { throw KelvinError.invalidInput }
        let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate; request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
        let lines = (request.results ?? []).prefix(4000).compactMap { $0.topCandidates(1).first?.string }.map { String($0.prefix(8192)) }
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
                    Button("Sync encrypted Vault now") { Task { await state.syncVaultCloud() } }.disabled(state.vaultCloudBusy || state.passOfflineMode)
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

private struct KelvinVaultPassPreviewRequest: Identifiable {
    let id = UUID()
    let document: VaultDocument
    let share: Bool
}

/// Bounded, coordinated file import. Never create a plaintext copy of a Kelvin Pass.
enum KelvinVaultFileReader {
    static func read(_ url: URL, workspace: UUID) throws -> VaultDocument {
        guard url.isFileURL else { throw KelvinError.invalidInput }
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<VaultDocument, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinated in
            result = Result { try readLocal(coordinated, workspace: workspace) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw KelvinError.invalidInput }
        return try result.get()
    }
    private static func readLocal(_ url: URL, workspace: UUID) throws -> VaultDocument {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard properties.isRegularFile == true, let size = properties.fileSize, size > 0, size <= VaultDocument.maximumBytes else { throw KelvinError.budgetExceeded }
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let bytes = try KelvinBoundedFile.read(url, expected: size, limit: VaultDocument.maximumBytes)
        if KelvinVaultProjection.claims(bytes) || KelvinVaultProjection.claims(name: url.lastPathComponent, mediaType: type) {
            _ = try KelvinPassEnvelope.decode(bytes)
            let name = try KelvinVaultProjection.filename((url.lastPathComponent as NSString).deletingPathExtension)
            return try VaultDocument(workspace: workspace, title: name, mediaType: KelvinVaultProjection.mimeType, bytes: bytes)
        }
        return try VaultDocument(workspace: workspace, title: url.lastPathComponent, mediaType: type, bytes: bytes)
    }
}

private struct KelvinVaultPassCreationRequest: Identifiable {
    let id = UUID()
    let ids: Set<UUID>
}

/// Creates a portable, encrypted copy. Source Vault cards are never modified.
@MainActor struct KelvinVaultPassCreateSheet: View {
    @ObservedObject var state: AppState
    let workspace: UUID
    let ids: Set<UUID>
    let items: [VaultItemSummary]
    let onCreated: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var title = ""
    @State private var filename = "Kelvin Document"
    @State private var password = ""
    @State private var confirmation = ""
    @State private var selected = Set<UUID>()
    @State private var recordQuery = ""
    @State private var initialized = false
    @State private var job: Task<Void, Never>?
    @State private var failure = false
    @State private var recoveryKey = ""
    @State private var recoverySaved = false
    private var ready: Bool {
        state.workspace == workspace && state.vaultAuthorized && !state.sessionExpired && !selected.isEmpty && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.utf8.count <= KelvinPassLimits.maxTitleBytes && (try? KelvinVaultProjection.filename(filename)) != nil && password.count >= 12 && password.utf8.count <= 1024 && password == confirmation && (recoveryKey.isEmpty || recoverySaved) && job == nil && !state.busy && phase == .active
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "lock.doc.fill").font(.system(size: 38)).foregroundStyle(Color.accentColor)
                        Text("Create Kelvin Pass").font(.title2.bold())
                        Text("Create a protected interactive document from your Vault records.").font(.subheadline).foregroundStyle(.secondary)
                    }.kelvinCard()
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Name").font(.headline)
                        TextField("Document title", text: $title).textFieldStyle(.roundedBorder)
                        TextField("File name", text: $filename).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                        Text("The file name is visible outside Kelvin. Choose a non-sensitive name.").font(.caption).foregroundStyle(.secondary)
                    }.kelvinCard()
                    recordSelection
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Archive password").font(.headline)
                        SecureField("Archive password", text: $password).textContentType(.newPassword).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        SecureField("Confirm archive password", text: $confirmation).textContentType(.newPassword).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        Text("Use at least 12 characters. Keep this password separately; Kelvin cannot recover it.").font(.caption).foregroundStyle(.secondary)
                        if recoveryKey.isEmpty {
                            Button("Generate recovery key") { do { recoveryKey = try KelvinPassSecurityEngine.generateRecoveryKey(); recoverySaved = false } catch { failure = true } }
                        } else {
                            Text(verbatim: recoveryKey).font(.system(.footnote, design: .monospaced)).privacySensitive()
                            Button("Copy") { UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: recoveryKey]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(30)]) }
                            Toggle("I saved the recovery key separately", isOn: $recoverySaved)
                            Button("Remove recovery key", role: .destructive) { recoveryKey = ""; recoverySaved = false }
                        }
                        Text("Only selected text records are included. Files, photos and AI history are excluded.").font(.caption).foregroundStyle(.secondary)
                    }.kelvinCard()
                    if failure { Text("Unable to create Kelvin Pass. Check the selected records and try again.").font(.footnote).foregroundStyle(.red) }
                    if job != nil { ProgressView().frame(maxWidth: .infinity) }
                    KelvinPrimaryButton(title: "Create Kelvin Pass") { create() }.disabled(!ready)
                }.padding(KelvinDesign.pageInset).disabled(job != nil)
            }.background(KelvinDesign.dashboardBackground)
            .navigationTitle("Kelvin Pass").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { clear(); dismiss() } } }
        }.privacySensitive().interactiveDismissDisabled(job != nil)
        .task { if !initialized { selected = ids.intersection(items.filter { $0.workspaceID == workspace }.map(\.id)); title = KelvinLanguage.text("Kelvin Document"); initialized = true } }

        .onChange(of: phase) { _, phase in if phase == .background { clear(); dismiss() } }
        .onChange(of: state.sessionExpired) { _, value in if value { clear(); dismiss() } }
        .onChange(of: state.vaultAuthorized) { _, value in if !value { clear(); dismiss() } }
        .onChange(of: state.workspace) { _, value in if value != workspace { clear(); dismiss() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in clear(); dismiss() }
        .onDisappear { clear() }
    }
    private var displayedItems: [VaultItemSummary] {
        items.filter { item in
            item.workspaceID == workspace && KelvinPrivateDocumentSelection.matches(query: recordQuery, metadata: [item.title, item.serviceName ?? "", item.projectName ?? "", item.purpose ?? ""])
        }
    }
    private var recordSelection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("Select records").font(.headline); Spacer(); KelvinLocalizedNumber(number: selected.count) }
            Text("Review the selected records before creating a document.").font(.caption).foregroundStyle(.secondary)
            TextField("Search on device", text: $recordQuery).textFieldStyle(.roundedBorder).autocorrectionDisabled()
            HStack {
                Button("Select shown records") { selected.formUnion(displayedItems.map(\.id)) }.disabled(displayedItems.isEmpty)
                Spacer()
                Button("Clear selection") { selected.removeAll() }.disabled(selected.isEmpty)
            }.font(.footnote)
            if displayedItems.isEmpty { Text("No matching records.").font(.subheadline).foregroundStyle(.secondary) }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(displayedItems) { item in
                    Button {
                        if !selected.insert(item.id).inserted { selected.remove(item.id) }
                    } label: {
                        HStack {
                            Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: item.title).foregroundStyle(.primary)
                                Text(LocalizedStringKey(item.kind == .password ? "Passwords" : item.kind == .apiKey ? "Access keys" : "Secure notes")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }.frame(minHeight: 44)
                    }.buttonStyle(.plain).accessibilityAddTraits(selected.contains(item.id) ? .isSelected : [])
                }
            }
        }.kelvinCard()
    }
    private func clear() { job?.cancel(); job = nil; password = ""; confirmation = ""; recoveryKey = ""; recoverySaved = false; title = ""; selected = []; recordQuery = "" }
    private func create() {
        guard ready else { return }
        let chosen = selected, documentTitle = title, name = filename, secret = password
        let recovery = recoveryKey.isEmpty ? nil : recoveryKey
        password = ""; confirmation = ""; recoveryKey = ""; recoverySaved = false; failure = false
        job = Task { @MainActor in
            defer { job = nil }
            do {
                try await state.createVaultKelvinPass(ids: chosen, workspace: workspace, title: documentTitle, filename: name, password: secret, recoveryKey: recovery)
                guard !Task.isCancelled, phase == .active else { return }
                onCreated(); dismiss()
            } catch { if !Task.isCancelled { failure = true } }
        }
    }
}

/// Authenticated document session with explicit additive import review.
/// No Quick Look or plaintext file is generated for the protected container.
@MainActor struct KelvinVaultProtectedPassViewer: View {
    @ObservedObject var state: AppState
    let document: VaultDocument
    var shareOnAppear = false
    var prefersRecovery = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var password = ""
    @State private var recovery = false
    @State private var presentation: KelvinDocumentPresentation?
    @State private var job: Task<Void, Never>?
    @State private var failure = false
    @State private var shareURL: URL?
    @State private var sharing = false
    @State private var canRecover = false
    @State private var validContainer = false
    @State private var checkedContainer = false
    @State private var shareFailure = false
    @State private var session = KelvinDocumentSession()
    @State private var hostToken: UUID?
    @State private var clipboardChange: Int?
    @State private var copied = false
    @State private var copyNotice: Task<Void, Never>?
    @State private var importPlan: KelvinNativeTransfer.Plan?
    @State private var confirmingImport = false
    @State private var importNotice = ""
    var body: some View {
        Group {
            if let presentation, phase == .active {
                let generation = session.generation
                KelvinNativeRenderer(presentation: presentation, onLock: { if session.generation == generation { lock() } }, onCopy: { copy($0, generation: generation) },
                                     onReviewImport: { reviewImport($0, generation: generation) }, allowsSelectionReview: true, onClose: { if session.status == .locked { dismiss() } })
                    .id(session.generation)
                    .overlay(alignment: .top) {
                        if !importNotice.isEmpty && !copied { Text(importNotice).font(.footnote.weight(.medium)).padding(12).background(.regularMaterial, in: Capsule()).padding(.top, 52).accessibilityAddTraits(.updatesFrequently) }
                        if copied { Text("Copied locally for 30 seconds").font(.footnote.weight(.medium))
                            .padding(12).background(.regularMaterial, in: Capsule()).padding(.top, 52)
                            .allowsHitTesting(false).accessibilityAddTraits(.updatesFrequently) }
                    }
            } else {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            VStack(alignment: .leading, spacing: 12) {
                                Image("KelvinPassDocumentMark").resizable().scaledToFit().frame(width: 82, height: 94).accessibilityHidden(true)
                                Text(document.title).font(.title2.bold()).lineLimit(3)
                                Text("Encrypted document").font(.subheadline).foregroundStyle(.secondary)
                                KelvinLocalizedByteCount(bytes: Int64(document.bytes.count)).font(.caption).foregroundStyle(.secondary)
                            }.kelvinCard()
                            VStack(alignment: .leading, spacing: 12) {
                                if canRecover { Toggle("Use recovery key", isOn: $recovery).onChange(of: recovery) { _, _ in password = ""; failure = false } }
                                if prefersRecovery && checkedContainer && validContainer && !canRecover { Text("This file has no recovery key. Use its password.").font(.footnote).foregroundStyle(.secondary) }
                                SecureField(LocalizedStringKey(recovery ? "Recovery key" : "Archive password"), text: $password).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                                if failure { Text("Unable to unlock this document. Check the password or recovery key.").font(.footnote).foregroundStyle(.red) }
                                if job != nil { ProgressView().frame(maxWidth: .infinity)
                                    Button("Cancel") { lock() } }
                                Text("Document locks after five minutes or when you leave the app.").font(.caption).foregroundStyle(.secondary)
                                KelvinPrimaryButton(title: "Unlock document") { unlock() }.disabled(!validContainer || password.isEmpty || password.utf8.count > 1024 || job != nil || state.busy)
                                if checkedContainer && !validContainer { Text("Invalid or unsupported Kelvin Pass document.").font(.footnote).foregroundStyle(.red) }
                            }.kelvinCard()
                            Button { share() } label: { Label("Share encrypted file", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }.kelvinGlass().disabled(!validContainer || job != nil || state.busy)
                            if shareFailure { Text("Unable to share encrypted file.").font(.footnote).foregroundStyle(.red) }
                            Text("Only the encrypted file is shared. Send the password separately.").font(.caption).foregroundStyle(.secondary)
                        }.padding(KelvinDesign.pageInset)
                    }.background(KelvinDesign.dashboardBackground).navigationTitle("Kelvin Document").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { lock(); dismiss() } } }
                }
            }
        }.privacySensitive()

        .task {
            guard !checkedContainer else { return }
            let bytes = document.bytes
            let checked = await Task.detached(priority: .userInitiated) { () -> (Bool, Bool) in
                guard let envelope = try? KelvinPassEnvelope.decode(bytes) else { return (false, false) }
                return (true, envelope.recoveryWrappedKey != nil)
            }.value
            guard !Task.isCancelled else { return }
            validContainer = checked.0; canRecover = checked.1; checkedContainer = true
            if prefersRecovery && checked.1 { recovery = true }
            if shareOnAppear && checked.0 { share() }
        }
        .task(id: presentation == nil ? nil : session.generation) {
            guard presentation != nil else { return }
            let generation = session.generation
            while !Task.isCancelled, session.generation == generation {
                guard permits(generation) else { lock(); return }
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
        }
        .alert("Review import", isPresented: $confirmingImport) {
            Button("Cancel", role: .cancel) { importPlan = nil }
            if let plan = importPlan, plan.report.added > 0 {
                Button("Import selected records") { commitImport() }
            }
        } message: {
            if let report = importPlan?.report {
                Text(KelvinLanguage.format("New: %lld. Duplicates: %lld. Conflicts: %lld. Deleted: %lld. Unsupported: %lld. Moved to current context: %lld. Existing records will not be replaced.", Int64(report.added), Int64(report.duplicates), Int64(report.conflicts), Int64(report.deleted), Int64(report.unsupported), Int64(report.relocated)))
            }
        }
        .sheet(isPresented: $sharing, onDismiss: cleanupShare) { if let shareURL { KelvinVaultPassShare(url: shareURL) } }
        .onChange(of: phase) { _, value in
            if value == .background { lock(); cleanupShare(); dismiss() }
            else if value != .active {
                // LocalAuthentication may temporarily make the scene inactive during an unlock.
                if presentation != nil { lock() } else { password = "" }
            }
        }
        .onChange(of: state.vaultAuthorized) { _, value in if !value { lock(); cleanupShare(); dismiss() } }
        .onChange(of: state.sessionExpired) { _, value in if value { lock(); cleanupShare(); dismiss() } }
        .onChange(of: state.workspace) { _, value in if value != document.workspaceID { lock(); cleanupShare(); dismiss() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in clearClipboard(); lock(); cleanupShare(); dismiss() }
        .onDisappear { lock(); cleanupShare() }
    }
    private func permits(_ generation: UUID) -> Bool {
        guard phase == .active, let hostToken,
              state.kelvinDocumentAuthorizationToken(workspace: document.workspaceID) == hostToken else { return false }
        return session.permits(generation, now: ProcessInfo.processInfo.systemUptime)
    }
    private func clearClipboard() {
        // Do not erase a later copy made by the user or another app.
        if let clipboardChange, UIPasteboard.general.changeCount == clipboardChange {
            UIPasteboard.general.items = []
        }
        clipboardChange = nil; copyNotice?.cancel(); copyNotice = nil; copied = false
    }
    private func lock() {
        session.lock(); hostToken = nil; job?.cancel(); job = nil; presentation = nil
        importPlan = nil; confirmingImport = false; importNotice = ""
        password = ""; failure = false; shareFailure = false
        if phase == .active { clearClipboard() }
        else {
            // Explicit copy is intended for pasting in another app. Backgrounding locks the
            // viewer but leaves that single item to the OS-enforced 30-second expiration.
            clipboardChange = nil; copyNotice?.cancel(); copyNotice = nil; copied = false
        }
    }
    private func reviewImport(_ ids: Set<UUID>, generation: UUID) {
        guard permits(generation), let token = hostToken, let presentation else { lock(); return }
        importNotice = ""
        do {
            importPlan = try state.previewKelvinImport(presentation, ids: ids, target: document.workspaceID, token: token)
            confirmingImport = true
        } catch { importPlan = nil; importNotice = KelvinLanguage.text("Import failed. Check the password or conflicting records.") }
    }
    private func commitImport() {
        guard permits(session.generation), let token = hostToken, let plan = importPlan else { lock(); return }
        importPlan = nil; confirmingImport = false
        do {
            let count = try state.commitKelvinImport(plan, target: document.workspaceID, token: token)
            importNotice = KelvinLanguage.format("Imported records: %lld.", Int64(count))
        } catch { importNotice = KelvinLanguage.text("Import failed. Check the password or conflicting records.") }
    }
    private func copy(_ field: KelvinField, generation: UUID) {
        guard generation == session.generation else { return }
        guard permits(generation), presentation != nil else { lock(); return }
        clearClipboard()
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: field.value]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(30)])
        clipboardChange = UIPasteboard.general.changeCount; copied = true
        copyNotice = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }; copied = false
            do { try await Task.sleep(nanoseconds: 28_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }; clearClipboard()
        }
    }
    private func unlock() {
        guard validContainer, job == nil, !password.isEmpty, password.utf8.count <= 1024,
              phase == .active, let attempt = session.begin() else { return }
        let key = password, useRecovery = recovery; password = ""; failure = false
        job = Task { @MainActor in
            defer { if session.generation == attempt { job = nil } }
            do {
                let result = try await state.openKelvinPassPresentation(document.bytes, password: useRecovery ? nil : key, recoveryKey: useRecovery ? key : nil)
                guard !Task.isCancelled, session.generation == attempt else { return }
                guard phase == .active, let token = state.kelvinDocumentAuthorizationToken(workspace: document.workspaceID),
                      session.complete(attempt, now: ProcessInfo.processInfo.systemUptime) else { lock(); return }
                hostToken = token; presentation = result
            } catch {
                guard !Task.isCancelled, session.generation == attempt else { return }
                lock(); failure = true
            }
        }
    }
    private func share() {
        guard validContainer, phase == .active, state.vaultAuthorized, !state.sessionExpired, UIApplication.shared.isProtectedDataAvailable, state.workspace == document.workspaceID else { return }
        shareFailure = false
        do {
            let name = try KelvinVaultProjection.filename((document.title as NSString).deletingPathExtension)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KelvinEncryptedShare-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let url = folder.appendingPathComponent(name)
            do { try document.bytes.write(to: url, options: [.atomic, .completeFileProtection]) }
            catch { try? FileManager.default.removeItem(at: folder); throw error }
            shareURL = url; sharing = true
        } catch { shareFailure = true }
    }
    private func cleanupShare() { if let shareURL { try? FileManager.default.removeItem(at: shareURL.deletingLastPathComponent()) }; shareURL = nil; sharing = false }
}
@MainActor private struct KelvinVaultPassShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct FileMoveRequest {
    let ids: [UUID]
    let destination: Workspace
}
private struct FileExportRequest {
    let ids: [UUID]
    let encryptedOnly: Bool
}
private struct WorkspaceEditRequest: Identifiable {
    let id = UUID()
    let workspace: Workspace?
}
@MainActor private struct KelvinWorkspaceEditor: View {
    @ObservedObject var state: AppState
    let request: WorkspaceEditRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var name = ""
    @State private var busy = false
    @State private var failed = false
    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name).autocorrectionDisabled()
                if failed { Text("Operation not authorized or unavailable").foregroundStyle(.secondary) }
            }.navigationTitle(LocalizedStringKey(request.workspace == nil ? "Create workspace" : "Rename workspace"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            busy = true; failed = false
                            let value = name, id = request.workspace?.id
                            Task { @MainActor in
                                defer { busy = false }
                                do { try await state.saveVaultWorkspace(value, rename: id); dismiss() }
                                catch { failed = true }
                            }
                        }.disabled(busy || state.busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 120)
                    }
                }
        }.onAppear { name = request.workspace?.name ?? "" }
            .onChange(of: phase) { _, value in if value == .background { name = ""; dismiss() } }
            .interactiveDismissDisabled(busy).privacySensitive()
    }
}
@MainActor private struct KelvinVaultFileShare: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: urls, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
