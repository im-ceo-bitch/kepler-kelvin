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
    public var stableSidebar = false
    public var closingSwipeEnabled = true
    /// Exclude native bottom navigation and the footer from drawer drag starts.
    public var reservedBottomGestureHeight: Double = 0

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

/// Decide gesture ownership from the original touch, not its current position.
/// Geometry is local to the same overlay that receives the drag.
public enum OverlayGesturePolicy {
    public static func permitsStart(x: Double, y: Double, width: Double, height: Double,
                                    bottomSafeArea: Double, isRightToLeft: Bool,
                                    translationX: Double, translationY: Double,
                                    active: Bool, progress: Double,
                                    configuration: OverlayConfiguration) -> Bool {
        guard [x, y, width, height, bottomSafeArea, translationX, translationY, progress].allSatisfy(\.isFinite),
              width > 0, height > 0, x >= 0, x <= width, y >= 0, y <= height else { return false }
        let reserved = configuration.reservedBottomGestureHeight
        if reserved > 0 && y >= max(0, height - reserved - max(0, bottomSafeArea)) { return false }
        let dx = isRightToLeft ? -translationX : translationX
        guard abs(dx) > abs(translationY) * 1.25 else { return false }
        if active { return configuration.closingSwipeEnabled && !(progress >= 0.999 && dx > 0) }
        let leading = isRightToLeft ? width - x : x
        return configuration.edgeSwipeEnabled && dx > 0 && leading <= max(0, configuration.edgeWidth)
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
    /// Match a forward release velocity without overshoot. The velocity is
    /// measured in fractions of the remaining distance per animation duration.
    public static func settle(_ time: Double, initialVelocity: Double = 0) -> Double {
        let t = clamp(time), k = 6.0
        let v = initialVelocity.isFinite ? min(k, max(0, initialVelocity)) : 0
        let coefficient = k - v
        return clamp((1 - (1 + coefficient * t) * exp(-k * t)) / (1 - (1 + coefficient) * exp(-k)))
    }
    /// Consume the recognition threshold once. A reversal then tracks the
    /// finger continuously, including when it interrupts an existing settle.
    public static func dragOrigin(progress: Double, initialTranslation: Double, distance: Double, threshold: Double) -> Double {
        let consumed = min(max(0, threshold), abs(initialTranslation))
        return clamp(progress) - (initialTranslation < 0 ? -consumed : consumed) / max(1, distance)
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


/// Stable route identities, independent of display strings and chat titles.
public enum KelvinTab: String, CaseIterable, Hashable, Sendable {
    case kelvin, passwords, account
}

public enum KelvinNavigationSelection: Equatable, Hashable, Sendable {
    case tab(KelvinTab)
    case chat(String)

    public var activeTab: KelvinTab {
        switch self {
        case .tab(let tab): return tab
        case .chat: return .kelvin
        }
    }

    public func isChatSelected(_ id: String) -> Bool { self == .chat(id) }

    /// Selecting the already active bottom tab preserves the current chat.
    /// The sidebar wordmark is a separate action that intentionally opens home.
    public func selectingTab(_ tab: KelvinTab) -> Self {
        activeTab == tab ? self : .tab(tab)
    }
}

public struct KelvinSidebarChat: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let isPinned: Bool
    public init(id: String, title: String, isPinned: Bool = false) {
        self.id = id; self.title = title; self.isPinned = isPinned
    }
}

public extension OverlayConfiguration {
    /// Preserve the existing display-link physics. Widen only the sidebar's text area
    /// to match the reference, while reserving an independent trailing dismiss target.
    static var kelvinReference: Self {
        var value = Self.reference
        value.menuWidthFraction = 0.90
        value.minimumDismissWidth = 44
        value.stableSidebar = true
        value.menuBlur = 0
        // The solid sidebar and trailing scrim separate the layers without
        // re-blurring the live timeline on each interactive display frame.
        value.backgroundBlur = 0
        value.menuTravel = 36
        value.reservedBottomGestureHeight = 112
        return value
    }
}

public struct KelvinTabItem: Identifiable, Sendable {
    public var id: KelvinTab
    public var title: String
    public var symbol: String
    public var selectedSymbol: String
    public init(_ id: KelvinTab, title: String, symbol: String, selectedSymbol: String? = nil) {
        self.id = id; self.title = title; self.symbol = symbol; self.selectedSymbol = selectedSymbol ?? symbol
    }
    public static var standard: [Self] { [
        .init(.kelvin, title: "Kelvin", symbol: "house", selectedSymbol: "house.fill"),
        .init(.passwords, title: "Kelvin.passwords", symbol: "lock.shield", selectedSymbol: "lock.shield.fill"),
        .init(.account, title: "Kelvin ID", symbol: "person.crop.circle", selectedSymbol: "person.crop.circle.fill")
    ] }

    /// Keep the three product destinations in canonical order even when a host
    /// supplies custom symbols, translated titles, duplicate or missing items.
    public static func canonical(_ items: [Self]) -> [Self] {
        standard.map { fallback in items.first { $0.id == fallback.id } ?? fallback }
    }
}


/// Dimensions derived from the three-slot reference. Only the track is invisible.
public enum KelvinTabBarMetrics {
    public static let trackOpacity: Double = 0
    public static let maximumWidth: Double = 258
    public static let indicatorHeight: Double = 44
    public static let indicatorInset: Double = 8
    public static let hitHeight: Double = 48
}
