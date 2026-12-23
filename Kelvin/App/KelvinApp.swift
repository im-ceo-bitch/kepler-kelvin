import SwiftUI
import UIKit
import Combine
import KelvinPassKit

@main struct KelvinApp: App {
    @AppStorage private var language: String
    @AppStorage("kelvin.ui.accent") private var accent = KelvinDesign.defaultAccent
    @State private var preferredLanguages = Locale.preferredLanguages
    @State private var deviceLocale = Locale.current
    init() {
        KelvinLanguage.prepare()
        _language = AppStorage(wrappedValue: KelvinLanguage.selection(), KelvinLanguage.preferenceKey)
    }
    var body: some Scene {
        WindowGroup {
            let code = KelvinLanguage.resolved(language, preferred: preferredLanguages)
            KelvinIdentityGate()
                // SwiftUI native controls consume tint, custom package views use Color.accentColor.
                .accentColor(KelvinDesign.accent(accent))
                .tint(KelvinDesign.accent(accent))
                .environment(\.locale, Locale(identifier: code))
                .environment(\.kelvinRegionalLocale, KelvinLanguage.regionalLocale(code, device: deviceLocale))
                .environment(\.layoutDirection, KelvinLanguage.descriptor(code).isRightToLeft ? .rightToLeft : .leftToRight)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in KelvinQuickRuntime.shared.invalidate() }
                .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in preferredLanguages = Locale.preferredLanguages; deviceLocale = Locale.current }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in preferredLanguages = Locale.preferredLanguages; deviceLocale = Locale.current }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { note in
                    if let scene = note.object as? UIWindowScene { KelvinSnapshotProtection.shared.cover(scene) }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)) { note in
                    if let scene = note.object as? UIWindowScene { KelvinSnapshotProtection.shared.cover(scene) }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { note in
                    if let scene = note.object as? UIWindowScene { KelvinSnapshotProtection.shared.remove(scene) }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { note in
                    if let scene = note.object as? UIWindowScene { KelvinSnapshotProtection.shared.remove(scene) }
                }
        }
    }
}

// A non-key, scene-scoped opaque window covers navigation, sheets and full-screen
// presentations before the OS snapshots the app. It never participates in active UI.
// This does not prevent screenshots or screen recording while the scene is active.
@MainActor private final class KelvinSnapshotProtection {
    static let shared = KelvinSnapshotProtection()
    private var covers: [ObjectIdentifier: UIWindow] = [:]

    func cover(_ scene: UIWindowScene) {
        let key = ObjectIdentifier(scene)
        guard covers[key] == nil else { return }
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view.backgroundColor = .black
        controller.view.isAccessibilityElement = false
        controller.view.accessibilityElementsHidden = true
        window.rootViewController = controller
        window.backgroundColor = .black
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
        window.isUserInteractionEnabled = false
        covers[key] = window
        window.isHidden = false // Never makeKeyAndVisible: do not steal keyboard or authentication focus.
    }

    func remove(_ scene: UIWindowScene) {
        guard let window = covers.removeValue(forKey: ObjectIdentifier(scene)) else { return }
        window.isHidden = true
        window.rootViewController = nil
    }
}
