#if canImport(UIKit)
    import SwiftUI

    /// SF typography for captured ChatGPT rich text; parser and host actions remain independent.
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
        private let checklistState: [String: Bool]
        private let onChecklist: ((String, Bool) -> Void)?
        private let onAction: (MarkdownAction) -> Void
        private let imageContent: ((MarkdownImage) -> AnyView)?
        private let unsupportedContent: ((MarkdownUnsupportedKind, String) -> AnyView)?
        public init(
            document: MarkdownDocumentModel, theme: KelvinRichResponseTheme = .init(),
            imageContent: ((MarkdownImage) -> AnyView)? = nil,
            unsupportedContent: ((MarkdownUnsupportedKind, String) -> AnyView)? = nil,
            interactive: Bool = true, checklistState: [String: Bool] = [:], onChecklist: ((String, Bool) -> Void)? = nil,
            onAction: @escaping (MarkdownAction) -> Void = { _ in }
        ) {
            self.document = document
            self.interactive = interactive
            self.theme = theme
            self.imageContent = imageContent
            self.unsupportedContent = unsupportedContent
            self.onAction = onAction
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
        }
        private func blocks(_ blocks: [MarkdownBlock], path: String = "") -> some View {
            VStack(alignment: .leading, spacing: theme.blockSpacing) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in render(block, path: path + String(index) + ".") }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        @ViewBuilder private func inline(_ content: [MarkdownInline], font: Font? = nil) -> some View {
            if content.contains(where: \.containsInlineCode) {
                SelectableInlineCode(content: content, font: font ?? theme.bodyFont, theme: theme, onAction: onAction)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                selectableText(attributed(content, font: font ?? theme.bodyFont)).lineSpacing(theme.lineSpacing).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        @ViewBuilder private func selectableText(_ value: AttributedString) -> some View {
            if interactive { Text(value).textSelection(.enabled) } else { Text(value) }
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
                        ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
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
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                if let initial = item.checked {
                                    let key = path + String(index) + ".99999"
                                    let checked = checklistState[key] ?? initial
                                    Button { onChecklist?(key, !checked) } label: { Image(systemName: checked ? "checkmark.circle.fill" : "circle").frame(minWidth: 24, minHeight: 28) }.buttonStyle(.plain).disabled(!interactive || onChecklist == nil).accessibilityValue(theme.localize(checked ? "Checked" : "Not checked"))
                                } else {
                                    Text(item.checked.map { $0 ? "☑" : "☐" } ?? start.map { "\($0 + index)." } ?? "•").font(theme.bodyFont).frame(minWidth: 18, alignment: .trailing)
                                }
                                blocks(item.blocks, path: path + String(index) + ".")
                            }
                        }
                    }.accessibilityIdentifier("markdown.list"))
            case .code(let language, let content):
                if language == "kelvin-card" {
                    if let card = KelvinResponseCard.parse(content) {
                        return AnyView(KelvinInteractiveResponseCard(card: card, path: path, persisted: checklistState, onChecklist: onChecklist).id(path))
                    }
                    return AnyView(DisclosureGroup(theme.localize("Open content")) {
                        Text(verbatim: content).font(theme.codeFont).textSelection(.enabled)
                    }.disabled(!interactive))
                }
                return AnyView(KelvinResponseCodeCard(language: language, content: content, theme: theme, interactive: interactive, onAction: onAction))
            case .table(let header, let rows, let alignments):
                let widths = tableWidths(header: header, rows: rows)
                return AnyView(
                    ScrollView(.horizontal) {
                        VStack(spacing: 0) {
                            tableRow(
                                header, widths: widths, alignments: alignments,
                                header: true)
                            Rectangle().fill(theme.rule).frame(height: 1)
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                tableRow(
                                    row, widths: widths, alignments: alignments,
                                    header: false)
                                Rectangle().fill(theme.rule).frame(height: 0.5)
                            }
                        }
                    }.accessibilityIdentifier("markdown.table"))
            case .unsupported(let kind, let source):
                if let unsupportedContent { return unsupportedContent(kind, source) }
                return AnyView(
                    Text(verbatim: source).font(theme.codeFont).textSelection(.enabled).contextMenu {
                        Button(theme.localize("Open content")) { onAction(.unsupported(kind: kind, source: source)) }
                    })
            }
        }
        private func tableWidths(header: [[MarkdownInline]], rows: [[[MarkdownInline]]]) -> [CGFloat] {
            let weights = header.indices.map { index in
                CGFloat(
                    max(
                        5,
                        ([header] + rows).map { index < $0.count ? $0[index].map(\.plainText).joined().count : 0 }.max()
                            ?? 5))
            }
            // Content-derived widths do not feed geometry measurements back into
            // the vertical layout. The table scrolls horizontally on small screens.
            return weights.map { max(72, min(theme.tableColumnWidth * 1.7, 24 + $0 * 7)) }
        }
        private func tableRow(
            _ cells: [[MarkdownInline]], widths: [CGFloat], alignments: [MarkdownColumnAlignment], header: Bool
        ) -> some View {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                    let alignment = index < alignments.count ? alignments[index] : .left
                    Group {
                        if cell.contains(where: \.containsInlineCode) {
                            SelectableInlineCode(
                                content: cell, font: header ? theme.bodyFont.bold() : theme.bodyFont, theme: theme,
                                onAction: onAction,
                                alignment: alignment == .right ? .right : alignment == .center ? .center : .left)
                        } else {
                            Text(attributed(cell, font: header ? theme.bodyFont.bold() : theme.bodyFont)).textSelection(
                                .enabled
                            ).lineSpacing(theme.lineSpacing)
                        }
                    }.frame(
                        width: index < widths.count ? widths[index] : theme.tableColumnWidth,
                        alignment: alignment == .right ? .trailing : alignment == .center ? .center : .leading
                    ).padding(.vertical, 10)
                }
            }
        }
        private func attributed(
            _ children: [MarkdownInline], font: Font, bold: Bool = false, italic: Bool = false, strike: Bool = false
        ) -> AttributedString {
            var result = AttributedString()
            for child in children {
                var run = AttributedString()
                switch child {
                case .strong(let children):
                    run = attributed(children, font: font, bold: true, italic: italic, strike: strike)
                case .emphasis(let children):
                    run = attributed(children, font: font, bold: bold, italic: true, strike: strike)
                case .strikethrough(let children):
                    run = attributed(children, font: font, bold: bold, italic: italic, strike: true)
                case .link(let destination, let children):
                    run = attributed(children, font: font, bold: bold, italic: italic, strike: strike)
                    run.link = URL(string: destination)
                    run.foregroundColor = theme.link
                    run.underlineStyle = .single
                default:
                    let value: String
                    switch child {
                    case .image(let image): value = "▧ " + (image.alt.isEmpty ? "Image" : image.alt)
                    default: value = child.plainText
                    }
                    run = AttributedString(value)
                    var face = font
                    if case .code = child {
                        face = theme.codeFont
                        run.backgroundColor = theme.codeBackground
                    }
                    if bold { face = face.bold() }
                    if italic { face = face.italic() }
                    run.font = face
                    run.strikethroughStyle = strike ? .single : nil
                    if case .image(let image) = child {
                        run.link = MarkdownAction.image(image).presentationURL
                        run.foregroundColor = theme.link
                    }
                    if case .unsupported(let kind, let source) = child {
                        run.link = MarkdownAction.unsupported(kind: kind, source: source).presentationURL
                    }
                }
                result.append(run)
            }
            return result
        }
    }
    private struct KelvinResponseCodeCard: View {
        let language: String?
        let content: String
        let theme: KelvinRichResponseTheme
        let interactive: Bool
        let onAction: (MarkdownAction) -> Void
        @State private var copied = false
        @State private var colorTokens: [PythonCodePresentation.Token] = []
        @State private var coloredSource: String?
        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(language?.capitalized ?? "").font(.system(size: 14))
                    Spacer()
                    Button {
                        onAction(.copyCode(content))
                        copied = true
                    } label: {
                        Group { if copied { Image(systemName: "checkmark") } else { Image(systemName: "doc.on.doc") } }.font(
                            .system(size: 18)
                        ).frame(width: 26, height: 26)
                    }
                    .disabled(!interactive)
                    .accessibilityIdentifier("markdown.code.copy").accessibilityLabel(
                        theme.localize(copied ? "Code copied" : "Copy code"))
                }
                ScrollView(.horizontal) {
                    Text(highlighted).font(theme.codeFont).textSelection(.enabled).fixedSize(
                        horizontal: true, vertical: false
                    ).accessibilityIdentifier("markdown.code.content")
                }.scrollIndicators(.hidden).environment(\.layoutDirection, .leftToRight)
            }.padding(16).background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))
                .overlay { RoundedRectangle(cornerRadius: 24).stroke(.secondary.opacity(0.1), lineWidth: 1) }
                .task(id: interactive ? content : "") {
                    guard interactive, content.utf8.count <= 32_768 else { colorTokens = []; coloredSource = nil; return }
                    let source = content, lang = language
                    let worker = Task.detached(priority: .utility) { PythonCodePresentation.tokens(source, language: lang) }
                    let tokens = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
                    if !Task.isCancelled { colorTokens = tokens; coloredSource = source }
                }
                .task(id: copied) {
                    guard copied else { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    copied = false
                }
        }
        private var highlighted: AttributedString {
            let tokens = coloredSource == content ? colorTokens : [.init(content, .plain)]
            var result = AttributedString()
            for token in tokens {
                var run = AttributedString(token.text)
                run.font = theme.codeFont
                switch token.kind {
                case .plain: run.foregroundColor = .secondary
                case .keyword: run.foregroundColor = Color(red: 0.74, green: 0.44, blue: 0.8)
                case .string: run.foregroundColor = Color(red: 0.58, green: 0.71, blue: 0.4)
                case .interpolation: run.foregroundColor = Color(red: 0.9, green: 0.4, blue: 0.48)
                case .number: run.foregroundColor = .orange
                case .comment: run.foregroundColor = .gray
                }
                result.append(run)
            }
            return result
        }
    }
#endif
