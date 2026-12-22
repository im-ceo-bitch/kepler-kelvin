import XCTest
@testable import KelvinRichResponses

final class RichResponseChecks: XCTestCase {
    func testMixedMarkdown() {
        let model = MarkdownDocumentModel(source: "# Title\n\n**Bold** text.\n\n| Name | Count |\n| --- | ---: |\n| One | 2 |\n\n![Local description](https://example.invalid/photo.png)")
        XCTAssertTrue(model.blocks.contains { if case .heading = $0 { return true }; return false })
        XCTAssertTrue(model.blocks.contains { if case .table = $0 { return true }; return false })
        XCTAssertTrue(model.blocks.contains { if case .paragraph(let values) = $0 { return values.contains { if case .image = $0 { return true }; return false } }; return false })
    }
    func testCardsRejectCommandsAndBadValues() {
        let valid = #"{"version":1,"kind":"checklist","title":"Trip","items":[{"label":"Tickets","checked":false}]}"#
        XCTAssertNotNil(KelvinResponseCard.parse(valid))
        XCTAssertNil(KelvinResponseCard.parse(#"{"version":1,"kind":"checklist","title":"Trip","items":[{"label":"Tickets","checked":false,"command":"launch"}]}"#))
        XCTAssertNil(KelvinResponseCard.parse(#"{"version":1,"kind":"metrics","title":"Unsafe","items":[{"label":"X","value":1e20}]}"#))
        XCTAssertNil(KelvinResponseCard.parse(#"{"version":1,"kind":"line","title":"One","items":[{"label":"X","value":1}]}"#))
    }
}
