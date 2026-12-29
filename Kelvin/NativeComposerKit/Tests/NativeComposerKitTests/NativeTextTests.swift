#if os(iOS)
import XCTest
import SwiftUI
import UIKit
@testable import NativeComposerKit

private final class FocusProbeTextView: UITextView {
    private(set) var requests = 0
    override func becomeFirstResponder() -> Bool {
        requests += 1
        return false
    }
}

private final class MeasuringTextView: UITextView {
    private(set) var fittingCalls = 0
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        fittingCalls += 1
        return CGSize(width: size.width, height: 50)
    }
}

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
    func testRapidMenuActionsRunOnceAndIgnoreStaleMenu() {
        let presentation = ComposerPresentation()
        presentation.animation = nil
        var count = 0
        let old = ComposerMenuAction(id: "photos", icon: "photo", title: "Photos", run: { count += 1 })
        presentation.menuActions = [old]
        presentation.panel = .menu
        presentation.activate(old)
        presentation.activate(old)
        XCTAssertEqual(count, 1)
        XCTAssertTrue(presentation.menuActions.isEmpty)
        let new = ComposerMenuAction(id: "photos", icon: "photo", title: "Photos", run: { count += 1 })
        presentation.menuActions = [new]
        presentation.panel = .menu
        presentation.activate(old)
        XCTAssertEqual(count, 1)
        presentation.activate(new)
        XCTAssertEqual(count, 2)
    }
    func testDetachedEditorCannotRewriteNextDraft() {
        var draft = "old"
        let coordinator = editor(Binding(get: { draft }, set: { draft = $0 })).makeCoordinator()
        let view = UITextView()
        view.text = "stale callback"
        coordinator.invalidate()
        draft = "new conversation"
        coordinator.textViewDidChange(view)
        XCTAssertEqual(draft, "new conversation")
    }
    func testLayoutOnlyPassesReuseMeasurementUntilInputOrWidthChanges() async {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 640))
        let view = MeasuringTextView(frame: CGRect(x: 0, y: 0, width: 290, height: 44), textContainer: nil)
        window.addSubview(view)
        let coordinator = editor(.constant("")).makeCoordinator()
        coordinator.scheduleMeasure(view)
        await nextMainTurn()
        let initial = view.fittingCalls
        XCTAssertGreaterThan(initial, 0)
        for _ in 0..<100 { coordinator.scheduleMeasure(view) }
        await nextMainTurn()
        XCTAssertEqual(view.fittingCalls, initial)
        view.bounds.size.width = 262
        coordinator.scheduleMeasure(view)
        await nextMainTurn()
        XCTAssertEqual(view.fittingCalls, initial + 1)
        coordinator.textViewDidChange(view)
        await nextMainTurn()
        XCTAssertEqual(view.fittingCalls, initial + 2)
        XCTAssertTrue(view.window === window)
    }

    func testQueuedFocusReadsLatestIntentAndRejectsDetachedEditor() async {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 640))
        let view = FocusProbeTextView()
        window.addSubview(view)
        var intent = true
        let native = NativeText(text: .constant(""), focused: Binding(get: { intent }, set: { intent = $0 }),
                            height: .constant(32), placeholder: "Message", expansion: 1, maxHeight: 120)
        let coordinator = native.makeCoordinator()
        coordinator.synchronizeFocus(view)
        intent = false
        await nextMainTurn()
        XCTAssertEqual(view.requests, 0)
        intent = true
        coordinator.synchronizeFocus(view)
        coordinator.synchronizeFocus(view)
        await nextMainTurn()
        XCTAssertEqual(view.requests, 1)
        coordinator.synchronizeFocus(view)
        coordinator.invalidate()
        await nextMainTurn()
        XCTAssertEqual(view.requests, 1)
        XCTAssertTrue(view.window === window)
    }

    func testStaleDismissalDoesNotCloseReplacementPanel() {
        let presentation = ComposerPresentation()
        presentation.animation = nil
        presentation.present(.model, using: nil)
        let first = presentation.generation
        presentation.dismiss()
        presentation.present(.menu, using: nil)
        presentation.dismiss(ifCurrent: first)
        XCTAssertEqual(presentation.panel, .menu)
        presentation.dismiss(ifCurrent: presentation.generation)
        XCTAssertEqual(presentation.panel, .none)
    }

    func testSwiftUIMapperRespectsReduceMotion() {
        for role in KelvinInteractionMotion.allCases {
            XCTAssertNil(role.animation(reduced: true))
            XCTAssertNotNil(role.animation(reduced: false))
        }
    }

    func testHostSelectionFeedbackHookIsOptional() {
        var config = ComposerConfiguration()
        var activations = 0
        XCTAssertNil(config.onSelectionChanged)
        config.onSelectionChanged = { activations += 1 }
        config.onSelectionChanged?()
        XCTAssertEqual(activations, 1)
    }

    func testShortcutOnlySubmitsFocusedEditableMultilineDraft() {
        var count = 0
        var editor = NativeText(text: .constant("draft"), focused: .constant(true),
                                height: .constant(36), placeholder: "Message", expansion: 1,
                                maxHeight: 120, onSubmitShortcut: { count += 1 })
        let coordinator = editor.makeCoordinator()
        coordinator.submitIfPossible()
        XCTAssertEqual(count, 1)
        editor.locked = true
        coordinator.parent = editor
        coordinator.submitIfPossible()
        editor.locked = false
        editor.secureEntry = true
        coordinator.parent = editor
        coordinator.submitIfPossible()
        editor.secureEntry = false
        editor.singleLine = true
        coordinator.parent = editor
        coordinator.submitIfPossible()
        editor.singleLine = false
        coordinator.parent = editor
        coordinator.invalidate()
        coordinator.submitIfPossible()
        XCTAssertEqual(count, 1)
    }

    func testOrdinaryReturnAndSecureRangeValidation() {
        var native = editor(.constant("draft"))
        let view = UITextView()
        view.text = "draft"
        let coordinator = native.makeCoordinator()
        XCTAssertTrue(coordinator.textView(view, shouldChangeTextIn: NSRange(location: 5, length: 0), replacementText: "\n"))
        native.secureEntry = true
        native.singleLine = true
        coordinator.parent = native
        for range in [NSRange(location: NSNotFound, length: 0), NSRange(location: 1, length: .max)] {
            XCTAssertFalse(coordinator.textView(view, shouldChangeTextIn: range, replacementText: "x"))
        }
        XCTAssertFalse(coordinator.textView(view, shouldChangeTextIn: NSRange(location: 5, length: 0), replacementText: "\n"))
        XCTAssertFalse(coordinator.textView(view, shouldChangeTextIn: NSRange(location: 5, length: 0),
                                             replacementText: String(repeating: "🚲", count: 2048)))
    }

    func testDictationAppendPreservesActiveSelection() {
        var draft = "hello there"
        let coordinator = editor(Binding(get: { draft }, set: { draft = $0 })).makeCoordinator()
        let view = UITextView()
        view.text = draft
        coordinator.synchronizedText = draft
        let selected = NSRange(location: 0, length: 5)
        view.selectedRange = selected
        draft += " 👋"
        coordinator.applyExternalTextIfNeeded(view)
        XCTAssertEqual(view.selectedRange, selected)
        XCTAssertEqual(view.text, draft)
    }

    private func nextMainTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
#endif
