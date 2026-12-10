#if os(iOS)
import SwiftUI
import UIKit

/// Observes only the attached UIWindow. Safe area remains the sole source of keyboard layout.
/// The notification is used to avoid showing the tab bar behind a still-docked keyboard.
struct ComposerKeyboardObserver: UIViewRepresentable {
    let changed: (Bool) -> Void
    func makeUIView(context: Context) -> KeyboardProbe {
        let view = KeyboardProbe(frame: .zero)
        view.isUserInteractionEnabled = false
        view.changed = changed
        return view
    }
    func updateUIView(_ view: KeyboardProbe, context: Context) { view.changed = changed }
    static func dismantleUIView(_ uiView: KeyboardProbe, coordinator: ()) { uiView.stop() }

    final class KeyboardProbe: UIView {
        var changed: (Bool) -> Void = { _ in }
        private var observing = false
        private var docked = false
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, !observing {
                observing = true
                let center = NotificationCenter.default
                center.addObserver(self, selector: #selector(willChange(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
                center.addObserver(self, selector: #selector(willChange(_:)), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
                center.addObserver(self, selector: #selector(willHide(_:)), name: UIResponder.keyboardDidHideNotification, object: nil)
            } else if window == nil { stop() }
        }
        func stop() {
            NotificationCenter.default.removeObserver(self)
            observing = false; docked = false
        }
        @objc private func willChange(_ notification: Notification) {
            guard let window, window.isKeyWindow,
                  let screenFrame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
            if let local = notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool, !local { return }
            let frame = window.convert(screenFrame, from: window.screen.coordinateSpace)
            let intersection = window.bounds.intersection(frame)
            let atBottom = !intersection.isNull && intersection.height > 50 &&
                abs(intersection.maxY - window.bounds.maxY) < 2 && intersection.width >= window.bounds.width * 0.7
            if atBottom || notification.name == UIResponder.keyboardDidChangeFrameNotification { publish(atBottom) }
        }
        @objc private func willHide(_ notification: Notification) {
            guard docked else { return }
            publish(false)
        }
        private func publish(_ value: Bool) {
            guard value != docked else { return }
            docked = value; changed(value)
        }
    }
}
#endif
