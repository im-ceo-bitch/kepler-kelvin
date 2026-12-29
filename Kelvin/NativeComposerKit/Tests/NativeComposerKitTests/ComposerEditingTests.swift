import Foundation
import XCTest
@testable import NativeComposerKit

final class ComposerEditingTests: XCTestCase {
    func testBufferIdentityChangesOnlyAcrossEditors() {
        let chat = ComposerDraftContent(text: "same", hasFiles: false, hasProtectedCard: false)
        let file = ComposerDraftContent(text: "same", hasFiles: true, hasProtectedCard: false)
        let caption = ComposerDraftContent(text: "typing", hasFiles: true, hasProtectedCard: false)
        let card = ComposerDraftContent(text: "same", hasFiles: false, hasProtectedCard: true)
        XCTAssertEqual(Set([chat.buffer, file.buffer, card.buffer]).count, 3)
        XCTAssertEqual(file.buffer, caption.buffer)
    }

    func testFocusWaitsForFirstTransferWithoutInvalidatingSubsequentFiles() {
        let chat = ComposerDraftContent.Buffer.chat
        let files = ComposerDraftContent.Buffer.caption
        var picker = ComposerPickerReturn<Int>()
        picker.record(9, wasFocused: true)
        XCTAssertFalse(picker.consume(in: 9, allowed: true, active: true, covered: chat.holdsEditor(attachmentActive: true)))
        XCTAssertTrue(picker.consume(in: 9, allowed: true, active: true, covered: files.holdsEditor(attachmentActive: true)))
        XCTAssertFalse(picker.consume(in: 9, allowed: true, active: true, covered: files.holdsEditor(attachmentActive: false)))
        picker.record(9, wasFocused: true)
        XCTAssertTrue(picker.consume(in: 9, allowed: true, active: true, covered: chat.holdsEditor(attachmentActive: false)))
    }

    func testConfirmOnlyWhenRemovalWouldDiscardCaption() {
        let withCaption = ComposerDraftContent(text: "draft", hasFiles: true, hasProtectedCard: false)
        let without = ComposerDraftContent(text: "", hasFiles: true, hasProtectedCard: false)
        XCTAssertTrue(withCaption.removingDiscardsCaption(fileCount: 1))
        XCTAssertFalse(withCaption.removingDiscardsCaption(fileCount: 2))
        XCTAssertFalse(without.removingDiscardsCaption(fileCount: 1))
    }

    func testStopRemainsDisabledUntilCancellationCompletes() {
        func unexpectedValidation() -> Bool { XCTFail("Stop must not validate the next draft"); return true }
        XCTAssertTrue(ComposerActivationGate.primaryEnabled(generating: true, stopping: false, ready: unexpectedValidation()))
        XCTAssertFalse(ComposerActivationGate.primaryEnabled(generating: true, stopping: true, ready: unexpectedValidation()))
        XCTAssertFalse(ComposerActivationGate.primaryEnabled(generating: false, stopping: false, ready: false))
        XCTAssertTrue(ComposerActivationGate.primaryEnabled(generating: false, stopping: false, ready: true))
    }

    func testFilesAndProtectedCardsAcceptAnEmptyCaption() {
        for file in [true, false] {
            let draft = ComposerDraftContent(text: "", hasFiles: file, hasProtectedCard: !file)
            XCTAssertEqual(draft.validated(when: true, make: { $0 }, canSubmit: { $0.isEmpty }), "")
        }
        let empty = ComposerDraftContent(text: " \t\n ", hasFiles: false, hasProtectedCard: false)
        XCTAssertNil(empty.validated(when: true, make: { $0 }, canSubmit: { _ in XCTFail(); return true }))
    }

    func testHostValidationUsesRawBytesAndKeepsRejectedDraft() {
        let draft = ComposerDraftContent(text: " 🚲\n", hasFiles: false, hasProtectedCard: false)
        var count = 0
        XCTAssertNil(draft.validated(when: true, make: { $0 }, canSubmit: { raw in
            count = raw.utf8.count
            return count <= 4
        }))
        XCTAssertEqual(count, 6)
        XCTAssertEqual(draft.validated(when: true, make: { $0 }, canSubmit: { _ in true }), " 🚲\n")
    }

    func testUnavailableSendDoesNotMakeOrValidateASubmission() {
        let draft = ComposerDraftContent(text: "next", hasFiles: false, hasProtectedCard: false)
        XCTAssertNil(draft.validated(when: false, make: { value in XCTFail(); return value },
                                     canSubmit: { _ in XCTFail(); return true }))
        XCTAssertEqual(draft.text, "next")
    }

    func testCaretAndSelectionDuringDictationAppend() {
        let original = "Мой ✈️"
        let appended = original + " завтра"
        let end = NSRange(location: appended.utf16.count, length: 0)
        XCTAssertEqual(ComposerDraftSelection.afterReplacement(old: original, new: appended,
            selection: NSRange(location: original.utf16.count, length: 0)), end)
        let selected = NSRange(location: 0, length: 3)
        XCTAssertEqual(ComposerDraftSelection.afterReplacement(old: original, new: appended, selection: selected), selected)
        XCTAssertEqual(ComposerDraftSelection.afterReplacement(old: original, new: "",
            selection: selected), NSRange(location: 0, length: 0))
    }

    func testSelectionNeverSplitsUTF16OrOverflowsWhenDraftChanges() {
        let original = "abcd"
        let replacement = "🚲"
        XCTAssertEqual(ComposerDraftSelection.afterReplacement(old: original, new: replacement,
            selection: NSRange(location: 1, length: 0)), NSRange(location: 0, length: 0))
        XCTAssertEqual(ComposerDraftSelection.afterReplacement(old: original, new: replacement,
            selection: NSRange(location: 1, length: Int.max)), NSRange(location: 0, length: 2))
        XCTAssertEqual(ComposerDraftSelection.afterReplacement(old: original, new: replacement,
            selection: NSRange(location: NSNotFound, length: 0)), NSRange(location: 2, length: 0))
    }

    func testFocusWaitsForPickerAndActiveSceneAndRestoresOnlyOnce() {
        var ticket = ComposerPickerReturn<String>()
        ticket.record("draft", wasFocused: true)
        XCTAssertFalse(ticket.consume(in: "draft", allowed: true, active: false, covered: false))
        XCTAssertFalse(ticket.consume(in: "draft", allowed: true, active: true, covered: true))
        XCTAssertTrue(ticket.consume(in: "draft", allowed: true, active: true, covered: false))
        XCTAssertFalse(ticket.consume(in: "draft", allowed: true, active: true, covered: false))
    }

    func testLockSwitchAndBackgroundDiscardPendingFocus() {
        var ticket = ComposerPickerReturn<Int>()
        ticket.record(1, wasFocused: false)
        XCTAssertFalse(ticket.consume(in: 1, allowed: true, active: true, covered: false))
        ticket.record(1, wasFocused: true)
        XCTAssertFalse(ticket.consume(in: 1, allowed: false, active: false, covered: true))
        XCTAssertFalse(ticket.consume(in: 1, allowed: true, active: true, covered: false))
        ticket.record(1, wasFocused: true)
        XCTAssertFalse(ticket.consume(in: 2, allowed: true, active: true, covered: false))
        XCTAssertFalse(ticket.consume(in: 1, allowed: true, active: true, covered: false))
        ticket.record(1, wasFocused: true)
        ticket.cancel()
        XCTAssertFalse(ticket.consume(in: 1, allowed: true, active: true, covered: false))
    }

    func testDynamicTypeTransitionReservesOneLineBeforeRemeasurement() {
        for value: CGFloat in [32, .nan, .infinity] {
            let dock = ComposerDockLayout(width: 390, compactHeight: true, expanded: true, secure: false,
                menu: true, microphone: true, limit: 40, measuredHeight: value, lineHeight: 62.1,
                empty: false, thumbnail: 72)
            XCTAssertEqual(dock.editorHeight, 71)
            XCTAssertEqual(dock.editorLimit, 71)
            XCTAssertEqual(dock.height, 119)
        }
    }

    func testReadBudgetBoundedByRemainingBytesCountAndPerItemLimit() {
        let limits = ComposerImportLimits(maxCount: 3, maxItemBytes: 10, maxTotalBytes: 18)
        XCTAssertEqual(limits.bytesAvailable(after: [], absoluteLimit: 8), 8)
        XCTAssertEqual(limits.bytesAvailable(after: [3], absoluteLimit: 20), 10)
        XCTAssertEqual(limits.bytesAvailable(after: [8, 7], absoluteLimit: 20), 3)
        XCTAssertEqual(limits.bytesAvailable(after: [1, 2, 3], absoluteLimit: 20), 0)
        XCTAssertEqual(limits.bytesAvailable(after: [10, 8], absoluteLimit: 20), 0)
    }

    func testReadBudgetRejectsInvalidLimitsAndCannotOverflow() {
        var limits = ComposerImportLimits(maxCount: 5, maxItemBytes: .max, maxTotalBytes: .max)
        XCTAssertEqual(limits.bytesAvailable(after: [Int.max - 1, 10], absoluteLimit: .max), 0)
        XCTAssertEqual(limits.bytesAvailable(after: [-1], absoluteLimit: 100), 0)
        limits.maxCount = .min
        XCTAssertEqual(limits.bytesAvailable(after: [], absoluteLimit: 100), 0)
    }
}
