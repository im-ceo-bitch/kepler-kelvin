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
        // The first recognized drag frame must not jump by the threshold.
        // Reversing a gesture mid-settle continues from the displayed fraction.
        for direction in [-1.0, 1.0] {
            for p in [0.0, 0.25, 0.55, 1.0] {
                let start = OverlayMotion.dragOrigin(progress: p, initialTranslation: 12 * direction, distance: 260, threshold: 12)
                let first = OverlayMotion.dragProgress(origin: start, translation: 12 * direction, distance: 260)
                let reversed = OverlayMotion.dragProgress(origin: start, translation: -14 * direction, distance: 260)
                precondition(abs(first - p) < 1e-10)
                precondition(abs(reversed - OverlayMotion.clamp(p - direction * 0.1)) < 1e-10)
            }
        }
        precondition(OverlayMotion.settle(0.1, initialVelocity: 2) > OverlayMotion.settle(0.1))
        for velocity in [-100.0, 0, 1, 4, 6, 500, Double.infinity, Double.nan] {
            var prior = OverlayMotion.settle(0, initialVelocity: velocity)
            precondition(prior == 0)
            for step in 1...120 {
                let value = OverlayMotion.settle(Double(step) / 120, initialVelocity: velocity)
                precondition(value.isFinite && value >= prior && value <= 1)
                prior = value
            }
            precondition(prior == 1)
        }
        print("PASS portable snapshot/navigation, threshold, reversal and monotone settle assertions")
    }
}
