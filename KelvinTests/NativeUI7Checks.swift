import Foundation
@main struct NativeUI7Checks {
    static func main() throws {
        let models = ["openai/gpt-fixture", "openai/gpt-other"]
        let snapshot = PassSIWCModelSnapshot(subject: "subject-A", clientID: "client-A", models: models, limits: [models[0]: 8192], selected: models[1], checkedAt: Date())
        let restored = try JSONDecoder().decode(PassSIWCModelSnapshot.self, from: JSONEncoder().encode(snapshot))
        precondition(restored.matches(subject: "subject-A", clientID: "client-A"))
        precondition(restored.selected == models[1])
        precondition(!restored.matches(subject: "subject-B", clientID: "client-A"))
        precondition(!restored.matches(subject: "subject-A", clientID: "client-B"))
        let invalid = PassSIWCModelSnapshot(subject: "subject-A", clientID: "client-A", models: models, limits: [:], selected: "openai/missing", checkedAt: Date())
        precondition(!invalid.matches(subject: "subject-A", clientID: "client-A"))
        let malformed = PassSIWCModelSnapshot(subject: "subject-A", clientID: "client-A", models: ["wrong"], limits: [:], selected: "wrong", checkedAt: Date())
        precondition(!malformed.matches(subject: "subject-A", clientID: "client-A"))
        var revoked = restored; revoked.requiresConsent = true
        let persisted = try JSONDecoder().decode(PassSIWCModelSnapshot.self, from: JSONEncoder().encode(revoked))
        precondition(persisted.requiresConsent == true)
        precondition(KelvinTab.allCases.count == 3)
        precondition(KelvinTabBarMetrics.trackOpacity == 0)
        precondition(KelvinTabItem.canonical([]).map(\.id) == [.kelvin, .passwords, .account])
        precondition(KelvinTabItem.canonical([.init(.account, title: "A", symbol: "person")]).map(\.id) == [.kelvin, .passwords, .account])
        precondition(KelvinNavigationSelection.chat("a").selectingTab(.kelvin) == .chat("a"))
        precondition(KelvinNavigationSelection.chat("a").selectingTab(.passwords) == .tab(.passwords))
        precondition(OverlayMotion.dragProgress(origin: 0, translation: 130, distance: 260) == 0.5)
        precondition(OverlayMotion.dragProgress(origin: 0.5, translation: -130, distance: 260) == 0)
        precondition(OverlayMotion.destination(progress: 0.1, predictedProgress: 0.1, wasOpen: false) == false)
        precondition(OverlayMotion.destination(progress: 0.5, predictedProgress: 0.5, wasOpen: false))
        precondition(OverlayMotion.destination(progress: 0.2, predictedProgress: 0.2, wasOpen: true) == false)
        print("PASS 18 portable snapshot/navigation assertions")
    }
}
