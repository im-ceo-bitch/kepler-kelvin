import SwiftUI
import UIKit

// Text-only renderer: no executable HTML or remote image loading.
struct KelvinMessageView: View {
    let message: Message
    var body: some View {
        if message.role == .user {
            HStack(alignment: .top) {
                Spacer(minLength: 32)
                Text(message.text).textSelection(.enabled).padding(14)
                    .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20))
            }
            .accessibilityElement(children: .combine).accessibilityLabel("You: \(message.text)")
            .contextMenu { Button { UIPasteboard.general.string = message.text } label: { Label("Copy message", systemImage: "doc.on.doc") } }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    KelvinPresence(animated: false).frame(width: 28)
                    Text("kelvin.").font(.subheadline.weight(.semibold))
                }.accessibilityAddTraits(.isHeader)
                ForEach(Array(KelvinMessageLayout.parse(message.text).enumerated()), id: \.offset) { item in
                    blockView(item.element)
                }
                Button { UIPasteboard.general.string = message.text } label: {
                    Label("Copy response", systemImage: "doc.on.doc").font(.caption).foregroundStyle(.secondary).frame(minHeight: 44)
                }.buttonStyle(.plain)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    @ViewBuilder private func blockView(_ block: KelvinMessageBlock) -> some View {
        switch block.kind {
        case .paragraph:
            formatted(block.text).lineSpacing(3)
        case .heading(let level):
            formatted(block.text).font(level == 1 ? .title2.weight(.semibold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .accessibilityAddTraits(.isHeader)
        case .list(let marker):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(marker).foregroundStyle(.secondary).accessibilityHidden(true)
                formatted(block.text)
            }
        case .quote:
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(KelvinDesign.line).frame(width: 3)
                formatted(block.text).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        case .code(let language):
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(language.isEmpty ? "Code" : language).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    KelvinIconButton(symbol: "doc.on.doc", label: "Copy code") { UIPasteboard.general.string = block.text }
                }.padding(.leading, 12).padding(.trailing, 3)
                Divider()
                ScrollView(.horizontal) {
                    Text(block.text).font(.system(.footnote, design: .monospaced)).textSelection(.enabled).padding(12)
                }
            }.background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 16))
        case .table(let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { row in
                        GridRow {
                            ForEach(Array(row.element.enumerated()), id: \.offset) { cell in
                                formatted(cell.element).font(row.offset == 0 ? .subheadline.weight(.semibold) : .subheadline)
                                    .frame(minWidth: 80, maxWidth: 230, alignment: .leading)
                                    .padding(10)
                            }
                        }.background(row.offset == 0 ? KelvinDesign.surface : Color.clear)
                        Divider().gridCellUnsizedAxes(.horizontal)
                    }
                }
            }.background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(KelvinDesign.line) }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("Table")
        }
    }
    private func formatted(_ text: String) -> some View {
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
}
