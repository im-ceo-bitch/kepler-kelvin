import XCTest
@testable import NativeComposerKit

final class DictationDraftTests: XCTestCase {
    func testIncrementalResultsReplaceNotDuplicate() {
        var d = ComposerDictationDraft(original: "")
        d.update("Привет")
        d.update("Привет, как дела?")
        XCTAssertEqual(d.text, "Привет, как дела?")
        XCTAssertEqual(d.stableText + d.changing, d.text)
    }
    func testOriginalDraftAndRestart() {
        var d = ComposerDictationDraft(original: "Начало")
        d.update("продолжение")
        XCTAssertEqual(d.text, "Начало продолжение")
        var next = ComposerDictationDraft(original: d.text)
        next.update("конец")
        XCTAssertEqual(next.text, "Начало продолжение конец")
    }
    func testAccentMovesWithNewWords() {
        var d = ComposerDictationDraft(original: "")
        d.update("Привет как")
        d.update("Привет как дела")
        XCTAssertEqual(d.stableText, "Привет как ")
        XCTAssertEqual(d.changing, "дела")
    }
    func testRevisionAndWhitespace() {
        var d = ComposerDictationDraft(original: "строка\n")
        d.update("тест второй")
        d.update("тест  третий")
        XCTAssertEqual(d.text, "строка\nтест  третий")
        XCTAssertEqual(d.stableText + d.changing, d.text)
    }
    func testEmptyRecognitionPreservesDraft() {
        var d = ComposerDictationDraft(original: "исходный")
        d.update("  \n")
        XCTAssertFalse(d.hasSpeech)
        XCTAssertEqual(d.text, "исходный")
        d.update("слово")
        d.update("")
        XCTAssertEqual(d.text, "исходный слово")
    }
}
