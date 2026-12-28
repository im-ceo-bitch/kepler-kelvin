#if os(iOS)
import SwiftUI
import UIKit
import QuartzCore

@MainActor private final class DisplayLinkProxy: NSObject {
    weak var owner: OverlayDriver?
    @objc func tick(_ link: CADisplayLink) {
        if let owner = owner { owner.tick(link) } else { link.invalidate() }
    }
}

@MainActor private final class OverlayDriver: ObservableObject {
    @Published private(set) var progress: Double = 0
    @Published private(set) var active = false
    private var link: CADisplayLink?
    private var proxy: DisplayLinkProxy?
    private var start = 0.0, target = 0.0, startTime = 0.0, duration = 0.0
    private var initialVelocity = 0.0
    weak var hostView: UIView?
    var dragging = false

    func snap(_ open: Bool) {
        cancel()
        dragging = false
        drag(open ? 1 : 0)
        if active != open { active = open }
    }
    func cancel() { link?.invalidate(); link = nil; proxy = nil }
    func beginDrag() { cancel(); dragging = true; if !active { active = true } }
    func drag(_ value: Double) {
        let next = OverlayMotion.clamp(value)
        if next != progress { progress = next }
    }
    func animate(to open: Bool, configuration: OverlayConfiguration, reduceMotion: Bool, velocity: Double = 0) {
        let nextTarget = open ? 1.0 : 0.0
        if link != nil, target == nextTarget, !dragging { return }
        cancel(); dragging = false
        target = nextTarget
        let distance = abs(target - progress)
        guard distance > 0.0001 else { snap(open); return }
        if !active { active = true }
        start = progress; startTime = CACurrentMediaTime()
        let requested = open ? configuration.openingDuration : configuration.closingDuration
        let base = requested.isFinite ? max(0.08, requested) : 0.34
        duration = reduceMotion ? 0.15 : max(0.10, base * (0.45 + 0.55 * distance))
        initialVelocity = reduceMotion ? 0 : velocity * duration / (target - start)
        let proxy = DisplayLinkProxy(); proxy.owner = self
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        // Native display cadence on 60 Hz and ProMotion devices; no polling when idle.
        let maximum = Float(hostView?.window?.windowScene?.screen.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum), maximum: maximum, preferred: maximum)
        self.proxy = proxy; self.link = link
        link.add(to: .main, forMode: .common)
    }
    func tick(_ link: CADisplayLink) {
        guard link === self.link else { return }
        let t = OverlayMotion.clamp((link.targetTimestamp - startTime) / duration)
        if t >= 1 { snap(target == 1); return }
        drag(start + (target - start) * OverlayMotion.settle(t, initialVelocity: initialVelocity))
    }
}

// Resolve the screen of this scene, including external displays. Reading
// the weak reference at settle time does not publish state on every frame.
private struct OverlayScreenReader: UIViewRepresentable {
    let driver: OverlayDriver
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        driver.hostView = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// A full-screen, interruptible navigation overlay. Mount once at the app's root.
/// The content and menu remain mounted; visibility does not recreate their state.
/// Supply your own scrollable menu and both bottom control groups.
@MainActor public struct NavigationOverlay<Content: View, Menu: View, ClosedControls: View, OpenControls: View>: View {
    @Binding private var isPresented: Bool
    private let configuration: OverlayConfiguration
    private let onClosed: () -> Void
    private let content: Content
    private let menu: Menu
    private let closedControls: ClosedControls
    private let openControls: OpenControls
    @StateObject private var driver = OverlayDriver()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var direction
    @AccessibilityFocusState private var menuFocused: Bool
    @State private var dragOrigin: Double? = nil
    @State private var rejected = false
    @GestureState private var gestureActive = false
    private let dragThreshold: CGFloat = 12

    public init(isPresented: Binding<Bool>, configuration: OverlayConfiguration = .reference, onClosed: @escaping () -> Void = {},
                @ViewBuilder content: () -> Content, @ViewBuilder menu: () -> Menu,
                @ViewBuilder closedControls: () -> ClosedControls,
                @ViewBuilder openControls: () -> OpenControls) {
        _isPresented = isPresented; self.configuration = configuration; self.onClosed = onClosed
        self.content = content(); self.menu = menu()
        self.closedControls = closedControls(); self.openControls = openControls()
    }

    public var body: some View {
        GeometryReader { geometry in
            let p = driver.progress
            let f = OverlayMotion.Frame(progress: p)
            let menuPosition = configuration.stableSidebar ? p : f.menuPosition
            let menuOpacity = configuration.stableSidebar ? p : f.menuOpacity
            let sign = direction == .leftToRight ? 1.0 : -1.0
            let motion = !reduceMotion
            let menuWidth = CGFloat(OverlayLayout.menuWidth(availableWidth: Double(geometry.size.width), configuration: configuration))
            let dismissWidth = max(0, geometry.size.width - menuWidth)
            ZStack(alignment: .bottom) {
                // Do not conditionally insert the underlying content.
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blur(radius: motion && !reduceTransparency ? max(0, configuration.backgroundBlur) * f.background : 0)
                    .offset(x: motion ? sign * configuration.backgroundTravel * f.background : 0)
                    .allowsHitTesting(!driver.active)
                    .accessibilityHidden(driver.active)

                backdrop(progress: f.background)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                // Independent trailing hit target; never forward a tap to the underlying page.
                // Placed below the menu and the floating controls so they keep priority.
                if configuration.tapOutsideToDismiss {
                    Button {
                        if driver.dragging { dragOrigin = nil; rejected = true }
                        isPresented = false
                        driver.animate(to: false, configuration: configuration, reduceMotion: reduceMotion)
                    } label: {
                        Rectangle().fill(Color.clear)
                            .contentShape(Rectangle())
                            .frame(width: dismissWidth, height: geometry.size.height)
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .allowsHitTesting(isPresented && driver.active && p > 0.12)
                    .accessibilityHidden(!isPresented)
                    .accessibilityLabel("Close navigation menu")
                    .accessibilityIdentifier("overlayDismissArea")
                }

                // Menu and its scroll state persist across transitions.
                menu
                    .frame(width: menuWidth, height: geometry.size.height, alignment: .topLeading)
                    .background {
                        if configuration.stableSidebar {
                            KelvinDesign.background.ignoresSafeArea(.container, edges: [.vertical, .leading])
                        }
                    }
                    .opacity(menuOpacity)
                    .blur(radius: motion && !reduceTransparency && p > 0 ? max(0, configuration.menuBlur) * (1 - f.menuFocus) : 0)
                    .offset(x: motion ? -sign * max(0, configuration.menuTravel) * (1 - menuPosition) : 0)
                    .allowsHitTesting(isPresented && driver.active && p > 0.74)
                    .accessibilityHidden(!isPresented)
                    .accessibilityFocused($menuFocused)
                    .accessibilityAction(.escape) { isPresented = false }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                closedControls
                    .opacity(f.originalControls)
                    .blur(radius: motion && !reduceTransparency ? 7 * (1 - f.originalControls) : 0)
                    .offset(y: motion ? 6 * (1 - f.originalControls) : 0)
                    .allowsHitTesting(!driver.active)
                    .accessibilityHidden(driver.active)

                // Full-width soft fade, including the physical bottom safe area.
                // Do not clip a second material rectangle to the narrower menu column.
                LinearGradient(colors: [.clear, (scheme == .dark ? Color.black : Color.white).opacity(0.52)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 90)
                    .frame(maxWidth: .infinity)
                    .ignoresSafeArea(.container, edges: .bottom)
                    .opacity(configuration.stableSidebar ? 0 : f.controls)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                openControls
                    .opacity(f.controls)
                    .blur(radius: motion && !reduceTransparency && p > 0 ? 5 * (1 - f.controls) : 0)
                    .offset(y: motion ? 9 * (1 - f.controls) : 0)
                    .allowsHitTesting(isPresented && driver.active && p > 0.74)
                    .accessibilityHidden(!isPresented)
                    .accessibilityAction(.escape) { isPresented = false }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture(width: geometry.size.width, height: geometry.size.height, bottomSafeArea: geometry.safeAreaInsets.bottom, sign: sign), including: .all)
        }
        // Display-link movement has its own timing. Do not strip animations
        // from search, keyboard or navigation transactions while the menu rests.
        .transaction(value: driver.progress) { $0.animation = nil }
        .background { OverlayScreenReader(driver: driver).frame(width: 0, height: 0) }
        .onAppear { driver.snap(isPresented) }
        .onDisappear { driver.snap(isPresented) }
        .onChange(of: isPresented) { _, open in
            if open && !configuration.stableSidebar { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
            if driver.dragging { dragOrigin = nil; rejected = gestureActive }
            driver.animate(to: open, configuration: configuration, reduceMotion: reduceMotion)
            menuFocused = open
        }
        .onChange(of: driver.active) { _, active in if !active && !isPresented { onClosed() } }
        .onChange(of: gestureActive) { _, active in
            if !active, driver.dragging {
                // The system may cancel gestures (e.g. an interruption or competing recognizer).
                dragOrigin = nil; rejected = false
                driver.animate(to: isPresented, configuration: configuration, reduceMotion: reduceMotion)
            }
            if !active { rejected = false }
        }
        .onChange(of: direction) { _, _ in
            dragOrigin = nil; rejected = gestureActive; driver.snap(isPresented)
        }
        .onChange(of: reduceMotion) { _, _ in
            dragOrigin = nil; rejected = gestureActive; driver.snap(isPresented)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { dragOrigin = nil; rejected = gestureActive; driver.snap(isPresented) }
        }
    }

    @ViewBuilder private func backdrop(progress: Double) -> some View {
        if configuration.stableSidebar {
            Color.black.opacity((reduceTransparency ? 0.68 : (scheme == .dark ? 0.48 : 0.20)) * progress)
        } else if reduceTransparency {
            Color(uiColor: .systemBackground).opacity(progress)
        } else {
            let tint = OverlayMotion.clamp(configuration.tintStrength)
            let base = scheme == .dark ? Color.black : Color.white
            let side = scheme == .dark ? Color(white: 0.13) : Color(white: 0.83)
            ZStack {
                base.opacity(0.62 * progress * tint)
                LinearGradient(colors: [side.opacity(0.70), base.opacity(0.47), base.opacity(0.14)],
                               startPoint: .leading, endPoint: .trailing)
                    .opacity(progress * tint)
            }
        }
    }

    private func dragGesture(width: CGFloat, height: CGFloat, bottomSafeArea: CGFloat, sign: Double) -> some Gesture {
        DragGesture(minimumDistance: dragThreshold, coordinateSpace: .local)
            .updating($gestureActive) { _, state, _ in state = true }
            .onChanged { value in
                guard !rejected, scenePhase == .active else { return }
                let x = Double(value.translation.width) * sign
                if dragOrigin == nil {
                    // A drag that started over the native TabView bar or sidebar footer
                    // belongs to that control until lift-off, even if it later leaves it.
                    guard OverlayGesturePolicy.permitsStart(
                        x: Double(value.startLocation.x), y: Double(value.startLocation.y),
                        width: Double(width), height: Double(height), bottomSafeArea: Double(bottomSafeArea),
                        isRightToLeft: direction == .rightToLeft,
                        translationX: Double(value.translation.width), translationY: Double(value.translation.height),
                        active: driver.active, progress: driver.progress, configuration: configuration
                    ) else { rejected = true; return }
                    dragOrigin = OverlayMotion.dragOrigin(progress: driver.progress, initialTranslation: x,
                                                          distance: dragDistance(width), threshold: Double(dragThreshold))
                    driver.beginDrag()
                    if driver.progress == 0 && !configuration.stableSidebar { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                }
                if let origin = dragOrigin {
                    driver.drag(OverlayMotion.dragProgress(origin: origin, translation: x, distance: dragDistance(width)))
                }
            }
            .onEnded { value in
                defer { dragOrigin = nil; rejected = false }
                guard let origin = dragOrigin, driver.dragging else { return }
                let projected = OverlayMotion.dragProgress(origin: origin, translation: Double(value.predictedEndTranslation.width) * sign, distance: dragDistance(width))
                let open = OverlayMotion.destination(progress: driver.progress, predictedProgress: projected, wasOpen: isPresented)
                if configuration.hapticsEnabled, open != isPresented { KelvinHaptics.selection() }
                if open != isPresented { isPresented = open }
                let velocity = Double(value.velocity.width) * sign / dragDistance(width)
                driver.animate(to: open, configuration: configuration, reduceMotion: reduceMotion, velocity: velocity)
            }
    }
    private func dragDistance(_ width: CGFloat) -> Double {
        max(1, min(max(1, configuration.dragDistance), Double(width) * 0.75))
    }
}

/// Reference-style flat rows. No opaque background or trailing chevron.
public enum OverlaySidebarRowStyle: Equatable { case primary, secondary }

public struct OverlaySidebarRow: View {
    let title: String
    let systemImage: String?
    let style: OverlaySidebarRowStyle
    let action: () -> Void
    @ScaledMetric(relativeTo: .title2) private var primarySize = 24.0
    @ScaledMetric(relativeTo: .body) private var secondarySize = 17.0
    public init(_ title: String, systemImage: String? = nil,
                style: OverlaySidebarRowStyle = .secondary, action: @escaping () -> Void) {
        self.title = title; self.systemImage = systemImage; self.style = style; self.action = action
    }
    public var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: style == .primary ? 16 : 10) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: style == .primary ? primarySize : secondarySize, weight: .medium))
                        .frame(minWidth: style == .primary ? 26 : 18)
                        .accessibilityHidden(true)
                }
                Text(LocalizedStringKey(title))
                    .font(.system(size: style == .primary ? primarySize : secondarySize,
                                  weight: style == .primary ? .semibold : .regular))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.primary)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: style == .primary ? 56 : 46, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

public struct OverlaySidebarHeading: View {
    let title: String
    @ScaledMetric(relativeTo: .body) private var size = 17.0
    public init(_ title: String) { self.title = title }
    public var body: some View {
        Text(title).font(.system(size: size, weight: .medium))
            .foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
            .padding(.top, 35).padding(.bottom, 10)
    }
}

/// Optional chrome for the overlay's lower controls. Actual Liquid Glass on iOS 26
/// when compiled with Xcode 26+, native material on earlier OS versions.
public struct OverlayGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduced
    public init() {}
    public func body(content: Content) -> some View {
        if reduced {
            content.background(KelvinDesign.surface, in: Capsule())
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.interactive())
            } else { fallback(content) }
            #else
            fallback(content)
            #endif
        }
    }
    private func fallback(_ content: Content) -> some View {
        content.background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(.primary.opacity(0.10), lineWidth: 0.5) }
    }
}
public extension View {
    func overlayGlassCapsule() -> some View { modifier(OverlayGlassCapsule()) }
}
#endif

// Compatibility for the existing service panel; same motion as the root.
@MainActor struct KelvinDrawerShell<Sidebar: View, Content: View>: View {
    let isOpen: Bool
    let onRequest: @MainActor @Sendable (Bool) -> Void
    let sidebar: Sidebar
    let content: Content
    let gestureEnabled: Bool
    var body: some View {
        var config = OverlayConfiguration.reference
        let _ = config.edgeSwipeEnabled = gestureEnabled
        NavigationOverlay(isPresented: Binding(get: { isOpen }, set: onRequest), configuration: config) {
            content
        } menu: { sidebar } closedControls: { EmptyView() } openControls: { EmptyView() }
    }
}

#if os(iOS)
private struct KelvinPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(KelvinMotion.press(reduceMotion), value: configuration.isPressed)
    }
}

/// Three icons, zero-opacity track, visible moving glass selection. The host owns routing.
/// iOS 26 uses the public Liquid Glass renderer; iOS 17–25 use material + geometry animation.
@MainActor public struct KelvinGlassTabBar: View {
    private let items: [KelvinTabItem]
    private let selection: KelvinTab
    private let onSelect: (KelvinTab) -> Void
    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(items: [KelvinTabItem] = KelvinTabItem.standard, selection: KelvinTab,
                onSelect: @escaping (KelvinTab) -> Void) {
        self.items = KelvinTabItem.canonical(items); self.selection = selection; self.onSelect = onSelect
    }
    public var body: some View {
        chrome
            .frame(maxWidth: CGFloat(KelvinTabBarMetrics.maximumWidth))
            .background {
                // Do not apply opacity to chrome or indicator; only the track.
                Capsule().fill(Color.primary)
                    .opacity(KelvinTabBarMetrics.trackOpacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 20).padding(.bottom, 5)
            .animation(KelvinMotion.selection(reduceMotion), value: selection)
            .accessibilityIdentifier("kelvinTabBar")
    }
    @ViewBuilder private var chrome: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            GlassEffectContainer(spacing: CGFloat(KelvinTabBarMetrics.maximumWidth)) { nativeRow }
        } else { fallbackRow }
        #else
        fallbackRow
        #endif
    }
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var nativeRow: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                tabButton(item) {
                    if selection == item.id {
                        Color.clear
                            .glassEffect(.regular.tint(Color.primary.opacity(0.08)).interactive(), in: Capsule())
                            .glassEffectID("kelvin.active.tab", in: indicator)
                            .glassEffectTransition(.matchedGeometry)
                    }
                }
            }
        }
    }
    #endif
    private var fallbackRow: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                tabButton(item) {
                    if selection == item.id {
                        Capsule().fill(Color.primary.opacity(reduceTransparency ? 0.16 : 0.10))
                            .background {
                                if !reduceTransparency { Capsule().fill(.regularMaterial) }
                            }
                            .matchedGeometryEffect(id: "kelvin.active.tab", in: indicator)
                    }
                }
            }
        }
    }
    private func tabButton<Indicator: View>(_ item: KelvinTabItem,
                                             @ViewBuilder background: () -> Indicator) -> some View {
        let selected = selection == item.id
        return Button {
            if !selected { KelvinHaptics.selection(); onSelect(item.id) }
        } label: {
            Image(systemName: selected ? item.selectedSymbol : item.symbol)
                .font(.system(size: 22, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .frame(maxWidth: .infinity).frame(height: CGFloat(KelvinTabBarMetrics.indicatorHeight))
                .background { background().padding(.horizontal, CGFloat(KelvinTabBarMetrics.indicatorInset)) }
                .frame(minHeight: CGFloat(KelvinTabBarMetrics.hitHeight))
                .contentShape(Rectangle())
        }
        .buttonStyle(KelvinPressStyle())
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("kelvinTab.\(item.id.rawValue)")
    }
}

#endif
