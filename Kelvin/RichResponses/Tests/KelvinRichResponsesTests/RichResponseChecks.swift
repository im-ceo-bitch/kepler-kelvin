import XCTest
@testable import KelvinRichResponses

final class RichResponseChecks: XCTestCase {
    func testMixedMarkdown() {
        let model = MarkdownDocumentModel(source: "# Title\n\n**Bold** text.\n\n| Name | Count |\n| --- | ---: |\n| One | 2 |\n\n![Local description](https://example.invalid/photo.png)")
        XCTAssertTrue(model.blocks.contains { if case .heading = $0 { return true }; return false })
        XCTAssertTrue(model.blocks.contains { if case .table = $0 { return true }; return false })
        XCTAssertTrue(model.blocks.contains { if case .paragraph(let values) = $0 { return values.contains { if case .image = $0 { return true }; return false } }; return false })
    }
    func testChecklistRetainsSavedValueWhileWritesArePaused() throws {
        let item = try XCTUnwrap(KelvinResponseCard.parse(#"{"version":1,"kind":"checklist","title":"Trip","items":[{"label":"Tickets","checked":true}]}"#)?.items.first)
        XCTAssertFalse(item.displayedCheck(saved: false, local: nil))
        XCTAssertTrue(item.displayedCheck(saved: true, local: false))
        XCTAssertFalse(item.displayedCheck(saved: nil, local: false))
        XCTAssertTrue(item.displayedCheck(saved: nil, local: nil))
    }
    func testCardsRejectCommandsAndBadValues() {
        let valid = #"{"version":1,"kind":"checklist","title":"Trip","items":[{"label":"Tickets","checked":false}]}"#
        XCTAssertNotNil(KelvinResponseCard.parse(valid))
        XCTAssertNil(KelvinResponseCard.parse(#"{"version":1,"kind":"checklist","title":"Trip","items":[{"label":"Tickets","checked":false,"command":"launch"}]}"#))
        XCTAssertNil(KelvinResponseCard.parse(#"{"version":1,"kind":"metrics","title":"Unsafe","items":[{"label":"X","value":1e20}]}"#))
        XCTAssertNil(KelvinResponseCard.parse(#"{"version":1,"kind":"line","title":"One","items":[{"label":"X","value":1}]}"#))
    }
}

extension RichResponseChecks {
    func testFencedSourceIsPreservedIncludingIndentationAndUnicode() throws {
        let source = "def привет(name):\n\treturn f'👋 {name}'  # مرحبًا\n"
        let doc = MarkdownDocumentModel(source: "~~~python\n" + source + "~~~")
        guard case .code(let language, let content) = try XCTUnwrap(doc.blocks.first) else {
            return XCTFail("Expected a fenced Python block")
        }
        XCTAssertEqual(content, source)
        let tokens = PythonCodePresentation.tokens(content, language: language)
        XCTAssertEqual(tokens.map(\.text).joined(), source)
        XCTAssertEqual(tokens.reduce(0) { $0 + $1.text.utf16.count }, source.utf16.count)
        XCTAssertTrue(tokens.contains(.init("{name}", .interpolation)))
        XCTAssertTrue(tokens.contains(.init("return", .keyword)))
        XCTAssertTrue(tokens.contains(.init("# مرحبًا", .comment)))
    }

    func testOnlySupportedBoundedFencesStartHighlighting() {
        XCTAssertTrue(PythonCodePresentation.shouldHighlight("return 12", language: "PY"))
        XCTAssertTrue(PythonCodePresentation.shouldHighlight("return 12", language: "python filename=test.py"))
        XCTAssertFalse(PythonCodePresentation.shouldHighlight("return 12", language: "swift"))
        XCTAssertFalse(PythonCodePresentation.shouldHighlight("", language: "python"))
        let source = String(repeating: "🟣", count: 8192)
        XCTAssertTrue(PythonCodePresentation.shouldHighlight(source, language: "python"))
        XCTAssertEqual(PythonCodePresentation.tokens(source + "!", language: "python"), [.init(source + "!", .plain)])
        XCTAssertEqual(PythonCodePresentation.tokens("let age = 1", language: "swift"), [.init("let age = 1", .plain)])
    }

    func testTableWidthsAreBoundedWithRaggedRowsAndNestedRuns() {
        let header: [[MarkdownInline]] = [[.text("Name")], [.text("Count")], [.text("A")]]
        let rows: [[[MarkdownInline]]] = [
            [[.strong([.text(String(repeating: "A", count: 100_000))])]],
            [[], [.emphasis([.code("12345"), .text("67890")])], [], [.text("extra")]]
        ]
        XCTAssertEqual(MarkdownTableLayout.widths(header: header, rows: rows, columnWidth: 150, scale: 1), [255, 94, 72])
        XCTAssertEqual(MarkdownTableLayout.widths(header: header, rows: rows, columnWidth: 150, scale: 2), [510, 188, 144])
        XCTAssertTrue(MarkdownTableLayout.widths(header: [], rows: rows, columnWidth: 150, scale: 1).isEmpty)
    }

    func testExportMatchesPersistedNestedSelectionsWithoutMutatingSource() {
        let nested = MarkdownListItem(checked: true, blocks: [.paragraph([.text("First")])])
        let card = #"{"version":1,"kind":"checklist","title":"Plan","items":[{"label":"Second","checked":false}]}"#
        let doc = MarkdownDocumentModel(source: "fixture", blocks: [
            .quote([.list(start: nil, items: [nested])]),
            .code(language: "kelvin-card", content: card)
        ])
        let saved = ["0.0.0.99999": false, "1.0": true]
        XCTAssertEqual(doc.exportText(checklistState: saved), "☐ First\n\nPlan\n☑ Second")
        XCTAssertEqual(doc.plainText, "☑ First\n\nPlan\n☐ Second")
        XCTAssertEqual(doc.source, "fixture")
    }

    func testUntrustedDestinationsCannotDispatchLocalActions() throws {
        XCTAssertEqual(MarkdownAction.externalURL("https://example.invalid/path")?.host, "example.invalid")
        XCTAssertEqual(MarkdownAction.externalURL("HTTP://example.invalid/path")?.host, "example.invalid")
        for destination in ["file:///private", "javascript:alert(0)", "//example.invalid/path",
                            "https://user@example.invalid", "https://example.invalid/\npath",
                            "https://example.invalid/" + String(repeating: "a", count: 8192)] {
            XCTAssertNil(MarkdownAction.externalURL(destination))
        }
        let local = MarkdownAction.image(.init(source: "https://example.invalid", alt: "Photo"))
        let url = try XCTUnwrap(local.presentationURL)
        XCTAssertNil(MarkdownAction.externalURL(url.absoluteString))
        XCTAssertEqual(MarkdownAction.decodePresentationURL(url), local)
    }

    func testStructuredMarkdownDoesNotLeakPresentationURLsIntoCopy() {
        let model = MarkdownDocumentModel(source: "Read **A** [link](https://example.org) and `let x`.\n\n- [x] One\n- [ ] Two")
        XCTAssertEqual(model.plainText, "Read A link and let x.\n\n☑ One\n☐ Two")
        let image = MarkdownImage(source: "https://example.invalid/a?a=1&b=2", title: "Title 🟣", alt: "Текст")
        let action = MarkdownAction.image(image)
        XCTAssertEqual(action.presentationURL.flatMap(MarkdownAction.decodePresentationURL), action)
    }
}

#if canImport(UIKit)
import UIKit
import Testing

@MainActor @Test func selectionUsesHostAuthorizationAndHonorsCancellation() async {
    let view = ResponseTextView(frame: CGRect(x: 0, y: 0, width: 280, height: 100), textContainer: nil)
    view.isEditable = false
    view.isSelectable = true
    let selection = "👋 Привет"
    view.text = "A " + selection + " B"
    let range = NSRange(location: 2, length: selection.utf16.count)
    var attempted: [String] = []
    view.authorizeCopy = { value in attempted.append(value); return false }
    view.selectedRange = range
    view.copy(nil)
    await view.export?.value
    #expect(attempted == [selection])
    view.selectedRange = range
    view.copy(nil)
    let cancelled = view.export
    view.cancelExport()
    await cancelled?.value
    #expect(attempted == [selection])
    view.isSelectable = false
    view.copy(nil)
    #expect(view.export == nil)
}

@MainActor @Test func streamedTextPreservesStylesAndReplacesCorrections() {
    let view = ResponseTextView(frame: CGRect(x: 0, y: 0, width: 280, height: 100), textContainer: nil)
    view.isEditable = false
    view.isSelectable = false
    let intro = "👋 Привет"
    let initial = NSAttributedString(string: intro, attributes: [.foregroundColor: UIColor.label])
    view.install(initial, streaming: true)
    let appended = NSMutableAttributedString(attributedString: view.textStorage)
    appended.append(NSAttributedString(string: " مرحبا"))
    view.install(appended, streaming: true)
    #expect(view.text == intro + " مرحبا")
    let corrected = NSAttributedString(string: intro + " مرحبا!",
        attributes: [.foregroundColor: UIColor.systemBlue])
    view.install(corrected, streaming: true)
    #expect(view.text == corrected.string)
    let ink = view.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
    #expect(ink == .systemBlue)
    view.install(NSAttributedString(string: "Other"), streaming: true)
    #expect(view.text == "Other")
}

@MainActor @Test func selectionSurvivesRestylingButNeverMovesAcrossEdits() async {
    let view = ResponseTextView(frame: CGRect(x: 0, y: 0, width: 280, height: 100), textContainer: nil)
    view.isEditable = false
    view.isSelectable = true
    let source = "A 👋 Привет\nمرحبا"
    view.install(NSAttributedString(string: source), streaming: false)
    let selection = NSRange(location: 2, length: source.utf16.count - 2)
    view.selectedRange = selection
    view.install(NSAttributedString(string: source, attributes: [.foregroundColor: UIColor.label]), streaming: false)
    #expect(view.selectedRange == selection)
    var copied = false
    view.authorizeCopy = { _ in copied = true; return true }
    view.copy(nil)
    let pending = view.export
    view.install(NSAttributedString(string: "New text"), streaming: false)
    await pending?.value
    #expect(!copied)
    #expect(view.selectedRange.length == 0)
    #expect(view.export == nil)
}
#endif
