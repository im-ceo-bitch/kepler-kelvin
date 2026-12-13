#if os(iOS)
import XCTest
import SwiftUI
import UIKit
@testable import NativeComposerKit

/// UIKit regression tests; require an iOS test destination, not Linux SwiftPM.
@MainActor final class NativeTextTests: XCTestCase {
    private func editor(_ value: Binding<String>) -> NativeText {
        NativeText(text: value, focused: .constant(false), height: .constant(32),
                   placeholder: "Message", expansion: 1, maxHeight: 120)
    }
    func testKeystrokeDoesNotMoveCaretOnHostAcknowledgement() {
        var draft = "абв"
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let native = editor(binding)
        let coordinator = native.makeCoordinator()
        let view = UITextView()
        coordinator.synchronizedText = draft
        view.text = "абгв"
        view.selectedRange = NSRange(location: 3, length: 0)
        coordinator.textViewDidChange(view)
        XCTAssertEqual(draft, "абгв")
        coordinator.applyExternalTextIfNeeded(view)
        XCTAssertEqual(view.selectedRange, NSRange(location: 3, length: 0))
        XCTAssertEqual(view.text, "абгв")
    }
    func testSelectionIsNotOverwrittenByUnrelatedUpdate() {
        var draft = "hello world"
        let coordinator = editor(Binding(get: { draft }, set: { draft = $0 })).makeCoordinator()
        let view = UITextView()
        view.text = draft; coordinator.synchronizedText = draft
        view.selectedRange = NSRange(location: 0, length: 5)
        coordinator.applyExternalTextIfNeeded(view)
        XCTAssertEqual(view.selectedRange, NSRange(location: 0, length: 5))
    }
    func testExternalDictationAppendAndClearUseUTF16() {
        var draft = "Hello 👋"
        let coordinator = editor(Binding(get: { draft }, set: { draft = $0 })).makeCoordinator()
        let view = UITextView()
        view.text = draft; coordinator.synchronizedText = draft
        view.selectedRange = NSRange(location: (draft as NSString).length, length: 0)
        draft += " мир"
        coordinator.applyExternalTextIfNeeded(view)
        XCTAssertEqual(view.text, draft)
        XCTAssertEqual(view.selectedRange.location, (draft as NSString).length)
        draft = ""
        coordinator.applyExternalTextIfNeeded(view)
        XCTAssertEqual(view.text, "")
        XCTAssertEqual(view.selectedRange.location, 0)
    }
    func testPrivateTraitsDisableCorrection() {
        let view = UITextView()
        var native = editor(.constant(""))
        let coordinator = native.makeCoordinator()
        coordinator.configureTraits(view)
        XCTAssertEqual(view.autocorrectionType, .yes)
        XCTAssertEqual(view.spellCheckingType, .yes)
        native.privateInput = true
        coordinator.parent = native
        coordinator.configureTraits(view)
        XCTAssertEqual(view.autocorrectionType, .no)
        XCTAssertEqual(view.spellCheckingType, .no)
        XCTAssertEqual(view.inlinePredictionType, .no)
    }
}
#endif
