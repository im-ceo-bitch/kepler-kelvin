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
        checkSidebarDrag()
        checkReleaseTiming()
        checkCloseEvents()
        print("PASS portable navigation, drag ownership, release continuity, interruption and dismissal checks")
    }

    private static func checkSidebarDrag() {
        let config = OverlayConfiguration.kelvinReference
        for width in [320.0, 375, 390, 414, 430, 852] {
            let distance = OverlayLayout.dragDistance(width: width, configuration: config)
            precondition(distance == OverlayLayout.menuWidth(availableWidth: width, configuration: config))
            precondition(OverlayLayout.dragDistance(width: width, leadingSafeArea: 44, configuration: config) == distance + 44)
            precondition(width - distance >= 44)
            for rtl in [false, true] {
                let edge = rtl ? width - 3 : 3
                func permits(_ start: Double, _ y: Double, _ dx: Double, _ dy: Double = 0) -> Bool {
                    OverlayGesturePolicy.permitsStart(x: start, y: y, width: width, height: 810,
                        bottomSafeArea: 34, isRightToLeft: rtl, translationX: rtl ? -dx : dx,
                        translationY: dy, active: false, progress: 0, configuration: config)
                }
                precondition(permits(edge, 280, 18))
                precondition(!permits(width - edge, 280, 18))
                precondition(!permits(edge, 280, -18))
                precondition(!permits(edge, 280, 18, 19))
                precondition(!permits(edge, 704, 18))
            }
            var drag = OverlayMotion.Drag(progress: 0.3, translation: 12, threshold: 12, distance: distance)
            drag.track(45)
            precondition(abs((drag.progress - 0.3) * distance - 33) < 1e-8)
            drag.track(2 * distance)
            precondition(drag.progress == 1)
            drag.track(2 * distance - 9)
            precondition(abs((1 - drag.progress) * distance - 9) < 1e-8)
            drag.track(-distance)
            precondition(drag.progress == 0)
            drag.track(-distance + 8)
            precondition(abs(drag.progress * distance - 8) < 1e-8)
            precondition(!drag.release(pointsPerSecond: 2000, wasOpen: false).open)
            drag.track(-distance + 45)
            precondition(drag.release(pointsPerSecond: 900, wasOpen: false).open)
            drag.track(-45)
            precondition(!drag.release(pointsPerSecond: -900, wasOpen: true).open)
        }
    }

    private static func checkReleaseTiming() {
        let config = OverlayConfiguration.kelvinReference
        for open in [true, false] {
            let start = open ? 0.35 : 0.65
            let end = open ? 1.0 : 0.0
            let velocity = open ? 2.0 : -2.0
            let timing = OverlayMotion.Settlement(from: start, open: open, velocity: velocity, reduced: false, configuration: config)
            let dt = 0.000001
            let initial = OverlayMotion.settle(dt / timing.duration, initialVelocity: timing.initialVelocity)
            precondition(abs(initial * (end - start) / dt - velocity) < 0.001)
            let reversed = OverlayMotion.Settlement(from: start, open: !open, velocity: velocity, reduced: false, configuration: config)
            precondition(reversed.initialVelocity == 0)
            let reduced = OverlayMotion.Settlement(from: start, open: open, velocity: velocity, reduced: true, configuration: config)
            precondition(reduced.duration < timing.duration && reduced.initialVelocity == 0)
            for hz in [60.0, 120] {
                var previous = start
                for step in 1...Int(ceil(hz * timing.duration)) {
                    let t = Double(step) / hz / timing.duration
                    let next = start + (end - start) * OverlayMotion.settle(t, initialVelocity: timing.initialVelocity)
                    precondition(open ? next >= previous : next <= previous)
                    previous = next
                }
                precondition(abs(previous - end) < 1e-8)
            }
        }
    }

    private static func checkCloseEvents() {
        var drawer = OverlayMotion.Presentation()
        // A cancelled edge peek must not trigger deferred navigation.
        precondition(!drawer.didClose(presented: false, active: true))
        precondition(!drawer.didClose(presented: false, active: false))
        // Closing, catching the still-moving panel and reopening is one session.
        precondition(!drawer.didClose(presented: true, active: true))
        precondition(!drawer.didClose(presented: false, active: true))
        precondition(!drawer.didClose(presented: true, active: true))
        precondition(!drawer.didClose(presented: false, active: true))
        precondition(drawer.didClose(presented: false, active: false))
        precondition(!drawer.didClose(presented: false, active: false))
        // A snap to closed, without a display-link tick, also completes once.
        precondition(!drawer.didClose(presented: true, active: true))
        precondition(drawer.didClose(presented: false, active: false))
    }
}
