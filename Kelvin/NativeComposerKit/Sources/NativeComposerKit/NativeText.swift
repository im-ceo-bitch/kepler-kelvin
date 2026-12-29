#if os(iOS)
import SwiftUI
import UIKit

/// UIKit owns editing, selection, marked text and the native keyboard throughout a draft.
private final class PlaceholderTextView: UITextView {
    let hint = UILabel()
    var expansion: CGFloat = 0
    var centeredSingleLine = false
    var rightToLeft = false
    var didLayout: (() -> Void)?
    var didAttach: (() -> Void)?
    var submitDraft: (() -> Void)?
    // Keep plain Return and Shift–Return with the native multiline editor.
    // The command is installed only on this view, never on a hidden tab.
    override var keyCommands: [UIKeyCommand]? {
        guard submitDraft != nil, isEditable else { return super.keyCommands }
        let send = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(sendDraft(_:)))
        return [send] + (super.keyCommands ?? [])
    }
    @objc private func sendDraft(_ command: UIKeyCommand) {
        guard isFirstResponder, isEditable, markedTextRange == nil else { return }
        submitDraft?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { didAttach?() }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        defer { didLayout?() }
        guard !hint.isHidden else { return }
        let line = font?.lineHeight ?? 22
        // Never change the text container insets while the user is editing.
        let top = centeredSingleLine && !isFirstResponder && !hasText
            ? max(4, (bounds.height - line) / 2) : 4
        let width = min(bounds.width, max(0, hint.intrinsicContentSize.width))
        let travel = (bounds.width - width) / 2 * (1 - expansion)
        hint.frame = CGRect(x: rightToLeft ? bounds.width - width - travel : travel,
                            y: top, width: width, height: line)
    }
    func refreshHint() {
        guard hint.isHidden != hasText else { return }
        hint.isHidden = hasText
        if !hasText { setNeedsLayout() }
    }
}

struct NativeText: UIViewRepresentable {
    @Environment(\.layoutDirection) private var direction
    @Binding var text: String
    @Binding var focused: Bool
    @Binding var height: CGFloat
    var placeholder: String
    var expansion: Double
    var maxHeight: CGFloat
    var privateInput = false
    var secureEntry = false
    var centeredSingleLine = false
    var keyboardType: UIKeyboardType = .default
    var singleLine = false
    var locked = false
    // The binding holds committed text only. The host must not submit a stale
    // prefix midway through an IME candidate selection.
    var markedInput: Binding<Bool> = .constant(false)
    var onSubmitShortcut: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let v = PlaceholderTextView()
        let c = context.coordinator
        v.backgroundColor = .clear
        v.font = .preferredFont(forTextStyle: .body)
        v.textColor = .label
        v.textAlignment = .natural
        v.adjustsFontForContentSizeCategory = true
        v.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        v.textContainer.lineFragmentPadding = 0
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.hint.textColor = .placeholderText
        v.hint.font = v.font
        v.hint.adjustsFontForContentSizeCategory = true
        v.hint.lineBreakMode = .byTruncatingTail
        v.hint.isUserInteractionEnabled = false
        v.hint.isAccessibilityElement = false
        v.addSubview(v.hint)
        v.isScrollEnabled = false
        v.accessibilityLabel = placeholder
        v.accessibilityIdentifier = "kelvin.composer.editor"
        v.keyboardType = keyboardType
        v.returnKeyType = singleLine ? .done : .default
        v.isSecureTextEntry = secureEntry
        v.isEditable = !locked
        c.configureTraits(v)
        v.text = text
        v.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        c.synchronizedText = text
        v.delegate = c
        if onSubmitShortcut != nil {
            v.submitDraft = { [weak c] in c?.submitIfPossible() }
        }
        // updateUIView may request focus before insertion into its window.
        // Reconcile once on attachment, without polling or delaying typing.
        v.didAttach = { [weak v, weak c] in
            guard let v, let c else { return }
            c.synchronizeFocus(v)
        }
        v.didLayout = { [weak v, weak c] in
            guard let v, let c else { return }
            c.scheduleMeasure(v)
        }
        return v
    }
    func updateUIView(_ v: UITextView, context: Context) {
        let c = context.coordinator
        c.parent = self
        c.applyExternalTextIfNeeded(v)
        c.configureTraits(v)
        if let v = v as? PlaceholderTextView {
            let progress = CGFloat(ComposerMotion.clamp(expansion))
            let rtl = direction == .rightToLeft
            if v.hint.text != placeholder || v.expansion != progress ||
                v.centeredSingleLine != centeredSingleLine || v.rightToLeft != rtl {
                v.hint.text = placeholder
                v.expansion = progress
                v.centeredSingleLine = centeredSingleLine
                v.rightToLeft = rtl
                v.hint.textAlignment = v.rightToLeft ? .right : .left
                v.setNeedsLayout()
            }
            v.refreshHint()
        }
        if v.accessibilityLabel != placeholder { v.accessibilityLabel = placeholder }
        if v.isEditable == locked { v.isEditable = !locked }
        c.synchronizeFocus(v)
        c.scheduleMeasure(v)
    }
    static func dismantleUIView(_ v: UITextView, coordinator: Coordinator) {
        coordinator.invalidate()
        (v as? PlaceholderTextView)?.didLayout = nil
        (v as? PlaceholderTextView)?.didAttach = nil
        (v as? PlaceholderTextView)?.submitDraft = nil
        v.delegate = nil
        v.text = ""
        v.resignFirstResponder()
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NativeText
        // The last value exchanged with the host, NOT a snapshot of the caret.
        // Normal keystrokes are acknowledged by the binding; they never call v.text = ….
        var synchronizedText = ""
        private var applyingExternal = false
        private var composing = false
        private var measureQueued = false
        // UIKit can lay out the same view many times during keyboard movement,
        // caret blinking, dictation and scrolling. Do not lay out its text again.
        private struct MeasurementKey: Equatable {
            let width: CGFloat
            let limit: CGFloat
            let lineHeight: CGFloat
            let pointSize: CGFloat
            let fontName: String
            let marked: Bool
        }
        private var measured: MeasurementKey?
        private func measurementKey(_ v: UITextView) -> MeasurementKey {
            MeasurementKey(width: v.bounds.width, limit: parent.maxHeight,
                lineHeight: v.font?.lineHeight ?? 22, pointSize: v.font?.pointSize ?? 17,
                fontName: v.font?.fontName ?? "", marked: v.markedTextRange != nil)
        }
        private var focusQueued = false
        private var invalidated = false
        private var traitKey: String?
        init(_ parent: NativeText) { self.parent = parent }
        func invalidate() { invalidated = true; synchronizedText = "" }

        func submitIfPossible() {
            guard !invalidated, !applyingExternal, !composing, !parent.locked,
                  !parent.singleLine, !parent.secureEntry, parent.focused else { return }
            parent.onSubmitShortcut?()
        }
        func configureTraits(_ v: UITextView) {
            let restricted = parent.privateInput || parent.secureEntry
            let key = "\(restricted)|\(parent.secureEntry)|\(parent.keyboardType.rawValue)|\(parent.singleLine)"
            guard key != traitKey else { return }
            traitKey = key
            v.keyboardType = parent.keyboardType
            v.returnKeyType = parent.singleLine ? .done : .default
            v.autocorrectionType = restricted ? .no : .yes
            v.spellCheckingType = restricted ? .no : .yes
            v.smartQuotesType = restricted ? .no : .default
            v.smartDashesType = restricted ? .no : .default
            v.smartInsertDeleteType = restricted ? .no : .default
            v.autocapitalizationType = restricted ? .none : .sentences
            v.textContentType = nil
            // Private fields and protected descriptions stay inside the editor.
            // Ordinary chat retains native drag, dictation and writing assistance.
            v.textDragInteraction?.isEnabled = !restricted
            if #available(iOS 18.0, *) { v.writingToolsBehavior = restricted ? .none : .default }
            if #available(iOS 17.0, *) { v.inlinePredictionType = restricted ? .no : .default }
            if v.isFirstResponder { v.reloadInputViews() }
        }
        func applyExternalTextIfNeeded(_ v: UITextView) {
            let incoming = parent.text
            guard incoming != synchronizedText else { return }
            // Do not replace an unfinished IME composition (Chinese/Japanese/etc.).
            guard v.markedTextRange == nil, !composing else { return }
            synchronizedText = incoming
            let old = v.text ?? ""
            guard old != incoming else { return }
            applyingExternal = true
            let previous = v.selectedRange
            measured = nil
            v.text = incoming
            if incoming.isEmpty, v.contentOffset.y != 0 { v.setContentOffset(.zero, animated: false) }
            v.selectedRange = ComposerDraftSelection.afterReplacement(old: old, new: incoming, selection: previous)
            applyingExternal = false
            (v as? PlaceholderTextView)?.refreshHint()
        }
        func synchronizeFocus(_ v: UITextView) {
            guard !invalidated, !focusQueued, (parent.focused && !parent.locked) != v.isFirstResponder else { return }
            focusQueued = true
            DispatchQueue.main.async { [weak self, weak v] in
                guard let self else { return }; self.focusQueued = false
                guard !self.invalidated, let v, v.window != nil else { return }
                let wanted = self.parent.focused && !self.parent.locked
                if wanted && !v.isFirstResponder { v.becomeFirstResponder() }
                else if !wanted && v.isFirstResponder { v.resignFirstResponder() }
            }
        }
        func textView(_ v: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard !invalidated, !parent.locked else { return false }
            if parent.secureEntry {
                let value = (v.text ?? "") as NSString
                guard range.location >= 0, range.length >= 0, range.location <= value.length,
                      range.length <= value.length - range.location,
                      value.replacingCharacters(in: range, with: text).utf8.count <= 8192 else { return false }
            }
            if parent.singleLine && text == "\n" && v.markedTextRange == nil { v.resignFirstResponder(); return false }
            return true
        }
        func textViewDidBeginEditing(_ v: UITextView) {
            guard !invalidated, !parent.locked else { return }
            if !parent.focused { parent.focused = true }
            scheduleMeasure(v)
        }
        func textViewDidEndEditing(_ v: UITextView) {
            guard !invalidated else { return }
            if parent.locked {
                // Setting isEditable can synchronously notify the delegate from
                // updateUIView. Publish the focus change on the next main turn.
                DispatchQueue.main.async { [weak self, weak v] in
                    guard let self, let v, !self.invalidated, !v.isFirstResponder else { return }
                    if self.composing { self.commitIfPossible(v) }
                    if self.parent.locked && self.parent.focused { self.parent.focused = false }
                }
                return
            }
            if composing { commitIfPossible(v) }
            if parent.focused { parent.focused = false }
        }
        func textViewDidChange(_ v: UITextView) {
            guard !applyingExternal, !invalidated, !parent.locked else { return }
            measured = nil
            commitIfPossible(v)
            (v as? PlaceholderTextView)?.refreshHint()
            scheduleMeasure(v)
        }
        func textViewDidChangeSelection(_ v: UITextView) {
            // Some IMEs end marked text through selection changes alone.
            guard composing, v.markedTextRange == nil, !applyingExternal else { return }
            DispatchQueue.main.async { [weak self, weak v] in
                guard let self, let v, !self.invalidated, self.composing else { return }
                self.commitIfPossible(v)
                self.scheduleMeasure(v)
            }
        }
        private func commitIfPossible(_ v: UITextView) {
            guard !applyingExternal, !invalidated else { return }
            if v.markedTextRange != nil {
                if !composing { parent.markedInput.wrappedValue = true }
                composing = true
                return
            }
            let wasComposing = composing
            composing = false
            if wasComposing { parent.markedInput.wrappedValue = false }
            // A host reset during marked text wins once composition finishes.
            if wasComposing && parent.text != synchronizedText {
                applyExternalTextIfNeeded(v); return
            }
            let value = v.text ?? ""
            synchronizedText = value
            if parent.text != value { parent.text = value }
        }
        func scheduleMeasure(_ v: UITextView) {
            guard !measureQueued, !invalidated, v.bounds.width > 1, measured != measurementKey(v) else { return }
            measureQueued = true
            DispatchQueue.main.async { [weak self, weak v] in
                guard let self else { return }
                defer { self.measureQueued = false }
                guard !self.invalidated, let v, v.window != nil, v.bounds.width > 1 else { return }
                let key = self.measurementKey(v)
                guard self.measured != key else { return }
                let fit = v.sizeThatFits(CGSize(width: key.width, height: .greatestFiniteMagnitude))
                let metrics = ComposerEditorMetrics(fittingHeight: fit.height, lineHeight: key.lineHeight, limit: key.limit)
                self.measured = key
                if v.isScrollEnabled != metrics.scrolling && !key.marked {
                    v.isScrollEnabled = metrics.scrolling
                    if !metrics.scrolling && v.contentOffset.y != 0 { v.setContentOffset(.zero, animated: false) }
                    if metrics.scrolling, v.isFirstResponder, v.selectedRange.location != NSNotFound {
                        v.scrollRangeToVisible(v.selectedRange)
                    }
                }
                let value = metrics.height
                if abs(value - self.parent.height) > 0.5 { self.parent.height = value }
            }
        }
    }
}
#endif
