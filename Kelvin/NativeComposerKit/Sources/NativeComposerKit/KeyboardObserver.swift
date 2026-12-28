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
        private var docked: Bool?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window, !observing {
                observing = true
                let center = NotificationCenter.default
                center.addObserver(self, selector: #selector(willChange(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
                center.addObserver(self, selector: #selector(willChange(_:)), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
                center.addObserver(self, selector: #selector(willHide(_:)), name: UIResponder.keyboardDidHideNotification, object: nil)
                center.addObserver(self, selector: #selector(becameKey(_:)), name: UIWindow.didBecomeKeyNotification, object: window)
                refreshWhenKey()
            } else if window == nil { stop() }
        }
        func stop() {
            NotificationCenter.default.removeObserver(self)
            observing = false; docked = nil
        }
        @objc private func becameKey(_ notification: Notification) { refreshWhenKey() }
        private func refreshWhenKey() {
            // A tab or picker can detach the probe between willShow and didHide.
            // Reconcile after layout without feeding UIKit any custom inset.
            let previous = docked
            DispatchQueue.main.async { [weak self] in
                guard let self, self.observing, self.docked == previous, let window = self.window, window.isKeyWindow else { return }
                self.publish(ComposerKeyboardGeometry.isDocked(window.keyboardLayoutGuide.layoutFrame, in: window.bounds))
            }
        }
        private func relevant(_ notification: Notification, window: UIWindow) -> Bool {
            if let screen = notification.object as? UIScreen, screen !== window.screen { return false }
            if let local = notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool, !local { return false }
            return window.isKeyWindow
        }
        @objc private func willChange(_ notification: Notification) {
            guard let window, relevant(notification, window: window),
                  let screenFrame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
            let frame = window.convert(screenFrame, from: window.screen.coordinateSpace)
            let atBottom = ComposerKeyboardGeometry.isDocked(frame, in: window.bounds)
            if atBottom || notification.name == UIResponder.keyboardDidChangeFrameNotification { publish(atBottom) }
        }
        @objc private func willHide(_ notification: Notification) {
            guard docked == true, let window, relevant(notification, window: window) else { return }
            publish(false)
        }
        private func publish(_ value: Bool) {
            guard value != docked else { return }
            docked = value; changed(value)
        }
    }
}
#endif
