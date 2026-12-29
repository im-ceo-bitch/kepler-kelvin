#if os(iOS)
import SwiftUI
import UIKit

/// Reuses the same persistent UITextView as NativeComposer, without chat actions.
/// This is for metadata and ordinary notes, NOT password or recovery-key entry.
public struct NativePrivateField: View {
    @Environment(\.isEnabled) private var enabled
    @Binding private var text: String
    @State private var focused = false
    @State private var measured: CGFloat = 32
    private let prompt: String
    private let minimum: CGFloat
    private let maximum: CGFloat
    private let keyboardType: UIKeyboardType
    private let singleLine: Bool
    public init(_ prompt: String, text: Binding<String>, minimumHeight: CGFloat = 32, maximumHeight: CGFloat = 120, keyboardType: UIKeyboardType = .default, singleLine: Bool = true) {
        self.prompt = prompt; _text = text
        minimum = max(32, minimumHeight); maximum = max(minimum, maximumHeight)
        self.keyboardType = keyboardType; self.singleLine = singleLine
    }
    public var body: some View {
        NativeText(text: $text, focused: $focused, height: $measured, placeholder: prompt,
                   expansion: 1, maxHeight: maximum, privateInput: true, keyboardType: keyboardType, singleLine: singleLine, locked: !enabled)
            .frame(height: max(minimum, measured))
            .accessibilityLabel(prompt)
    }
}
#endif
