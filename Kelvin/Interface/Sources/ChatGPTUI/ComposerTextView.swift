#if os(iOS)
    import SwiftUI
    import UIKit

    /// One native text editor for typing, multiline expansion and interactive keyboard dismissal.
    /// Preserve UIKit's selection and input composition rather than recreating the editor on focus changes.
    public struct ComposerTextView: UIViewRepresentable {
        @Binding var text: String
        @Binding var focused: Bool
        var autocorrect: Bool
        var tint: Color
        var maximumHeight: CGFloat = 186
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        public init(text: Binding<String>, focused: Binding<Bool>, autocorrect: Bool = true, tint: Color = .primary, maximumHeight: CGFloat = 186) {
            _text = text; _focused = focused; self.autocorrect = autocorrect; self.tint = tint; self.maximumHeight = maximumHeight
        }
        public func makeUIView(context: Context) -> UITextView {
            let view = UITextView()
            view.backgroundColor = .clear
            view.textColor = .label
            view.font = UIFont.preferredFont(forTextStyle: .body)
            view.adjustsFontForContentSizeCategory = true
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.contentInset = .zero
            view.isScrollEnabled = false
            view.keyboardDismissMode = .interactive
            view.delegate = context.coordinator
            view.accessibilityIdentifier = "messageComposer"
            view.accessibilityLabel = "Message"
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return view
        }
        private func attributes(for view: UITextView) -> [NSAttributedString.Key: Any] {
            let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: view.traitCollection)
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = max(24, ceil(font.lineHeight))
            return [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
        }
        public func updateUIView(_ view: UITextView, context: Context) {
            context.coordinator.parent = self
            let attributes = attributes(for: view)
            // Do not replace marked text (IME/Uzbek or other international keyboards) or reset the cursor.
            if view.text != text && view.markedTextRange == nil {
                let selection = view.selectedRange
                view.attributedText = NSAttributedString(string: text, attributes: attributes)
                let length = (text as NSString).length
                let start = selection.location == NSNotFound ? length : min(selection.location, length)
                view.selectedRange = NSRange(location: start, length: min(selection.length, length - start))
                view.invalidateIntrinsicContentSize()
            }
            view.tintColor = UIColor(tint)
            let correction: UITextAutocorrectionType = autocorrect ? .yes : .no
            if view.autocorrectionType != correction { view.autocorrectionType = correction }
            view.typingAttributes = attributes
            if focused && !view.isFirstResponder && view.window != nil { view.becomeFirstResponder() }
            if !focused && view.isFirstResponder { view.resignFirstResponder() }
        }
        public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
            guard let width = proposal.width, width > 0 else { return nil }
            let content = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            let height = min(maximumHeight, max(25, ceil(content.height)))
            let scroll = content.height > maximumHeight
            if uiView.isScrollEnabled != scroll { uiView.isScrollEnabled = scroll }
            context.coordinator.lastHeight = height
            return CGSize(width: width, height: height)
        }
        public func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
        @MainActor public final class Coordinator: NSObject, UITextViewDelegate {
            var parent: ComposerTextView
            var lastHeight: CGFloat = 25
            init(parent: ComposerTextView) { self.parent = parent }
            public func textViewDidChange(_ textView: UITextView) {
                let value = textView.text ?? ""
                guard parent.text != value else { return }
                let width = textView.bounds.width
                let fitted = width > 0 ? min(parent.maximumHeight, max(25, ceil(textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))) : lastHeight
                let changedLine = abs(fitted - lastHeight) > 1
                lastHeight = fitted
                if changedLine && !parent.reduceMotion && textView.markedTextRange == nil {
                    withAnimation(.smooth(duration: 0.20)) { parent.text = value; textView.invalidateIntrinsicContentSize() }
                } else { parent.text = value; textView.invalidateIntrinsicContentSize() }
            }
            public func textViewDidBeginEditing(_ textView: UITextView) { if !parent.focused { parent.focused = true } }
            public func textViewDidEndEditing(_ textView: UITextView) { if parent.focused { parent.focused = false } }
        }
    }
#endif
