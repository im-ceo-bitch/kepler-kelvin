#if canImport(UIKit)
    import SwiftUI
    import UIKit

    /// Semantic type styles let the host provide Kelvin colors and localized actions.
    public struct KelvinRichResponseTheme {
        public var localize: (String) -> String = { $0 }
        public var bodyFont: Font
        public var headingFonts: [Font]
        public var codeFont: Font
        public var foreground: Color = .primary
        public var secondary: Color = .secondary
        public var link: Color = .primary
        public var quoteBar: Color = .secondary.opacity(0.25)
        public var codeBackground: Color = .secondary.opacity(0.10)
        public var rule: Color = .secondary.opacity(0.25)
        public var blockSpacing: CGFloat = 22
        public var lineSpacing: CGFloat = 5
        public var listSpacing: CGFloat = 8
        public var tableColumnWidth: CGFloat = 150
        public init(bodySize: CGFloat = 17) {
            bodyFont = bodySize == 17 ? .body : .system(size: bodySize)
            headingFonts = [Font.title2, .title3, .headline, .headline, .headline, .headline].map { $0.weight(.semibold) }
            codeFont = .system(.subheadline, design: .monospaced)
        }
    }

    public struct KelvinRichResponseView: View {
        public let document: MarkdownDocumentModel
        public var theme: KelvinRichResponseTheme
        private let interactive: Bool
        private let allowsLocalChecklistEdits: Bool
        private let checklistState: [String: Bool]
        private let onChecklist: ((String, Bool) -> Void)?
        private let onAction: (MarkdownAction) -> Void
        private let copyCode: (@MainActor (String) async -> Bool)?
        @ScaledMetric(relativeTo: .body) private var columnScale: CGFloat = 1
        @State private var cellCopyTask: Task<Void, Never>?
        private let imageContent: ((MarkdownImage) -> AnyView)?
        private let unsupportedContent: ((MarkdownUnsupportedKind, String) -> AnyView)?
        public init(
            document: MarkdownDocumentModel, theme: KelvinRichResponseTheme = .init(),
            imageContent: ((MarkdownImage) -> AnyView)? = nil,
            unsupportedContent: ((MarkdownUnsupportedKind, String) -> AnyView)? = nil,
            interactive: Bool = true, checklistState: [String: Bool] = [:], onChecklist: ((String, Bool) -> Void)? = nil,
            allowsLocalChecklistEdits: Bool = true,
            copyCode: (@MainActor (String) async -> Bool)? = nil,
            onAction: @escaping (MarkdownAction) -> Void = { _ in }
        ) {
            self.document = document
            self.interactive = interactive
            self.theme = theme
            self.imageContent = imageContent
            self.unsupportedContent = unsupportedContent
            self.onAction = onAction
            self.allowsLocalChecklistEdits = allowsLocalChecklistEdits
            self.copyCode = copyCode
            self.checklistState = checklistState; self.onChecklist = onChecklist
        }
        public init(
            _ source: String, theme: KelvinRichResponseTheme = .init(),
            onAction: @escaping (MarkdownAction) -> Void = { _ in }
        ) { self.init(document: .init(source: source), theme: theme, onAction: onAction) }
        public var body: some View {
            blocks(document.blocks).foregroundStyle(theme.foreground)
                .environment(
                    \.openURL,
                    OpenURLAction { url in
                        guard interactive else { return .handled }
                        if let local = MarkdownAction.decodePresentationURL(url) {
                            onAction(local)
                        } else {
                            onAction(.openLink(url))
                        }
                        return .handled
                    })
                .onDisappear { cancelCellCopy() }
                .onChange(of: interactive) { _, enabled in if !enabled { cancelCellCopy() } }
                .onChange(of: document.source) { _, _ in cancelCellCopy() }
        }
        private func blocks(_ blocks: [MarkdownBlock], path: String = "") -> some View {
            VStack(alignment: .leading, spacing: theme.blockSpacing) {
                ForEach(blocks.indices, id: \.self) { index in
                    render(blocks[index], path: path + String(index) + ".")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        private func inline(_ content: [MarkdownInline], font: Font? = nil,
                            alignment: NSTextAlignment = .natural) -> some View {
            SelectableInlineCode(content: .inline(content), font: font ?? theme.bodyFont, theme: theme,
                interactive: interactive, copyCode: copyCode, onAction: onAction, alignment: alignment)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        private func paragraphParts(_ content: [MarkdownInline]) -> [[MarkdownInline]] {
            var parts: [[MarkdownInline]] = [], run: [MarkdownInline] = []
            for item in content {
                if case .image = item {
                    if !run.isEmpty { parts.append(run); run = [] }
                    parts.append([item])
                } else { run.append(item) }
            }
            if !run.isEmpty { parts.append(run) }
            return parts
        }
        private func render(_ block: MarkdownBlock, path: String) -> AnyView {
            switch block {
            case .paragraph(let content):
                if let imageContent, content.contains(where: { if case .image = $0 { return true }; return false }) {
                    let parts = paragraphParts(content)
                    return AnyView(VStack(alignment: .leading, spacing: 8) {
                        ForEach(parts.indices, id: \.self) { index in
                            let part = parts[index]
                            if part.count == 1, case .image(let image) = part[0] { imageContent(image) }
                            else { inline(part) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading))
                }
                return AnyView(inline(content))
            case .heading(let level, let content):
                return AnyView(
                    inline(
                        content,
                        font: (theme.headingFonts.isEmpty
                            ? theme.bodyFont.bold()
                            : theme.headingFonts[min(max(level - 1, 0), theme.headingFonts.count - 1)])
                    ).accessibilityAddTraits(.isHeader))
            case .rule:
                return AnyView(Rectangle().fill(theme.rule).frame(height: 1).accessibilityLabel(theme.localize("Horizontal rule")))
            case .quote(let children):
                return AnyView(
                    HStack(alignment: .top, spacing: 14) { blocks(children, path: path) }.padding(.leading, 17).overlay(
                        alignment: .leading
                    ) { Rectangle().fill(theme.quoteBar).frame(width: 4) }.accessibilityIdentifier("markdown.quote"))
            case .list(let start, let items):
                return AnyView(
                    VStack(alignment: .leading, spacing: theme.listSpacing) {
                        ForEach(items.indices, id: \.self) { index in
                            let item = items[index]
                            HStack(alignment: .top, spacing: item.checked == nil ? 10 : 2) {
                                if let initial = item.checked {
                                    let key = path + String(index) + ".99999"
                                    let checked = checklistState[key] ?? initial
                                    Button { onChecklist?(key, !checked) } label: {
                                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                            .frame(minWidth: 44, minHeight: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!interactive || onChecklist == nil)
                                    .accessibilityLabel(Text(verbatim: item.blocks.first?.plainText ?? ""))
                                    .accessibilityValue(theme.localize(checked ? "Checked" : "Not checked"))
                                } else {
                                    Text(start.map { "\($0 + index)." } ?? "•").font(theme.bodyFont).frame(minWidth: 18, alignment: .trailing)
                                }
                                blocks(item.blocks, path: path + String(index) + ".")
                                    .frame(minHeight: item.checked == nil ? 0 : 44, alignment: .leading)
                            }
                        }
                    }.accessibilityIdentifier("markdown.list"))
            case .code(let language, let content):
                if language == "kelvin-card" {
                    if let card = KelvinResponseCard.parse(content) {
                        return AnyView(KelvinInteractiveResponseCard(card: card, path: path, persisted: checklistState,
                            onChecklist: onChecklist, localize: theme.localize)
                            .disabled(!interactive || (card.kind == .checklist && !allowsLocalChecklistEdits && onChecklist == nil))
                            .id(path))
                    }
                    return AnyView(DisclosureGroup(theme.localize("Open content")) {
                        inline([.text(content)], font: theme.codeFont)
                    }.disabled(!interactive))
                }
                return AnyView(KelvinResponseCodeCard(language: language, content: content, theme: theme,
                    interactive: interactive, copyCode: copyCode, onAction: onAction))
            case .table(let header, let rows, let alignments):
                let widths = MarkdownTableLayout.widths(header: header, rows: rows,
                    columnWidth: theme.tableColumnWidth, scale: columnScale)
                // Supply column context to short data cells without changing what
                // is selected or copied. Compute headings once for the table.
                let columnNames = header.map { $0.map(\.plainText).joined().trimmingCharacters(in: .whitespacesAndNewlines) }
                return AnyView(
                    ScrollView(.horizontal) {
                        VStack(spacing: 0) {
                            tableRow(
                                header, widths: widths, alignments: alignments,
                                header: true)
                            Rectangle().fill(theme.rule).frame(height: 1)
                            ForEach(rows.indices, id: \.self) { index in
                                tableRow(
                                    rows[index], widths: widths, alignments: alignments,
                                    header: false, columnNames: columnNames)
                                Rectangle().fill(theme.rule).frame(height: 0.5)
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .accessibilityIdentifier("markdown.table"))
            case .unsupported(let kind, let source):
                if let unsupportedContent { return unsupportedContent(kind, source) }
                return AnyView(
                    inline([.text(source)], font: theme.codeFont).contextMenu {
                        if interactive {
                            Button(theme.localize("Open content")) { onAction(.unsupported(kind: kind, source: source)) }
                        }
                    })
            }
        }
        private func tableRow(
            _ cells: [[MarkdownInline]], widths: [CGFloat], alignments: [MarkdownColumnAlignment],
            header: Bool, columnNames: [String] = []
        ) -> some View {
            HStack(alignment: .top, spacing: 0) {
                ForEach(cells.indices, id: \.self) { index in
                    let alignment = index < alignments.count ? alignments[index] : .left
                    let width = index < widths.count ? widths[index] : theme.tableColumnWidth
                    tableCell(cells[index], font: header ? theme.bodyFont.bold() : theme.bodyFont,
                        alignment: alignment, column: columnNames.indices.contains(index) ? columnNames[index] : "")
                        .padding(.horizontal, 8)
                        .frame(width: width, alignment: alignment == .right ? .trailing : alignment == .center ? .center : .leading)
                        .padding(.vertical, 10)
                        .accessibilityAddTraits(header ? .isHeader : [])
                }
            }
        }
        // Keep short data cells lightweight, including when a table has hundreds of rows.
        // Full prose, code and links retain the native partial-selection view.
        @ViewBuilder private func tableCell(_ cell: [MarkdownInline], font: Font,
                                            alignment: MarkdownColumnAlignment, column: String) -> some View {
            if cell.isEmpty {
                Color.clear.frame(height: 1).accessibilityHidden(true)
            } else if cell.count == 1, case .text(let value) = cell[0], value.utf8.count <= 96 {
                let spoken = column.isEmpty || column == value ? value : column + ", " + value
                let label = Text(verbatim: value).font(font)
                    .accessibilityLabel(Text(verbatim: spoken))
                    .multilineTextAlignment(alignment == .right ? .trailing : alignment == .center ? .center : .leading)
                    .lineSpacing(theme.lineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
                if !interactive { label }
                else if let copyCode {
                    label.contextMenu {
                        Button(theme.localize("Copy")) { copyCell(value, using: copyCode) }
                    }.accessibilityAction(named: Text(theme.localize("Copy"))) {
                        copyCell(value, using: copyCode)
                    }
                } else { label.textSelection(.enabled) }
            } else {
                inline(cell, font: font,
                    alignment: alignment == .right ? .right : alignment == .center ? .center : .left)
            }
        }

        private func copyCell(_ value: String, using copy: @escaping @MainActor (String) async -> Bool) {
            cancelCellCopy()
            cellCopyTask = Task { @MainActor in
                guard !Task.isCancelled else { return }
                _ = await copy(value)
            }
        }

        private func cancelCellCopy() {
            cellCopyTask?.cancel()
            cellCopyTask = nil
        }
    }

    private struct KelvinResponseCodeCard: View {
        let language: String?
        let content: String
        let theme: KelvinRichResponseTheme
        let interactive: Bool
        let copyCode: (@MainActor (String) async -> Bool)?
        let onAction: (MarkdownAction) -> Void
        @State private var copied = false
        @State private var copying = false
        @State private var request: UUID?
        @State private var colorTokens: [PythonCodePresentation.Token] = []
        @State private var coloredSource: String?

        private var highlightSource: String? {
            guard interactive, PythonCodePresentation.shouldHighlight(content, language: language) else { return nil }
            return content
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(verbatim: language ?? "").font(.subheadline.weight(.medium))
                        .lineLimit(1).truncationMode(.tail)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityHidden(language?.isEmpty != false)
                    Spacer(minLength: 4)
                    Button {
                        guard !copying else { return }
                        copying = true
                        request = UUID()
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.body.weight(.medium))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!interactive || copying)
                    .accessibilityIdentifier("markdown.code.copy")
                    .accessibilityLabel(theme.localize(copied ? "Code copied" : "Copy code"))
                }
                ScrollView(.horizontal) {
                    SelectableInlineCode(content: .fence(content, highlightSource == coloredSource ? colorTokens : []),
                        font: theme.codeFont, theme: theme, interactive: interactive, copyCode: copyCode,
                        onAction: onAction)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .environment(\.layoutDirection, .leftToRight)
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
            .background(theme.codeBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(theme.rule, lineWidth: 0.5).allowsHitTesting(false)
            }
            .task(id: highlightSource) {
                guard let source = highlightSource else {
                    if coloredSource != nil { colorTokens = []; coloredSource = nil }
                    return
                }
                let lang = language
                let worker = Task.detached(priority: .utility) {
                    PythonCodePresentation.tokens(source, language: lang)
                }
                let tokens = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
                if !Task.isCancelled { colorTokens = tokens; coloredSource = source }
            }
            .task(id: request) {
                guard let token = request, interactive, !Task.isCancelled else { return }
                let success: Bool
                if let copyCode { success = await copyCode(content) }
                else {
                    // A legacy handler has no acknowledgement channel.
                    onAction(.copyCode(content))
                    success = false
                }
                guard !Task.isCancelled, request == token else { return }
                copying = false
                copied = success
                if success {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
                guard !Task.isCancelled, request == token else { return }
                resetCopy()
            }
            .onChange(of: content) { _, _ in resetCopy() }
            .onChange(of: interactive) { _, enabled in if !enabled { resetCopy() } }
            .onDisappear { resetCopy() }
        }

        private func resetCopy() {
            request = nil
            copying = false
            copied = false
        }
    }
#endif
