#if os(iOS)
  import SwiftUI
  import UIKit
  private final class PlaceholderTextView: UITextView {
    let hint = UILabel()
    var expansion: CGFloat = 0
    override func layoutSubviews() {
      super.layoutSubviews()
      let w = min(bounds.width, max(0, hint.intrinsicContentSize.width))
      hint.frame = CGRect(
        x: (bounds.width - w) / 2 * (1 - expansion), y: textContainerInset.top, width: w,
        height: font?.lineHeight ?? 22)
    }
    func refreshHint() { hint.isHidden = !(text ?? "").isEmpty }
  }
  struct NativeText: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    @Binding var height: CGFloat
    var placeholder: String
    var expansion: Double
    var maxHeight: CGFloat
    var privateInput = false
    var keyboardType: UIKeyboardType = .default
    var singleLine = false
    var locked = false
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
      let v = PlaceholderTextView()
      v.delegate = context.coordinator
      v.backgroundColor = .clear
      v.font = .preferredFont(forTextStyle: .body)
      v.adjustsFontForContentSizeCategory = true
      v.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
      v.textContainer.lineFragmentPadding = 0
      v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      v.hint.textColor = .placeholderText
      v.hint.font = v.font
      v.hint.adjustsFontForContentSizeCategory = true
      v.hint.isUserInteractionEnabled = false
      v.hint.isAccessibilityElement = false
      v.addSubview(v.hint)
      v.isScrollEnabled = false
      v.accessibilityLabel = placeholder
      v.keyboardType = keyboardType
      if singleLine { v.returnKeyType = .done }
      if privateInput {
        v.autocorrectionType = .no; v.spellCheckingType = .no
        v.smartQuotesType = .no; v.smartDashesType = .no
        v.smartInsertDeleteType = .no; v.textContentType = nil
        v.autocapitalizationType = .none
        if #available(iOS 17.0, *) { v.inlinePredictionType = .no }
      }
      return v
    }
    func updateUIView(_ v: UITextView, context: Context) {
      let c = context.coordinator
      c.parent = self
      if v.text != text && v.markedTextRange == nil {
        let selection = v.selectedRange
        v.text = text
        let count = (text as NSString).length
        let start = min(selection.location, count)
        v.selectedRange = NSRange(location: start, length: min(selection.length, count - start))
      }
      if let v = v as? PlaceholderTextView {
        v.hint.text = placeholder
        v.expansion = CGFloat(ComposerMotion.clamp(expansion))
        v.hint.textAlignment = .natural
        v.refreshHint()
        v.setNeedsLayout()
      }
      v.accessibilityLabel = placeholder
      v.textAlignment = .natural
      v.textColor = .label
      v.isEditable = !locked
      if (locked && v.isFirstResponder) || focused != v.isFirstResponder {
        DispatchQueue.main.async { [weak v, weak c] in
          guard let v, let c, v.window != nil else { return }
          if c.parent.locked && v.isFirstResponder { v.resignFirstResponder() }
          else if c.parent.focused && !c.parent.locked && !v.isFirstResponder {
            v.becomeFirstResponder()
          } else if !c.parent.focused && v.isFirstResponder {
            v.resignFirstResponder()
          }
        }
      }
      c.measure(v)
    }
    final class Coordinator: NSObject, UITextViewDelegate {
      var parent: NativeText
      init(_ parent: NativeText) { self.parent = parent }
      func textView(_ v: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if parent.singleLine && text == "\n" && v.markedTextRange == nil {
          v.resignFirstResponder(); return false
        }
        return true
      }
      func textViewDidBeginEditing(_ v: UITextView) {
        parent.focused = true
        measure(v)
      }
      func textViewDidEndEditing(_ v: UITextView) { parent.focused = false }
      func textViewDidChange(_ v: UITextView) {
        if v.markedTextRange == nil { parent.text = v.text }
        (v as? PlaceholderTextView)?.refreshHint()
        measure(v)
      }
      func measure(_ v: UITextView) {
        guard v.bounds.width > 1 else { return }
        let limit = max(32, parent.maxHeight)
        let fit =
          (v.text ?? "").isEmpty
          ? 32
          : max(
            32,
            v.sizeThatFits(CGSize(width: v.bounds.width, height: .greatestFiniteMagnitude)).height)
        let scroll = fit > limit + 1
        if v.isScrollEnabled != scroll { v.isScrollEnabled = scroll }
        if abs(min(limit, fit) - parent.height) > 0.5 {
          DispatchQueue.main.async { [weak self, weak v] in
            guard let self, let v, v.window != nil else { return }
            let value = min(
              max(32, self.parent.maxHeight),
              (v.text ?? "").isEmpty
                ? 32
                : max(
                  32,
                  v.sizeThatFits(CGSize(width: v.bounds.width, height: .greatestFiniteMagnitude))
                    .height))
            if abs(value - self.parent.height) > 0.5 { self.parent.height = value }
          }
        }
      }
    }
  }
#endif
