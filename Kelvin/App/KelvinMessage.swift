import SwiftUI
import UIKit

// Text-only renderer: no executable HTML or remote image loading.
struct KelvinMessageView: View {
    let message: Message
    var body: some View {
        if message.role == .user {
            HStack { Spacer(minLength: 36); Text(message.text).textSelection(.enabled).padding(14).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20)) }
                .accessibilityElement(children: .combine).accessibilityLabel("You: \(message.text)")
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) { KelvinPresence(animated: false).frame(width: 32); Text("kelvin.").font(.subheadline.weight(.semibold)) }
                ForEach(Array(blocks.enumerated()), id: \.offset) { item in
                    if item.element.code {
                        ScrollView(.horizontal) { Text(item.element.text).font(.system(.footnote, design: .monospaced)).textSelection(.enabled).padding(12) }.frame(maxWidth: .infinity, alignment: .leading).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 12))
                    } else {
                        Text(inline(item.element.text)).font(.body).lineSpacing(3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Button { UIPasteboard.general.string = message.text } label: { Label("Copy response", systemImage: "doc.on.doc").font(.caption).foregroundStyle(.secondary).frame(minHeight: 44) }.buttonStyle(.plain)
            }
        }
    }
    private struct Block { var code: Bool; var text: String }
    private var blocks: [Block] {
        var result: [Block] = [], lines: [String] = [], code = false
        func flush() { if !lines.isEmpty { result.append(Block(code: code, text: lines.joined(separator: "\n"))); lines = [] } }
        for line in message.text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { flush(); code.toggle() }
            else { lines.append(line) }
        }
        flush(); return result
    }
    private func inline(_ text: String) -> AttributedString {
        // Preserve whitespace and text; the native Text renderer handles inline emphasis.
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}
