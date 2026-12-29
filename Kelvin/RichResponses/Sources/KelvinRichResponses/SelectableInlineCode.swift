#if canImport(UIKit)
    import SwiftUI
    import UIKit

    /// The same TextKit metrics are used during streaming, selection and final rendering.
    /// The host owns clipboard authorization. Keep menu, keyboard and code-button copies on
    /// that path, and never fall back to the system clipboard after a rejected export.
    final class ResponseTextView: UITextView {
        var authorizeCopy: (@MainActor (String) async -> Bool)?
        private(set) var export: Task<Void, Never>?

        func cancelExport() {
            export?.cancel()
            export = nil
        }

        /// Keep TextKit's previous layout for append-only snapshots, but never
        /// infer a stable prefix from the text alone. A closing Markdown marker
        /// can restyle the whole paragraph, even when the string is unchanged.
        func install(_ value: NSAttributedString, streaming: Bool) {
            let previousLength = textStorage.length
            let selection = selectedRange
            let same = previousLength == value.length &&
                textStorage.string.utf16.elementsEqual(value.string.utf16)
            if !same { cancelExport() }
            if streaming, !isSelectable, previousLength > 0, previousLength < value.length,
               value.string.utf16.starts(with: textStorage.string.utf16),
               value.attributedSubstring(from: NSRange(location: 0, length: previousLength)).isEqual(to: textStorage) {
                let tail = NSRange(location: previousLength, length: value.length - previousLength)
                textStorage.append(value.attributedSubstring(from: tail))
                invalidateIntrinsicContentSize()
                return
            }
            attributedText = value
            if same, isSelectable, selection.location != NSNotFound, selection.location <= value.length,
               selection.length > 0, selection.length <= value.length - selection.location {
                selectedRange = selection
            } else if !same, isSelectable {
                selectedRange = NSRange(location: 0, length: 0)
            }
        }

        override func copy(_ sender: Any?) {
            guard isSelectable else { return }
            guard let authorizeCopy else { super.copy(sender); return }
            guard let selection = selectedTextRange, let value = text(in: selection), !value.isEmpty else { return }
            cancelExport()
            export = Task { @MainActor in
                guard !Task.isCancelled else { return }
                _ = await authorizeCopy(value)
            }
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            guard isSelectable else { return false }
            if authorizeCopy != nil,
                action != #selector(UIResponderStandardEditActions.copy(_:)),
                action != #selector(UIResponderStandardEditActions.selectAll(_:)),
                action != #selector(UIResponderStandardEditActions.select(_:)) { return false }
            return super.canPerformAction(action, withSender: sender)
        }
    }

    /// Retain native selection without inserting padding characters into inline or fenced code.
    struct SelectableInlineCode: UIViewRepresentable {
        enum Content: Equatable {
            case inline([MarkdownInline])
            case fence(String, [PythonCodePresentation.Token])
        }
        let content: Content
        let font: Font
        let theme: KelvinRichResponseTheme
        let interactive: Bool
        let copyCode: (@MainActor (String) async -> Bool)?
        let onAction: (MarkdownAction) -> Void
        var alignment: NSTextAlignment = .natural

        private var isFence: Bool {
            if case .fence = content { return true }
            return false
        }

        /// Scope reuse to the mounted view, never a global plaintext cache.
        struct Style: Equatable {
            let font: Font
            let codeFont: Font
            let background: Color
            let foreground: Color
            let link: Color
            let lineSpacing: CGFloat
            let alignment: NSTextAlignment
            let direction: LayoutDirection
            let typeSize: DynamicTypeSize
            let scheme: ColorScheme
            let contrast: ColorSchemeContrast
            let bold: Bool
            let locale: Locale
        }

        func makeCoordinator() -> Coordinator { Coordinator(onAction: onAction) }
        func makeUIView(context: Context) -> ResponseTextView {
            let storage = NSTextStorage()
            let layout = InlineCodeLayoutManager()
            let container = NSTextContainer(size: .zero)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            let view = ResponseTextView(frame: .zero, textContainer: container)
            view.backgroundColor = .clear
            view.isEditable = false
            view.isScrollEnabled = false
            view.textContainerInset = .zero
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view.delegate = context.coordinator
            view.textDragInteraction?.isEnabled = false
            view.writingToolsBehavior = .none
            return view
        }
        func updateUIView(_ view: ResponseTextView, context: Context) {
            let coordinator = context.coordinator
            coordinator.onAction = onAction
            coordinator.localize = theme.localize
            view.authorizeCopy = copyCode
            if view.isSelectable != interactive {
                if !interactive { view.cancelExport() }
                view.isSelectable = interactive
            }
            let env = context.environment
            let style = Style(font: font, codeFont: theme.codeFont, background: theme.codeBackground,
                foreground: theme.foreground, link: theme.link, lineSpacing: theme.lineSpacing,
                alignment: alignment, direction: env.layoutDirection, typeSize: env.dynamicTypeSize,
                scheme: env.colorScheme, contrast: env.colorSchemeContrast, bold: env.legibilityWeight == .bold,
                locale: env.locale)
            guard coordinator.content != content || coordinator.style != style else { return }
            coordinator.content = content
            coordinator.style = style
            coordinator.measurement = nil
            view.semanticContentAttribute = env.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
            view.linkTextAttributes = [
                .foregroundColor: UIColor(theme.link), .underlineStyle: NSUnderlineStyle.single.rawValue
            ]

            let value: NSAttributedString
            switch content {
            case .inline(let children):
                view.accessibilityIdentifier = children.contains(where: \.containsInlineCode)
                    ? "markdown.inlineCode" : "markdown.paragraph"
                value = attributed(children, context: context)
            case .fence(let source, let tokens):
                view.accessibilityIdentifier = "markdown.code.content"
                value = highlighted(source, tokens: tokens, context: context)
            }
            view.install(value, streaming: !interactive)
        }
        static func dismantleUIView(_ view: ResponseTextView, coordinator: Coordinator) {
            view.cancelExport()
            view.isSelectable = false
            view.authorizeCopy = nil
            view.delegate = nil
            view.textStorage.setAttributedString(NSAttributedString(string: ""))
            coordinator.content = nil
            coordinator.measurement = nil
            coordinator.onAction = { _ in }
        }
        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ResponseTextView, context: Context) -> CGSize? {
            let coordinator = context.coordinator
            if let cached = coordinator.measurement, isFence || cached.width == proposal.width { return cached }
            let width: CGFloat
            if isFence {
                // A horizontal ScrollView proposes nil width. Measure the longest line once,
                // keeping tabs and indentation instead of wrapping it to the viewport.
                let bounds = uiView.attributedText.boundingRect(
                    with: CGSize(width: 8_388_608, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                width = ceil(bounds.width) + 2
            } else {
                guard let proposed = proposal.width, proposed > 0, proposed.isFinite else { return nil }
                width = proposed
            }
            let fit = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            let size = CGSize(width: width, height: ceil(fit.height))
            coordinator.measurement = size
            return size
        }
        private func highlighted(_ source: String, tokens: [PythonCodePresentation.Token], context: Context) -> NSAttributedString {
            let paragraph = NSMutableParagraphStyle()
            paragraph.baseWritingDirection = .leftToRight
            paragraph.alignment = .left
            let face = font.resolve(in: context.environment.fontResolutionContext).ctFont as UIFont
            let result = NSMutableAttributedString(string: source, attributes: [
                .paragraphStyle: paragraph, .font: face, .foregroundColor: UIColor(theme.foreground)
            ])
            guard context.environment.colorSchemeContrast != .increased else { return result }
            let dark = context.environment.colorScheme == .dark
            var offset = 0
            result.beginEditing()
            for token in tokens {
                let length = token.text.utf16.count
                defer { offset += length }
                guard length > 0, offset + length <= result.length else { continue }
                let hex: UInt32
                switch token.kind {
                case .plain: continue
                case .keyword: hex = dark ? 0xD6B9FF : 0x6630AD
                case .string: hex = dark ? 0x9ADFAC : 0x186135
                case .interpolation: hex = dark ? 0xFFABC0 : 0xA42148
                case .number: hex = dark ? 0xFFCD93 : 0x934500
                case .comment: hex = dark ? 0xB8BAC2 : 0x585B62
                }
                let color = UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
                result.addAttribute(.foregroundColor, value: color, range: NSRange(location: offset, length: length))
            }
            result.endEditing()
            return result
        }
        private func attributed(_ children: [MarkdownInline], context: Context) -> NSAttributedString {
            let result = NSMutableAttributedString(string: "")
            let resolution = context.environment.fontResolutionContext
            let foreground = UIColor(theme.foreground)
            let background = UIColor(theme.codeBackground)
            var fonts: [Font: UIFont] = [:]
            // Append nested styles into a single storage buffer. A run only resolves
            // a platform font once per style in this paragraph.
            func append(_ children: [MarkdownInline], bold: Bool = false,
                        italic: Bool = false, strike: Bool = false) {
                for child in children {
                    switch child {
                    case .strong(let nested):
                        append(nested, bold: true, italic: italic, strike: strike)
                    case .emphasis(let nested):
                        append(nested, bold: bold, italic: true, strike: strike)
                    case .strikethrough(let nested):
                        append(nested, bold: bold, italic: italic, strike: true)
                    case .link(let destination, let nested):
                        let start = result.length
                        append(nested, bold: bold, italic: italic, strike: strike)
                        if let url = MarkdownAction.externalURL(destination), result.length > start {
                            result.addAttribute(.link, value: url, range: NSRange(location: start, length: result.length - start))
                        }
                    default:
                        var face = font
                        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: foreground]
                        if case .code = child {
                            face = theme.codeFont
                            attributes[.inlineCodeFill] = background
                        }
                        if bold { face = face.bold() }
                        if italic { face = face.italic() }
                        if fonts[face] == nil { fonts[face] = face.resolve(in: resolution).ctFont as UIFont }
                        attributes[.font] = fonts[face]
                        if strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                        var text = child.plainText
                        if case .image(let image) = child {
                            text = "▧ " + (image.alt.isEmpty ? theme.localize("Photo") : image.alt)
                            attributes[.link] = MarkdownAction.image(image).presentationURL
                        }
                        if case .unsupported(let kind, let source) = child {
                            attributes[.link] = MarkdownAction.unsupported(kind: kind, source: source).presentationURL
                        }
                        result.append(NSAttributedString(string: text, attributes: attributes))
                    }
                }
            }
            result.beginEditing()
            append(children)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = theme.lineSpacing
            paragraph.alignment = alignment
            result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
            result.endEditing()
            return result
        }
        @MainActor final class Coordinator: NSObject, UITextViewDelegate {
            var content: Content?
            var style: Style?
            var measurement: CGSize?
            var localize: (String) -> String = { $0 }
            var onAction: (MarkdownAction) -> Void
            init(onAction: @escaping (MarkdownAction) -> Void) { self.onAction = onAction }
            func textView(_ textView: UITextView, editMenuForTextInRanges ranges: [NSValue],
                          suggestedActions: [UIMenuElement]) -> UIMenu? {
                guard let view = textView as? ResponseTextView, view.authorizeCopy != nil else { return nil }
                let copy = UIAction(title: localize("Copy"), image: UIImage(systemName: "doc.on.doc")) { [weak view] _ in
                    view?.copy(nil)
                }
                let select = suggestedActions.compactMap { $0 as? UICommand }.filter {
                    $0.action == #selector(UIResponderStandardEditActions.selectAll(_:))
                }
                return UIMenu(children: [copy as UIMenuElement] + select.map { $0 as UIMenuElement })
            }
            func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem,
                          defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
                // Default link previews would make network requests outside the host's policy.
                nil
            }
            func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction)
                -> UIAction?
            {
                guard textView.isSelectable else { return nil }
                guard case .link(let url) = textItem.content else { return defaultAction }
                return UIAction { [weak self] _ in
                    self?.onAction(MarkdownAction.decodePresentationURL(url) ?? .openLink(url))
                }
            }
        }
    }
    private extension NSAttributedString.Key { static let inlineCodeFill = Self("KelvinRichResponses.InlineCodeFill") }
    private final class InlineCodeLayoutManager: NSLayoutManager {
        override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
            guard let storage = textStorage else {
                return super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
            }
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            storage.enumerateAttribute(.inlineCodeFill, in: characters) { value, range, _ in
                guard let color = value as? UIColor else { return }
                let glyphs = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                self.enumerateLineFragments(forGlyphRange: glyphs) { _, _, container, lineRange, _ in
                    let visible = NSIntersectionRange(glyphs, lineRange)
                    guard visible.length > 0 else { return }
                    var rect = self.boundingRect(forGlyphRange: visible, in: container).offsetBy(
                        dx: origin.x, dy: origin.y)
                    rect = rect.insetBy(dx: -1.5, dy: 0)
                    // Keep rounded corners visible when code starts or ends at a wrapped line edge.
                    let left = max(origin.x, rect.minX), right = min(origin.x + container.size.width, rect.maxX)
                    rect.origin.x = left
                    rect.size.width = max(0, right - left)
                    color.setFill()
                    UIBezierPath(roundedRect: rect, cornerRadius: 3).fill()
                }
            }
            // UIKit's own backgrounds and selection remain above the decorative code pill.
            super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        }
    }
#endif
