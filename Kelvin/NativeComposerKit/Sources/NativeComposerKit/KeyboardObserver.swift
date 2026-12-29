#if os(iOS)
import SwiftUI
import UIKit

public extension View {
    /// Visibility only. Keep keyboard placement in the system safe area.
    func kelvinDockedKeyboardChanged(_ changed: @escaping (Bool) -> Void) -> some View {
        background {
            ComposerKeyboardObserver(changed: changed)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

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
        private weak var observedWindow: UIWindow?
        private var revision: UInt = 0
        private var docked: Bool?
        private var transition = ComposerKeyboardTransition()
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard observedWindow !== window else { return }
            stop()
            if let window {
                observedWindow = window
                let center = NotificationCenter.default
                center.addObserver(self, selector: #selector(willChange(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
                center.addObserver(self, selector: #selector(willChange(_:)), name: UIResponder.keyboardDidShowNotification, object: nil)
                center.addObserver(self, selector: #selector(willChange(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
                center.addObserver(self, selector: #selector(willChange(_:)), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
                center.addObserver(self, selector: #selector(willHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
                center.addObserver(self, selector: #selector(willHide(_:)), name: UIResponder.keyboardDidHideNotification, object: nil)
                center.addObserver(self, selector: #selector(becameKey(_:)), name: UIWindow.didBecomeKeyNotification, object: window)
                refreshWhenKey()
            }
        }
        func stop() {
            NotificationCenter.default.removeObserver(self)
            revision &+= 1
            observedWindow = nil; docked = nil; transition = ComposerKeyboardTransition()
        }
        @objc private func becameKey(_ notification: Notification) {
            transition = ComposerKeyboardTransition()
            refreshWhenKey()
        }
        private func refreshWhenKey() {
            // A tab or picker can detach the probe between willShow and didHide.
            // Reconcile after layout without feeding UIKit any custom inset.
            revision &+= 1
            let scheduled = revision
            DispatchQueue.main.async { [weak self] in
                guard let self, self.revision == scheduled, let window = self.observedWindow,
                      self.window === window, window.isKeyWindow else { return }
                self.publish(ComposerKeyboardGeometry.isDocked(window.keyboardLayoutGuide.layoutFrame, in: window.bounds))
            }
        }
        private func relevant(_ notification: Notification, window: UIWindow) -> Bool {
            if let screen = notification.object as? UIScreen, screen !== window.screen { return false }
            if let local = notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool, !local { return false }
            return observedWindow === window && window.isKeyWindow
        }
        @objc private func willChange(_ notification: Notification) {
            guard let window, relevant(notification, window: window) else { return }
            if notification.name == UIResponder.keyboardDidShowNotification { transition.didShow() }
            guard let screenFrame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else {
                if transition.mayReconcileHiddenFrame { refreshWhenKey() }
                return
            }
            let frame = window.convert(screenFrame, from: window.screen.coordinateSpace)
            let atBottom = ComposerKeyboardGeometry.isDocked(frame, in: window.bounds)
            if notification.name == UIResponder.keyboardWillShowNotification { transition.willShow(docked: atBottom) }
            if atBottom {
                publish(true)
            } else if transition.mayReconcileHiddenFrame && (notification.name == UIResponder.keyboardDidChangeFrameNotification ||
                                        notification.name == UIResponder.keyboardDidShowNotification) {
                // A stale hidden end frame can arrive after a newer show.
                // Only the live key window may release the reserved bar.
                refreshWhenKey()
            }
        }
        @objc private func willHide(_ notification: Notification) {
            guard let window, relevant(notification, window: window) else { return }
            if notification.name == UIResponder.keyboardWillHideNotification {
                transition.willHide()
                return
            }
            guard transition.mayReconcileHiddenFrame else { return }
            // A second keyboard may have started to appear during an
            // interactive hide. Reconcile with UIKit before unhiding the bar.
            refreshWhenKey()
        }
        private func publish(_ value: Bool) {
            revision &+= 1
            guard value != docked else { return }
            docked = value; changed(value)
        }
    }
}
#endif
