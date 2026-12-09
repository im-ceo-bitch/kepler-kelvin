import Foundation

/// Tunable, device-independent parameters. Distances are iOS points, times seconds.
public struct OverlayConfiguration: Equatable, Sendable {
    public var openingDuration: Double
    public var closingDuration: Double
    public var backgroundBlur: Double
    public var menuBlur: Double
    public var menuTravel: Double
    public var backgroundTravel: Double
    public var dragDistance: Double
    public var edgeWidth: Double
    public var edgeSwipeEnabled: Bool
    public var hapticsEnabled: Bool
    public var tintStrength: Double
    public var menuWidthFraction: Double
    public var menuMaximumWidth: Double
    public var minimumDismissWidth: Double
    public var tapOutsideToDismiss: Bool

    public init(openingDuration: Double = 0.34, closingDuration: Double = 0.30,
                backgroundBlur: Double = 25, menuBlur: Double = 9,
                menuTravel: Double = 52, backgroundTravel: Double = 0,
                dragDistance: Double = 260, edgeWidth: Double = 22,
                edgeSwipeEnabled: Bool = true, hapticsEnabled: Bool = false,
                tintStrength: Double = 1, menuWidthFraction: Double = 0.74,
                menuMaximumWidth: Double = 420, minimumDismissWidth: Double = 76,
                tapOutsideToDismiss: Bool = true) {
        self.openingDuration = openingDuration
        self.closingDuration = closingDuration
        self.backgroundBlur = backgroundBlur
        self.menuBlur = menuBlur
        self.menuTravel = menuTravel
        self.backgroundTravel = backgroundTravel
        self.dragDistance = dragDistance
        self.edgeWidth = edgeWidth
        self.edgeSwipeEnabled = edgeSwipeEnabled
        self.hapticsEnabled = hapticsEnabled
        self.tintStrength = tintStrength
        self.menuWidthFraction = menuWidthFraction
        self.menuMaximumWidth = menuMaximumWidth
        self.minimumDismissWidth = minimumDismissWidth
        self.tapOutsideToDismiss = tapOutsideToDismiss
    }
    public static let reference = Self()
}

/// Sidebar geometry, in logical points. The right/trailing area is never allocated to menu rows.
public enum OverlayLayout {
    public static func menuWidth(availableWidth: Double, configuration: OverlayConfiguration = .reference) -> Double {
        let width = max(0, availableWidth.isFinite ? availableWidth : 0)
        let fraction = configuration.menuWidthFraction.isFinite ? min(0.90, max(0.35, configuration.menuWidthFraction)) : 0.74
        let maximum = configuration.menuMaximumWidth.isFinite ? max(0, configuration.menuMaximumWidth) : 420
        let requestedDismiss = configuration.minimumDismissWidth.isFinite ? max(44, configuration.minimumDismissWidth) : 76
        // On tiny split-screen layouts keep at least 55% available for the menu.
        let reserved = min(requestedDismiss, width * 0.45)
        return max(0, min(width * fraction, maximum, width - reserved))
    }
}

/// Pure motion math, shared by the renderer and portable tests.
public enum OverlayMotion {
    public static func clamp(_ x: Double) -> Double { min(1, max(0, x.isFinite ? x : 0)) }
    public static func phase(_ p: Double, _ start: Double, _ end: Double) -> Double {
        guard end > start else { return p >= end ? 1 : 0 }
        return clamp((p - start) / (end - start))
    }
    public static func smooth(_ x: Double) -> Double {
        let t = clamp(x); return t * t * (3 - 2 * t)
    }
    /// Monotonic critically damped response, normalized to reach the endpoint exactly.
    public static func settle(_ time: Double) -> Double {
        let t = clamp(time), k = 6.0
        return clamp((1 - (1 + k * t) * exp(-k * t)) / (1 - (1 + k) * exp(-k)))
    }
    public static func dragProgress(origin: Double, translation: Double, distance: Double) -> Double {
        clamp(origin + translation / max(1, distance))
    }
    /// Projected end translation from DragGesture. Small drags revert to the original state.
    public static func destination(progress: Double, predictedProgress: Double, wasOpen: Bool) -> Bool {
        let p = clamp(progress), q = clamp(predictedProgress)
        if abs(q - p) > 0.18 && abs(p - (wasOpen ? 1 : 0)) > 0.045 { return q > p }
        return p >= (wasOpen ? 0.58 : 0.42)
    }
    public struct Frame: Equatable, Sendable {
        public let background: Double
        public let menuOpacity: Double
        public let menuPosition: Double
        public let menuFocus: Double
        public let controls: Double
        public let originalControls: Double
        public init(progress: Double) {
            let p = OverlayMotion.clamp(progress)
            background = OverlayMotion.smooth(OverlayMotion.phase(p, 0, 0.84))
            menuOpacity = OverlayMotion.smooth(OverlayMotion.phase(p, 0.18, 0.73))
            menuPosition = OverlayMotion.settle(OverlayMotion.phase(p, 0.12, 1))
            menuFocus = OverlayMotion.smooth(OverlayMotion.phase(p, 0.30, 0.92))
            controls = OverlayMotion.smooth(OverlayMotion.phase(p, 0.19, 0.70))
            originalControls = 1 - OverlayMotion.smooth(OverlayMotion.phase(p, 0, 0.36))
        }
    }
}
