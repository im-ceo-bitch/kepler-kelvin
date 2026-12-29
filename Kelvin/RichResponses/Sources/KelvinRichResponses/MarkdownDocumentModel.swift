import Foundation
import Markdown

/// Value-only rendering model. Parsing uses Swift's official CommonMark/GFM AST.
public struct MarkdownDocumentModel: Equatable, Sendable {
    public let source: String
    public var blocks: [MarkdownBlock]
    public init(source: String) {
        self.source = source
        blocks = Document(parsing: source, options: [.disableSmartOpts]).children.map(MarkdownBlock.convert)
    }
    public var plainText: String { exportText(checklistState: [:]) }

    /// Match the displayed checklist state when selecting, copying, sharing or
    /// reading aloud. The parsed source stays immutable and safe to reuse.
    public func exportText(checklistState: [String: Bool]) -> String {
        MarkdownBlock.renderText(blocks, path: "", persisted: checklistState, separator: "\n\n")
    }
    public init(source: String, blocks: [MarkdownBlock]) {
        self.source = source
        self.blocks = blocks
    }
}
public enum MarkdownUnsupportedKind: String, Equatable, Sendable { case html, math, footnote, other }
public struct MarkdownImage: Equatable, Sendable {
    public var source: String
    public var title: String?
    public var alt: String
    public init(source: String, title: String? = nil, alt: String) {
        self.source = source
        self.title = title
        self.alt = alt
    }
}
public indirect enum MarkdownInline: Equatable, Sendable {
    case text(String), softBreak, hardBreak, code(String)
    case emphasis([MarkdownInline]), strong([MarkdownInline]), strikethrough([MarkdownInline])
    case link(destination: String, children: [MarkdownInline]), image(MarkdownImage)
    case unsupported(kind: MarkdownUnsupportedKind, source: String)
    var containsInlineCode: Bool {
        switch self {
        case .code: true
        case .emphasis(let children), .strong(let children), .strikethrough(let children), .link(_, let children):
            children.contains(where: \.containsInlineCode)
        default: false
        }
    }
    public var plainText: String {
        switch self {
        case .text(let text), .code(let text), .unsupported(_, let text): text
        case .softBreak: " "
        case .hardBreak: "\n"
        case .emphasis(let children), .strong(let children), .strikethrough(let children), .link(_, let children):
            children.map(\.plainText).joined()
        case .image(let image): image.alt
        }
    }
}
public struct MarkdownListItem: Equatable, Sendable {
    public var checked: Bool?
    public var blocks: [MarkdownBlock]
    public init(checked: Bool? = nil, blocks: [MarkdownBlock]) {
        self.checked = checked
        self.blocks = blocks
    }
}
public enum MarkdownColumnAlignment: Sendable { case left, center, right }
public indirect enum MarkdownBlock: Equatable, Sendable {
    case paragraph([MarkdownInline]), heading(level: Int, content: [MarkdownInline])
    case quote([MarkdownBlock]), rule
    case list(start: Int?, items: [MarkdownListItem])
    case code(language: String?, content: String)
    case table(header: [[MarkdownInline]], rows: [[[MarkdownInline]]], alignments: [MarkdownColumnAlignment])
    case unsupported(kind: MarkdownUnsupportedKind, source: String)
}
extension MarkdownBlock {
    public var plainText: String { renderText(path: "", persisted: [:]) }

    fileprivate static func renderText(_ blocks: [MarkdownBlock], path: String,
                                       persisted: [String: Bool], separator: String = "\n") -> String {
        blocks.enumerated().map { index, block in
            block.renderText(path: path + String(index) + ".", persisted: persisted)
        }.joined(separator: separator)
    }

    private func renderText(path: String, persisted: [String: Bool]) -> String {
        switch self {
        case .paragraph(let content), .heading(_, let content): return content.map(\.plainText).joined()
        case .quote(let blocks): return Self.renderText(blocks, path: path, persisted: persisted)
        case .rule: return ""
        case .list(let start, let items):
            return items.enumerated().map { index, item in
                let itemPath = path + String(index) + "."
                let prefix: String
                if let initial = item.checked {
                    let checked = persisted[itemPath + "99999"] ?? initial
                    prefix = checked ? "☑ " : "☐ "
                } else {
                    prefix = start.map { "\($0 + index). " } ?? "• "
                }
                return prefix + Self.renderText(item.blocks, path: itemPath, persisted: persisted)
            }.joined(separator: "\n")
        case .code(let language, let content):
            guard language == "kelvin-card", let card = KelvinResponseCard.parse(content) else { return content }
            let rows = card.items.enumerated().map { index, item -> String in
                if card.kind == .checklist {
                    let checked = item.displayedCheck(saved: persisted[path + String(index)], local: nil)
                    return (checked ? "☑ " : "☐ ") + item.label
                }
                return item.label + (item.value.map { ": \($0)" } ?? "") + (item.unit.map { " " + $0 } ?? "")
            }
            return ([card.title] + rows).joined(separator: "\n")
        case .table(let header, let rows, _): return ([header] + rows).map { $0.map { $0.map(\.plainText).joined() }.joined(separator: " | ") }.joined(separator: "\n")
        case .unsupported(_, let source): return source
        }
    }
    static func convert(_ node: any Markup) -> MarkdownBlock {
        switch node {
        case let n as Paragraph: .paragraph(n.children.map(MarkdownInline.convert))
        case let n as Heading: .heading(level: n.level, content: n.children.map(MarkdownInline.convert))
        case let n as BlockQuote: .quote(n.children.map(convert))
        case is ThematicBreak: .rule
        case let n as CodeBlock: .code(language: n.language, content: n.code)
        case let n as OrderedList:
            .list(start: Int(n.startIndex), items: n.children.compactMap { ($0 as? ListItem).map(convertItem) })
        case let n as UnorderedList:
            .list(start: nil, items: n.children.compactMap { ($0 as? ListItem).map(convertItem) })
        case let n as Table:
            .table(
                header: n.head.children.map { $0.children.map(MarkdownInline.convert) },
                rows: n.body.children.map { $0.children.map { $0.children.map(MarkdownInline.convert) } },
                alignments: n.columnAlignments.map { $0 == .right ? .right : $0 == .center ? .center : .left })
        case let n as HTMLBlock: .unsupported(kind: .html, source: n.rawHTML)
        default: .unsupported(kind: .other, source: node.format())
        }
    }
    private static func convertItem(_ item: ListItem) -> MarkdownListItem {
        .init(checked: item.checkbox.map { $0 == .checked }, blocks: item.children.map(convert))
    }
}
extension MarkdownInline {
    static func convert(_ node: any Markup) -> MarkdownInline {
        switch node {
        case let n as Markdown.Text: .text(n.string)
        case is SoftBreak: .softBreak
        case is LineBreak: .hardBreak
        case let n as InlineCode: .code(n.code)
        case let n as Emphasis: .emphasis(n.children.map(convert))
        case let n as Strong: .strong(n.children.map(convert))
        case let n as Strikethrough: .strikethrough(n.children.map(convert))
        case let n as Markdown.Link: .link(destination: n.destination ?? "", children: n.children.map(convert))
        case let n as Markdown.Image:
            .image(
                .init(source: n.source ?? "", title: n.title, alt: n.children.map(convert).map(\.plainText).joined()))
        case let n as InlineHTML: .unsupported(kind: .html, source: n.rawHTML)
        default: .unsupported(kind: .other, source: node.format())
        }
    }
}

/// No action performs I/O. The host owns links, images, clipboard and unsupported extensions.
@nonexhaustive public enum MarkdownAction: Equatable, Sendable {
    case openLink(URL), image(MarkdownImage), copyCode(String)
    case unsupported(kind: MarkdownUnsupportedKind, source: String)
    /// Only internally generated image and disclosure actions may use the
    /// presentation scheme. Untrusted Markdown destinations stay inert text.
    static func externalURL(_ destination: String) -> URL? {
        guard !destination.isEmpty, destination.utf8.count <= 8192,
              !destination.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let url = URL(string: destination),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }
    var presentationURL: URL? {
        var components = URLComponents()
        components.scheme = "chatgpt-markdown"
        components.host = "presentation"
        switch self {
        case .image(let image):
            components.path = "/image"
            components.queryItems = [
                .init(name: "source", value: image.source), .init(name: "alt", value: image.alt),
                .init(name: "title", value: image.title)
            ]
        case .unsupported(let kind, let source):
            components.path = "/unsupported"
            components.queryItems = [.init(name: "kind", value: kind.rawValue), .init(name: "source", value: source)]
        default: return nil
        }
        return components.url
    }
    static func decodePresentationURL(_ url: URL) -> Self? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.scheme == "chatgpt-markdown",
            c.host == "presentation"
        else { return nil }
        func value(_ name: String) -> String? { c.queryItems?.first(where: { $0.name == name })?.value }
        guard let source = value("source") else { return nil }
        if c.path == "/image" { return .image(.init(source: source, title: value("title"), alt: value("alt") ?? "")) }
        if c.path == "/unsupported", let raw = value("kind"), let kind = MarkdownUnsupportedKind(rawValue: raw) {
            return .unsupported(kind: kind, source: source)
        }
        return nil
    }
}

/// Column estimates only need enough content to reach the cap. Avoid rejoining all runs
/// in every cell, copying rows for every column, or measuring model-supplied megabyte strings.
enum MarkdownTableLayout {
    static func widths(header: [[MarkdownInline]], rows: [[[MarkdownInline]]],
                       columnWidth: CGFloat, scale: CGFloat) -> [CGFloat] {
        let factor = min(2.5, max(1, scale))
        let cap = min(4096, max(72, columnWidth * 1.7))
        let limit = Int(ceil((cap - 24) / 7))
        var lengths = Array(repeating: 5, count: header.count)
        func measure(_ row: [[MarkdownInline]]) {
            for index in row.indices where index < lengths.count && lengths[index] < limit {
                lengths[index] = max(lengths[index], length(row[index], limit: limit))
            }
        }
        measure(header)
        for row in rows { measure(row) }
        return lengths.map { factor * max(72, min(cap, 24 + CGFloat($0) * 7)) }
    }

    private static func length(_ values: [MarkdownInline], limit: Int) -> Int {
        var count = 0
        for value in values {
            let remaining = limit - count
            switch value {
            case .text(let text), .code(let text), .unsupported(_, let text):
                count += text.utf8.count <= remaining ? text.count : text.prefix(remaining).count
            case .image(let image):
                count += image.alt.utf8.count <= remaining ? image.alt.count : image.alt.prefix(remaining).count
            case .softBreak, .hardBreak: count += 1
            case .emphasis(let nested), .strong(let nested), .strikethrough(let nested), .link(_, let nested):
                count += length(nested, limit: remaining)
            }
            if count >= limit { break }
        }
        return count
    }
}
