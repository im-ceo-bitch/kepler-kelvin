#if canImport(SwiftUI)
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Native SwiftUI document surface. Present with a fresh identity for every unlock.
/// Host must remove this view and drop its authenticated document/presentation on onLock.
/// Host owns session authorization, confirmation, clipboard policy and actual import.
/// No file-supplied code, external URLs, networking, persistent state or automatic clipboard writes.
@MainActor public struct KelvinNativeRenderer: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @State private var presentation: KelvinDocumentPresentation?
    @State private var path: [Route] = []
    @State private var query = ""
    @State private var searchResult: [UUID] = []
    @State private var resultQuery = ""
    @State private var searching = false
    @State private var selection: KelvinDocumentSelection
    @State private var locked = false
    private let onLock: () -> Void
    private let onClose: (() -> Void)?
    private let allowsSelectionReview: Bool
    private let onCopy: ((KelvinField) -> Void)?
    private let onReviewImport: ((Set<UUID>) -> Void)?

    private enum Route: Hashable {
        case section(Int), categories, category(UUID), uncategorized, record(UUID), review
    }
    public init(presentation: KelvinDocumentPresentation, onLock: @escaping () -> Void,
                onCopy: ((KelvinField) -> Void)? = nil, onReviewImport: ((Set<UUID>) -> Void)? = nil,
                allowsSelectionReview: Bool = false, onClose: (() -> Void)? = nil) {
        _presentation = State(initialValue: presentation)
        _selection = State(initialValue: KelvinDocumentSelection(recordOrder: presentation.recordOrder))
        self.allowsSelectionReview = allowsSelectionReview; self.onClose = onClose
        self.onLock = onLock; self.onCopy = onCopy; self.onReviewImport = onReviewImport
    }
    private var selectionEnabled: Bool { allowsSelectionReview || onReviewImport != nil }
    private var words: KelvinRendererWords { KelvinRendererWords(locale: locale) }
    private var accent: Color { colorScheme == .dark ? Color(red: 0.75, green: 0.62, blue: 0.94) : Color(red: 0.475, green: 0.282, blue: 0.773) }
    public var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let presentation, !locked, scenePhase == .active {
                    overview(presentation)
                        .navigationDestination(for: Route.self) { route in destination(route, presentation) }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "lock.shield").font(.largeTitle).foregroundStyle(accent)
                        Text(words["locked"]).font(.headline)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(words["document"])
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if let onClose { Button { lock(); onClose() } label: { Label(words["close"], systemImage: "xmark") } }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(action: lock) { Label(words["lock"], systemImage: "lock.fill") }
                        .disabled(locked)
                }
            }
        }
        .tint(accent)
        .privacySensitive()
        .onChange(of: scenePhase) { phase in if phase != .active { lock() } }
        .onDisappear { lock() }
        .task(id: query) { await runSearch(query) }
        .safeAreaInset(edge: .bottom) {
            if !locked, scenePhase == .active, presentation != nil, selectionEnabled, !selection.ids.isEmpty, path.last != .review {
                Button { path.append(.review) } label: {
                    HStack {
                        Text(words["reviewImport"])
                        Text(selection.ids.count, format: .number).monospacedDigit()
                    }.frame(maxWidth: .infinity).padding(.vertical, 6)
                }.buttonStyle(.borderedProminent).padding().background(.regularMaterial)
            }
        }
    }
    private func lock() {
        guard !locked else { return }
        locked = true; presentation = nil; path = []; query = ""; searchResult = []; resultQuery = ""; selection.clear(); searching = false
        onLock()
    }
    private func runSearch(_ input: String) async {
        guard !locked, let presentation else { return }
        searchResult = []; resultQuery = ""
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { searching = false; return }
        searching = true
        do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
        let worker = Task.detached(priority: .userInitiated) { presentation.search(input) }
        let ids = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        guard !Task.isCancelled, !locked, query == input, scenePhase == .active else { return }
        searchResult = ids; resultQuery = input; searching = false
    }
    private func overview(_ p: KelvinDocumentPresentation) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                header(p)
                if selectionEnabled, !p.recordOrder.isEmpty {
                    HStack {
                        Button(words["selectAll"]) { selection.selectAll() }
                        Spacer()
                        Button(words["clearSelection"]) { selection.clear() }.disabled(selection.ids.isEmpty)
                    }.buttonStyle(.bordered)
                }
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(words["search"], text: $query).autocorrectionDisabled(true).privacySensitive()
                        .onChange(of: query) { new in
                            let bounded = KelvinDocumentPresentation.boundedSearchQuery(new)
                            if bounded != new { query = bounded }
                        }
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel(words["clearSearch"]) }
                }.padding(14).background(cardBackground, in: Capsule())
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if searching || resultQuery != query { ProgressView().frame(maxWidth: .infinity).padding() }
                    else if searchResult.isEmpty { empty(words["noResults"]) }
                    else { records(searchResult, p, layout: .list) }
                } else {
                    if !p.childCategories(of: nil).isEmpty {
                        navigationCard(title: words["categories"], symbol: "folder", count: nil, route: .categories)
                    }
                    ForEach(p.sections.filter { !$0.recordIDs.isEmpty }) { section in
                        navigationCard(title: sectionTitle(section.definition, p), symbol: sectionSymbol(section.definition.source), count: p.schema.showCounts ? section.recordIDs.count : nil, route: .section(section.id))
                    }
                    if p.recordOrder.isEmpty { empty(words["noRecords"]) }
                }
            }.padding(16).frame(maxWidth: 840)
            .frame(maxWidth: .infinity)
        }.background(pageBackground)
    }
    private func header(_ p: KelvinDocumentPresentation) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: "kelvin.").font(.title2.bold())
                Spacer()
                Image(systemName: "lock.shield.fill").font(.title2).accessibilityHidden(true)
            }.foregroundStyle(accent)
            Text(verbatim: p.manifest.title).font(.title.bold()).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            Text(words["authenticated"]).font(.subheadline).foregroundStyle(.secondary)
            if p.schema.header == .summary, p.schema.showCounts {
                HStack(alignment: .firstTextBaseline) {
                    Text(p.recordOrder.count, format: .number).font(.largeTitle.bold()).monospacedDigit()
                    Text(words["records"]).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }.padding(p.schema.header == .summary ? 22 : 16).frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
    }
    @ViewBuilder private func destination(_ route: Route, _ p: KelvinDocumentPresentation) -> some View {
        if !locked, scenePhase == .active {
            switch route {
            case let .section(id):
                if let section = p.sections.first(where: { $0.id == id }) {
                    contentPage(title: sectionTitle(section.definition, p)) { records(section.recordIDs, p, layout: section.definition.layout) }
                } else { empty(words["noRecords"]) }
            case .review:
                contentPage(title: words["reviewImport"]) {
                    Text(words["selectionReviewNotice"]).font(.subheadline).foregroundStyle(.secondary)
                    Text(selection.ids.count, format: .number).font(.title.bold()).monospacedDigit()
                    if selection.ids.isEmpty { empty(words["noRecords"]) }
                    else { records(selection.orderedIDs, p, layout: .list) }
                    if let onReviewImport, !selection.ids.isEmpty {
                        Button(words["continueImport"]) { onReviewImport(selection.ids) }.buttonStyle(.borderedProminent)
                    }
                }
            case .categories:
                contentPage(title: words["categories"]) {
                    categoryRows(nil, p)
                    let ids = p.records(in: nil)
                    if !ids.isEmpty { navigationCard(title: words["uncategorized"], symbol: "tray", count: p.schema.showCounts ? ids.count : nil, route: .uncategorized) }
                }
            case let .category(id):
                if let category = p.category(id) {
                    contentPage(title: category.title) {
                        categoryRows(id, p)
                        records(p.records(in: id), p, layout: .list)
                        if p.childCategories(of: id).isEmpty, p.records(in: id).isEmpty { empty(words["noRecords"]) }
                    }
                } else { empty(words["noRecords"]) }
            case .uncategorized:
                contentPage(title: words["uncategorized"]) { records(p.records(in: nil), p, layout: .list) }
            case let .record(id):
                if let record = p.record(id) {
                    contentPage(title: record.title) {
                        HStack {
                            Label(kindTitle(record.kind), systemImage: kindSymbol(record.kind)).foregroundStyle(accent)
                            Spacer()
                            if record.favorite { Image(systemName: "star.fill").foregroundStyle(accent).accessibilityLabel(words["favorites"]) }
                        }.padding(16).background(cardBackground, in: RoundedRectangle(cornerRadius: 24))
                        ForEach(record.fields.indices, id: \.self) { index in
                            KelvinProtectedFieldView(field: record.fields[index], words: words, cardBackground: cardBackground, accent: accent, onCopy: onCopy)
                        }
                        if selectionEnabled {
                            Button { toggleSelection(id) } label: {
                                Label(selection.ids.contains(id) ? words["deselect"] : words["select"], systemImage: selection.ids.contains(id) ? "checkmark.circle.fill" : "circle")
                                    .frame(maxWidth: .infinity).padding(8)
                            }.buttonStyle(.bordered)
                        }
                    }
                } else { empty(words["noRecords"]) }
            }
        }
    }
    private func contentPage<C: View>(title: String, @ViewBuilder content: () -> C) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text(verbatim: title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
                content()
            }.padding(16).frame(maxWidth: 840).frame(maxWidth: .infinity)
        }.background(pageBackground).navigationTitle(words["document"])
    }
    @ViewBuilder private func categoryRows(_ parent: UUID?, _ p: KelvinDocumentPresentation) -> some View {
        ForEach(p.childCategories(of: parent), id: \.self) { id in
            if let category = p.category(id) {
                navigationCard(title: category.title, symbol: "folder", count: nil, route: .category(id))
            }
        }
    }
    @ViewBuilder private func records(_ ids: [UUID], _ p: KelvinDocumentPresentation, layout: KelvinSectionLayout) -> some View {
        if layout == .grid {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                ForEach(ids, id: \.self) { id in if let record = p.record(id) { recordCard(record) } }
            }
        } else {
            ForEach(ids, id: \.self) { id in if let record = p.record(id) { recordCard(record) } }
        }
    }
    private func recordCard(_ record: KelvinRecord) -> some View {
        HStack(spacing: 10) {
            Button { path.append(.record(record.id)) } label: {
                HStack(spacing: 12) {
                    Image(systemName: kindSymbol(record.kind)).font(.title3).foregroundStyle(accent).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: record.title).font(.headline).foregroundStyle(.primary).lineLimit(3)
                        Text(kindTitle(record.kind)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if record.favorite { Image(systemName: "star.fill").font(.caption).foregroundStyle(accent).accessibilityLabel(words["favorites"]) }
                    Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.secondary).accessibilityHidden(true)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if selectionEnabled {
                Button { toggleSelection(record.id) } label: {
                    Image(systemName: selection.ids.contains(record.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(accent).frame(minWidth: 44, minHeight: 44)
                }.buttonStyle(.plain).accessibilityLabel(selection.ids.contains(record.id) ? words["deselect"] : words["select"])
            }
        }.padding(16).frame(minHeight: 68).background(cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
    private func navigationCard(title: String, symbol: String, count: Int?, route: Route) -> some View {
        Button { path.append(route) } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title2).foregroundStyle(accent).frame(width: 34).accessibilityHidden(true)
                Text(verbatim: title).font(.headline).foregroundStyle(.primary)
                Spacer(minLength: 0)
                if let count { Text(count, format: .number).foregroundStyle(.secondary).monospacedDigit() }
                Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.secondary).accessibilityHidden(true)
            }.padding(18).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading).contentShape(Rectangle())
                .background(cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }.buttonStyle(.plain)
    }
    private func empty(_ title: String) -> some View {
        VStack(spacing: 8) { Image(systemName: "tray").font(.title2); Text(title).font(.subheadline) }
            .foregroundStyle(.secondary).padding(30).frame(maxWidth: .infinity)
    }
    private func toggleSelection(_ id: UUID) {
        guard presentation?.record(id) != nil else { return }
        selection.toggle(id)
    }
    private func sectionTitle(_ section: KelvinInterfaceSection, _ p: KelvinDocumentPresentation) -> String {
        if let title = section.title { return title }
        switch section.source {
        case .remaining: return words["other"]
        case .favorites: return words["favorites"]
        case let .kind(kind): return kindTitle(kind)
        case let .category(id, _): return p.category(id)?.title ?? words["categories"]
        case let .record(id): return p.record(id)?.title ?? words["records"]
        }
    }
    private func sectionSymbol(_ source: KelvinSectionSource) -> String {
        switch source {
        case .remaining: return "tray.full"
        case .favorites: return "star"
        case let .kind(kind): return kindSymbol(kind)
        case .category: return "folder"
        case .record: return "doc.text"
        }
    }
    private func kindTitle(_ kind: KelvinRecordKind) -> String {
        switch kind {
        case .account: return words["accounts"]
        case .note: return words["notes"]
        case .digitalKey: return words["keys"]
        case .bankCard: return words["cards"]
        case .authentication: return words["codes"]
        case .personalText: return words["texts"]
        }
    }
    private func kindSymbol(_ kind: KelvinRecordKind) -> String {
        switch kind {
        case .account: return "person.crop.circle"
        case .note: return "note.text"
        case .digitalKey: return "key"
        case .bankCard: return "creditcard"
        case .authentication: return "checkmark.shield"
        case .personalText: return "doc.text"
        }
    }
    private var cardBackground: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #elseif os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color.secondary.opacity(0.08)
        #endif
    }
    private var pageBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #elseif os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color.clear
        #endif
    }
}

/// Field values are always initially masked, even for a non-secret hint in the payload.
/// File content cannot reveal a field or trigger copy. Large values are paged for bounded layout.
@MainActor private struct KelvinProtectedFieldView: View {
    let field: KelvinField
    let words: KelvinRendererWords
    let cardBackground: Color
    let accent: Color
    let onCopy: ((KelvinField) -> Void)?
    @State private var revealed = false
    @State private var page = 0
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: field.label).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            if revealed, scenePhase == .active {
                Text(verbatim: visibleValue).font(.body.monospaced()).fixedSize(horizontal: false, vertical: true).privacySensitive()
                if pageCount > 1 {
                    HStack {
                        Button { page -= 1 } label: { Image(systemName: "chevron.backward") }.disabled(page == 0).accessibilityLabel(words["previous"])
                        Spacer()
                        Text("\(page + 1) / \(pageCount)").font(.caption).monospacedDigit()
                        Spacer()
                        Button { page += 1 } label: { Image(systemName: "chevron.forward") }.disabled(page + 1 >= pageCount).accessibilityLabel(words["next"])
                    }
                }
            } else {
                Text(verbatim: "••••••••").font(.body.monospaced()).accessibilityLabel(words["hidden"])
            }
            HStack {
                Button { revealed.toggle(); page = 0 } label: { Label(revealed ? words["hide"] : words["reveal"], systemImage: revealed ? "eye.slash" : "eye") }
                Spacer()
                if revealed, scenePhase == .active, let onCopy {
                    Button { onCopy(field) } label: { Label(words["copy"], systemImage: "doc.on.doc") }
                }
            }.buttonStyle(.bordered).tint(accent)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .privacySensitive().onDisappear { revealed = false; page = 0 }
            .task(id: revealed) {
                guard revealed else { return }
                do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                revealed = false; page = 0
            }
            .onChange(of: scenePhase) { phase in if phase != .active { revealed = false; page = 0 } }
    }
    private var pageCount: Int { max(1, (field.value.unicodeScalars.count + 4095) / 4096) }
    private var visibleValue: String { String(String.UnicodeScalarView(field.value.unicodeScalars.dropFirst(page * 4096).prefix(4096))) }
}
#endif
