#if os(iOS)
import XCTest
import SwiftUI
import UIKit
@testable import NativeComposerKit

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

    private func nextMainTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
#endif
