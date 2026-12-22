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
    override func layoutSubviews() {
        super.layoutSubviews()
        let line = font?.lineHeight ?? 22
        // Never change the text container insets while the user is editing.
        let top = centeredSingleLine && !isFirstResponder && (text ?? "").isEmpty
            ? max(4, (bounds.height - line) / 2) : 4
        let width = min(bounds.width, max(0, hint.intrinsicContentSize.width))
        let travel = (bounds.width - width) / 2 * (1 - expansion)
        hint.frame = CGRect(x: rightToLeft ? bounds.width - width - travel : travel,
                            y: top, width: width, height: line)
        didLayout?()
    }
    func refreshHint() { hint.isHidden = !(text ?? "").isEmpty }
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
            v.hint.text = placeholder
            v.expansion = CGFloat(ComposerMotion.clamp(expansion))
            v.centeredSingleLine = centeredSingleLine
            v.rightToLeft = direction == .rightToLeft
            v.hint.textAlignment = v.rightToLeft ? .right : .left
            v.refreshHint()
            v.setNeedsLayout()
        }
        if v.accessibilityLabel != placeholder { v.accessibilityLabel = placeholder }
        if v.isEditable == locked { v.isEditable = !locked }
        c.synchronizeFocus(v)
        c.scheduleMeasure(v)
    }
    static func dismantleUIView(_ v: UITextView, coordinator: Coordinator) {
        coordinator.invalidate()
        (v as? PlaceholderTextView)?.didLayout = nil
        v.delegate = nil
        if coordinator.parent.secureEntry { v.text = "" }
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
        private var focusQueued = false
        private var invalidated = false
        private var traitKey: String?
        init(_ parent: NativeText) { self.parent = parent }
        func invalidate() { invalidated = true; synchronizedText = "" }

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
            let oldLength = (old as NSString).length
            let previous = v.selectedRange
            v.text = incoming
            let length = (incoming as NSString).length
            if previous.location == NSNotFound || previous.location >= oldLength || incoming.hasPrefix(old) {
                // A clear, draft restore or appended dictation puts the insertion point at the end.
                v.selectedRange = NSRange(location: length, length: 0)
            } else {
                let start = min(previous.location, length)
                v.selectedRange = NSRange(location: start, length: min(previous.length, length - start))
            }
            applyingExternal = false
            (v as? PlaceholderTextView)?.refreshHint()
        }
        func synchronizeFocus(_ v: UITextView) {
            guard !focusQueued, (parent.focused && !parent.locked) != v.isFirstResponder else { return }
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
            if parent.secureEntry && ((v.text ?? "") as NSString).replacingCharacters(in: range, with: text).utf8.count > 8192 { return false }
            if parent.singleLine && text == "\n" && v.markedTextRange == nil { v.resignFirstResponder(); return false }
            return !parent.locked
        }
        func textViewDidBeginEditing(_ v: UITextView) {
            if !parent.focused { parent.focused = true }
            scheduleMeasure(v)
        }
        func textViewDidEndEditing(_ v: UITextView) {
            if composing { commitIfPossible(v) }
            if parent.focused { parent.focused = false }
        }
        func textViewDidChange(_ v: UITextView) {
            guard !applyingExternal, !invalidated else { return }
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
            }
        }
        private func commitIfPossible(_ v: UITextView) {
            guard !applyingExternal, !invalidated else { return }
            if v.markedTextRange != nil { composing = true; return }
            let wasComposing = composing
            composing = false
            // A host reset during marked text wins once composition finishes.
            if wasComposing && parent.text != synchronizedText {
                applyExternalTextIfNeeded(v); return
            }
            let value = v.text ?? ""
            synchronizedText = value
            if parent.text != value { parent.text = value }
        }
        func scheduleMeasure(_ v: UITextView) {
            guard !measureQueued, !invalidated else { return }
            measureQueued = true
            DispatchQueue.main.async { [weak self, weak v] in
                guard let self else { return }
                defer { self.measureQueued = false }
                guard !self.invalidated, let v, v.window != nil, v.bounds.width > 1 else { return }
                let limit = max(32, self.parent.maxHeight)
                let fit = max(32, ceil(v.sizeThatFits(CGSize(width: v.bounds.width, height: .greatestFiniteMagnitude)).height))
                let scroll = fit > limit + 1
                if v.isScrollEnabled != scroll && v.markedTextRange == nil {
                    v.isScrollEnabled = scroll
                    if scroll, v.isFirstResponder, v.selectedRange.location != NSNotFound {
                        v.scrollRangeToVisible(v.selectedRange)
                    }
                }
                let value = min(limit, fit)
                if abs(value - self.parent.height) > 0.5 { self.parent.height = value }
            }
        }
    }
}
#endif
