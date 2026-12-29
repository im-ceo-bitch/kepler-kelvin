import SwiftUI
import UIKit

import NativeComposerKit

/// The app and the composer read one timing table. System presentations, text
/// input and interactive scrolling retain UIKit's interruptible timing.
enum KelvinMotion {
    static func press(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.press.animation(reduced: reduced)
    }
    static func selection(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.selection.animation(reduced: reduced)
    }
    static func presentation(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.presentation.animation(reduced: reduced)
    }
    static func dismissal(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.dismissal.animation(reduced: reduced)
    }
    static func feedback(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.feedback.animation(reduced: reduced)
    }
    static func scroll(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.scroll.animation(reduced: reduced)
    }
    static func disclosure(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.disclosure.animation(reduced: reduced)
    }
    static func content(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.content.animation(reduced: reduced)
    }
    static func search(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.search.animation(reduced: reduced)
    }
    static func status(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.status.animation(reduced: reduced)
    }
    static func resize(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.resize.animation(reduced: reduced)
    }
    static func insertion(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.insertion.animation(reduced: reduced)
    }
    static func removal(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.removal.animation(reduced: reduced)
    }
    static func success(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.success.animation(reduced: reduced)
    }
    static func error(_ reduced: Bool) -> Animation? {
        KelvinInteractionMotion.error.animation(reduced: reduced)
    }

    // Only public chrome can linger during removal. Never retain a rendered secret.
    static func indicator(_ reduced: Bool) -> AnyTransition {
        reduced ? .identity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 4)), removal: .opacity)
    }

    static func conceal(_ update: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, update)
    }
}

// MARK: - Portable interaction policies
/// One monotonic clock across both the keyboard dock and the app. Throttling
/// here cannot suppress taps, state changes, system navigation or persistence.
struct KelvinFeedbackGate {
    enum Signal: Equatable { case selection, impact, success, error }
    private var previous: (at: TimeInterval, signal: Signal)?

    mutating func accept(_ signal: Signal, at now: TimeInterval, active: Bool) -> Bool {
        guard active, now.isFinite, now >= 0 else { return false }
        if let previous {
            let interval = now - previous.at
            guard interval >= 0.075 else { return false }
            // Rapid results on the same control should not produce a buzz.
            if signal == previous.signal && (signal == .success || signal == .error) && interval < 0.40 { return false }
        }
        previous = (now, signal)
        return true
    }
}

/// Only routing metadata is captured. A ticket cannot survive a lock, a
/// workspace switch, a different destination or a second dismissal.
struct KelvinFocusReturn {
    enum Surface: Equatable { case drawer, activity, draft, connection, search, documents, secret, consent }
    private var ticket: (surface: Surface, workspace: UUID, epoch: UUID)?
    mutating func capture(_ surface: Surface, focused: Bool, workspace: UUID?, epoch: UUID) {
        ticket = nil
        guard focused, let workspace else { return }
        ticket = (surface, workspace, epoch)
    }
    mutating func transfer(_ source: Surface, to next: Surface) {
        guard ticket?.surface == source else { return }
        ticket?.surface = next
    }
    mutating func cancel() { ticket = nil }
    mutating func consume(_ surface: Surface, workspace: UUID?, epoch: UUID, permitted: Bool) -> Bool {
        guard let pending = ticket, pending.surface == surface else { return false }
        ticket = nil
        return permitted && pending.workspace == workspace && pending.epoch == epoch
    }
}

// MARK: - Device feedback
@MainActor enum KelvinHaptics {
    private static let picker = UISelectionFeedbackGenerator()
    private static let impact = UIImpactFeedbackGenerator(style: .soft)
    private static let notification = UINotificationFeedbackGenerator()
    private static var gate = KelvinFeedbackGate()
    private static func accept(_ signal: KelvinFeedbackGate.Signal) -> Bool {
        gate.accept(signal, at: ProcessInfo.processInfo.systemUptime,
                    active: UIApplication.shared.applicationState == .active)
    }
    static func selection() { if accept(.selection) { picker.selectionChanged() } }
    static func soft() { if accept(.impact) { impact.impactOccurred(intensity: 0.45) } }
    static func success() { if accept(.success) { notification.notificationOccurred(.success) } }
    static func error() { if accept(.error) { notification.notificationOccurred(.error) } }
}

// Design-only primitives. No provider, credential or persistence access.
enum KelvinDesign {
    static let pageInset: CGFloat = 20
    static let radius: CGFloat = 28
    static let smallRadius: CGFloat = 18
    static let target: CGFloat = 44
    enum Layout {
        static let gutter: CGFloat = 16
        static let rowGap: CGFloat = 12
        static let rowHeight: CGFloat = 52
        static let sectionGap: CGFloat = 24
        static let symbolColumn: CGFloat = 32
        static let inputHeight: CGFloat = 46
        static let readableWidth: CGFloat = 480
        static let rowInsets = EdgeInsets(top: 0, leading: gutter, bottom: 0, trailing: gutter)
    }
    enum TypeScale {
        static let section = Font.headline
        static let row = Font.body
        static let detail = Font.subheadline
        static let action = Font.body.weight(.semibold)
        static let symbol = Font.title3.weight(.medium)
    }
    static let foreground = adaptive(0x111111, 0xF5F5F5)
    static let surface = adaptive(0xF5F5F7, 0x232323)
    static let background = adaptive(0xFFFFFF, 0x101010)
    static let line = Color(uiColor: UIColor { traits in
        let base: UIColor = traits.userInterfaceStyle == .dark ? .white : .black
        return base.withAlphaComponent(traits.accessibilityContrast == .high ? 0.42 : 0.10)
    })
    static let secondaryLabel = Color(uiColor: UIColor { traits in
        let label: UIColor = traits.accessibilityContrast == .high ? .label : .secondaryLabel
        return label.resolvedColor(with: traits)
    })
    static let cardSurface = surface
    static let dashboardBackground = background
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
    // Persist the original names. The swatch and opaque controls use the user's
    // selected colour. Links, tabs and glyphs use a legible shade of the same hue
    // on the light/dark grouped surfaces. No data migration or colour remapping.
    static let defaultAccent = "Amethyst"
    private static let palette: [(name: String, fill: UInt32, light: UInt32, dark: UInt32)] = [
        ("Amethyst", 0x7948C5, 0x7948C5, 0xB99AE8),
        ("Blue",     0x3067EF, 0x2F64E8, 0x6890F3),
        ("Cyan",     0x00B2FD, 0x0075A7, 0x00B2FD),
        ("Green",    0x03BB9D, 0x027D69, 0x03BB9D),
        ("Lime",     0xB8D811, 0x637509, 0xB8D811),
        ("Yellow",   0xFFCB3C, 0x856A1F, 0xFFCB3C),
        ("Orange",   0xFF7F67, 0xAB5545, 0xFF7F67),
        ("Pink",     0xFF49AE, 0xBF3782, 0xFF49AE),
        ("Magenta",  0xDE69DA, 0xA24D9F, 0xDE69DA),
        ("Purple",   0xA15DFF, 0x874ED6, 0xAF75FF),
        ("Red",      0xD71920, 0xD71920, 0xE66E73),
        ("Black",    0x0D0D0D, 0x111111, 0xF5F5F5)
    ]
    static let accents: [(String, UInt32)] = palette.map { ($0.name, $0.fill) }
    static func accent(_ name: String) -> Color {
        guard let swatch = palette.first(where: { $0.name == name }) else { return foreground }
        return adaptive(swatch.light, swatch.dark)
    }
    static func accentFill(_ name: String) -> Color {
        guard name != "Black", let rgb = palette.first(where: { $0.name == name })?.fill else { return foreground }
        return adaptive(rgb, rgb)
    }
    static func accentLabel(_ name: String) -> Color {
        guard name != "Black", let rgb = palette.first(where: { $0.name == name })?.fill else { return background }
        let channels = [Double((rgb >> 16) & 255), Double((rgb >> 8) & 255), Double(rgb & 255)].map { v -> Double in
            let c = v / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
        return luminance > 0.179 ? .black : .white
    }
}

struct KelvinMenuActionKey: EnvironmentKey { static let defaultValue: () -> Void = {} }
extension EnvironmentValues {
    var kelvinOpenMenu: () -> Void {
        get { self[KelvinMenuActionKey.self] }
        set { self[KelvinMenuActionKey.self] = newValue }
    }
}
struct KelvinCapsuleAction: ButtonStyle {
    @AppStorage("kelvin.ui.accent") private var accent = KelvinDesign.defaultAccent
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    func makeBody(configuration: Configuration) -> some View {
        // A multi-line label needs nearly the entire width at accessibility sizes.
        let shape = RoundedRectangle(cornerRadius: typeSize.isAccessibilitySize ? KelvinDesign.smallRadius : KelvinDesign.Layout.rowHeight / 2, style: .continuous)
        return configuration.label.font(KelvinDesign.TypeScale.action).multilineTextAlignment(.center)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, KelvinDesign.pageInset)
            .padding(.vertical, KelvinDesign.Layout.rowGap)
            .frame(minHeight: KelvinDesign.Layout.rowHeight)
            .foregroundStyle(enabled ? KelvinDesign.accentLabel(accent) : KelvinDesign.secondaryLabel)
            .background(enabled ? KelvinDesign.accentFill(accent) : Color(uiColor: .tertiarySystemFill), in: shape)
            .contentShape(shape)
            .opacity(configuration.isPressed && enabled ? 0.82 : 1)
            .animation(configuration.isPressed ? nil : KelvinMotion.press(reduced), value: configuration.isPressed)
    }
}
struct KelvinWalletCardSurface: ViewModifier {
    var radius: CGFloat = KelvinDesign.radius
    func body(content: Content) -> some View {
        content.background(KelvinDesign.surface, in: ConcentricRectangle(corners: .concentric(minimum: .fixed(radius)), isUniform: true))
            .containerShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct KelvinWordmark: View {
    var width: CGFloat = 108
    var body: some View {
        Image("KelvinWordmark").resizable().scaledToFit().frame(width: width)
            .accessibilityLabel("Kelvin")
    }
}

struct KelvinLockMark: View {
    var size: CGFloat = 84
    var body: some View {
        Image("KelvinLockMark")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct KelvinBrandWordmark: View {
    var width: CGFloat = 210
    var matchesAppearance = false
    @Environment(\.colorScheme) private var appearance
    var body: some View {
        Image("KelvinWordmark")
            .resizable()
            .environment(\.colorScheme, matchesAppearance ? appearance : .dark)
            .scaledToFit()
            .frame(width: width)
            .accessibilityLabel("Kelvin")
    }
}

struct KelvinPrivacyShield: View {
    var compact = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: compact ? 16 : 22) {
                KelvinLockMark(size: compact ? 68 : 92)
                KelvinBrandWordmark(width: compact ? 184 : 240)
            }
            .padding(.horizontal, 24)
            .padding(.top, compact ? 6 : 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Kelvin")
    }
}

struct KelvinEdgeBleedOverlay: View {
    enum Edge {
        case top
        case bottom
    }
    let edge: Edge
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        Group {
            if reduceTransparency {
                LinearGradient(
                    colors: edge == .top ? [KelvinDesign.background.opacity(0.94), KelvinDesign.background.opacity(0.66), .clear] : [.clear, KelvinDesign.background.opacity(0.68), KelvinDesign.background.opacity(0.96)],
                    startPoint: edge == .top ? .top : .top,
                    endPoint: edge == .top ? .bottom : .bottom
                )
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .mask(
                        LinearGradient(
                            colors: edge == .top ? [.black, .black.opacity(0.74), .clear] : [.clear, .black.opacity(0.72), .black],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
        }
        .frame(height: edge == .top ? 96 : 120)
        .ignoresSafeArea(.container, edges: edge == .top ? .top : .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct KelvinIconButton: View {
    let symbol: String
    let label: String
    var prominent = false
    var haptics = true
    var neutral = false
    @AppStorage("kelvin.ui.accent") private var accent = KelvinDesign.defaultAccent
    let action: () -> Void
    var body: some View {
        Button { if haptics { KelvinHaptics.soft() }; action() } label: {
            Image(systemName: symbol).font(KelvinDesign.TypeScale.symbol)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: KelvinDesign.target, height: KelvinDesign.target)
                .foregroundStyle(prominent ? KelvinDesign.accentLabel(accent) : (neutral ? Color.primary : KelvinDesign.accent(accent)))
                .modifier(KelvinCircleGlass(prominent: prominent, accent: KelvinDesign.accentFill(accent)))
                .contentShape(Circle())
        }.buttonStyle(KelvinPressStyle()).accessibilityLabel(LocalizedStringKey(label))
    }
}

struct KelvinPrimaryButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text(LocalizedStringKey(title)) }
            .buttonStyle(KelvinCapsuleAction())
    }
}

/// A single inline message, suitable for a list section or a full-width placeholder.
/// Loading and recovery are mutually exclusive. This view never owns the request.
struct KelvinStatePanel: View {
    let title: String
    var symbol: String? = nil
    var detail: String? = nil
    var loading = false
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: KelvinDesign.Layout.rowGap) {
            if loading {
                ProgressView().frame(minHeight: 28).accessibilityHidden(true)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.title.weight(.medium))
                    .foregroundStyle(KelvinDesign.secondaryLabel)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 5) {
                Text(LocalizedStringKey(title)).font(KelvinDesign.TypeScale.section)
                    .accessibilityAddTraits(.isHeader)
                if let detail, !detail.isEmpty {
                    Text(LocalizedStringKey(detail)).font(KelvinDesign.TypeScale.detail)
                        .foregroundStyle(KelvinDesign.secondaryLabel)
                }
            }
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            if !loading, let actionTitle, let action {
                Button(action: action) {
                    Text(LocalizedStringKey(actionTitle)).font(KelvinDesign.TypeScale.action)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, KelvinDesign.Layout.gutter)
                        .frame(minWidth: KelvinDesign.target, minHeight: KelvinDesign.target)
                        .contentShape(Rectangle())
                }.buttonStyle(.borderless)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: KelvinDesign.Layout.readableWidth)
        .padding(.horizontal, KelvinDesign.Layout.gutter)
        .padding(.vertical, KelvinDesign.Layout.sectionGap)
        .frame(maxWidth: .infinity)
    }
}

private struct KelvinGlassControl: ViewModifier {
    let prominent: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduced, contrast != .increased {
            if prominent { content.buttonStyle(.glassProminent) } else { content.buttonStyle(.glass) }
        } else {
            if prominent { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) }
        }
    }
}

extension View {
    func kelvinGlass(prominent: Bool = false) -> some View {
        modifier(KelvinGlassControl(prominent: prominent))
    }
    func kelvinCard() -> some View {
        self.padding(18).frame(maxWidth: .infinity, alignment: .leading).modifier(KelvinWalletCardSurface())
    }
}
private struct KelvinRegionalLocaleKey: EnvironmentKey { static let defaultValue = Locale.current }
extension EnvironmentValues {
    var kelvinRegionalLocale: Locale {
        get { self[KelvinRegionalLocaleKey.self] }
        set { self[KelvinRegionalLocaleKey.self] = newValue }
    }
}
struct KelvinLocalizedDate: View {
    let date: Date
    @Environment(\.kelvinRegionalLocale) private var regionalLocale
    var body: some View { Text(verbatim: KelvinLanguage.displayDate(date, locale: regionalLocale)) }
}
struct KelvinLocalizedNumber: View {
    let number: Int
    @Environment(\.kelvinRegionalLocale) private var regionalLocale
    var body: some View { Text(verbatim: KelvinLanguage.displayNumber(number, locale: regionalLocale)) }
}
struct KelvinLocalizedByteCount: View {
    let bytes: Int64
    @Environment(\.kelvinRegionalLocale) private var regionalLocale
    var body: some View { Text(verbatim: bytes.formatted(.byteCount(style: .file).locale(regionalLocale))) }
}
struct KelvinPageTitle: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedStringKey(title)).font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if !subtitle.isEmpty {
                Text(LocalizedStringKey(subtitle)).font(KelvinDesign.TypeScale.detail)
                    .foregroundStyle(KelvinDesign.secondaryLabel)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
}
struct KelvinRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { HStack(spacing: 13) {
            Image(systemName: symbol).font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 42, height: 42).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) { Text(LocalizedStringKey(title)).font(.body.weight(.medium)); Text(LocalizedStringKey(subtitle)).font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 6); Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
        }.frame(minHeight: 56).contentShape(Rectangle()) }.buttonStyle(KelvinPressStyle(scales: false))
    }
}



// Shared navigation and selection components for Kelvin's native screens.
// Navigation icons are neutral. Status, warning and destructive roles stay on their own controls.
struct KelvinSettingsIcon: View {
    let symbol: String
    let size: CGFloat
    @ScaledMetric(relativeTo: .body) private var preferredGlyph: CGFloat = 17
    // Accept the legacy colour argument so existing settings destinations remain source-compatible.
    init(symbol: String, color _: Color, size: CGFloat = KelvinDesign.Layout.symbolColumn) {
        self.symbol = symbol
        self.size = size
    }
    var body: some View {
        let pointSize = min(size * 0.78, preferredGlyph * size / KelvinDesign.Layout.symbolColumn)
        Image(systemName: symbol).font(.system(size: pointSize, weight: .medium))
            .symbolRenderingMode(.monochrome).foregroundStyle(KelvinDesign.foreground)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
struct KelvinSettingsRow: View {
    let title: String
    let symbol: String
    var value: String? = nil
    var color: Color = .gray
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var body: some View {
        HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: KelvinDesign.Layout.rowGap) {
            KelvinSettingsIcon(symbol: symbol, color: color)
            if let value, !value.isEmpty {
                if dynamicTypeSize.isAccessibilitySize {
                    stacked(value)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Text(LocalizedStringKey(title)).font(KelvinDesign.TypeScale.row).fixedSize()
                            Spacer(minLength: 6)
                            Text(verbatim: value).font(KelvinDesign.TypeScale.detail)
                                .foregroundStyle(KelvinDesign.secondaryLabel).fixedSize()
                        }
                        stacked(value)
                    }
                }
            } else {
                Text(LocalizedStringKey(title)).font(KelvinDesign.TypeScale.row)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
            }
        }.padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 12 : 8)
            .frame(minHeight: KelvinDesign.Layout.rowHeight)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .listRowInsets(KelvinDesign.Layout.rowInsets)
            .alignmentGuide(.listRowSeparatorLeading) { _ in KelvinDesign.Layout.symbolColumn + KelvinDesign.Layout.rowGap }
    }
    private func stacked(_ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey(title)).font(KelvinDesign.TypeScale.row)
            Text(verbatim: value).font(KelvinDesign.TypeScale.detail).foregroundStyle(KelvinDesign.secondaryLabel)
        }.lineLimit(nil).multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct KelvinSettingsGroup<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { Section { content } }
}
struct KelvinSettingsHeader: View {
    let symbol: String
    let color: Color
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 8) {
            KelvinSettingsIcon(symbol: symbol, color: color, size: 44)
            Text(LocalizedStringKey(title)).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if !detail.isEmpty {
                Text(LocalizedStringKey(detail)).font(KelvinDesign.TypeScale.detail)
                    .foregroundStyle(KelvinDesign.secondaryLabel)
            }
        }.multilineTextAlignment(.center).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: KelvinDesign.Layout.readableWidth)
            .frame(maxWidth: .infinity).padding(.vertical, KelvinDesign.Layout.rowGap)
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}
struct KelvinSettingsToggle: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: $isOn) {
            Text(LocalizedStringKey(title)).font(KelvinDesign.TypeScale.row)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 8).frame(minHeight: KelvinDesign.Layout.rowHeight)
            .listRowInsets(KelvinDesign.Layout.rowInsets)
    }
}
extension View {
    func kelvinSettingsList() -> some View {
        self.listStyle(.insetGrouped).listSectionSpacing(KelvinDesign.Layout.sectionGap)
            .environment(\.defaultMinListRowHeight, KelvinDesign.Layout.rowHeight)
    }
    func kelvinSettingsPage(_ title: String) -> some View {
        self.navigationTitle(LocalizedStringKey(title)).navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
    }
}

struct KelvinChoiceField<Value: Hashable>: View {
    let title: String
    let symbol: String
    @Binding var selection: Value
    let options: [(Value, String)]
    @State private var presented = false
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicType
    var body: some View {
        Button { presented = true } label: {
            HStack {
                KelvinSettingsRow(title: title, symbol: symbol, value: options.first(where: { $0.0 == selection }).map { KelvinLanguage.text($0.1, locale: locale) })
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }.buttonStyle(KelvinPressStyle(scales: false))
        .sheet(isPresented: $presented) {
            NavigationStack {
                List {
                    ForEach(options, id: \.0) { option in
                        Button {
                            if selection != option.0 { KelvinHaptics.selection(); selection = option.0 }
                            presented = false
                        } label: {
                            HStack {
                                Text(LocalizedStringKey(option.1)).foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                if selection == option.0 {
                                    Image(systemName: "checkmark").font(KelvinDesign.TypeScale.action)
                                        .foregroundStyle(Color.accentColor).accessibilityHidden(true)
                                }
                            }.frame(minHeight: KelvinDesign.target).contentShape(Rectangle())
                        }.buttonStyle(KelvinPressStyle(scales: false)).accessibilityAddTraits(selection == option.0 ? .isSelected : [])
                    }
                }.listStyle(.insetGrouped).navigationTitle(LocalizedStringKey(title)).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { presented = false } } }
            }.presentationDetents(dynamicType.isAccessibilitySize || options.count > 5 ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

struct KelvinAccentField: View {
    @Binding var selection: String
    @State private var presented = false
    @Environment(\.dynamicTypeSize) private var dynamicType
    @ScaledMetric(relativeTo: .caption) private var swatchWidth: CGFloat = 82
    var body: some View {
        Button { presented = true } label: {
            HStack {
                KelvinSettingsRow(title: "Accent color", symbol: "paintpalette")
                Circle().fill(KelvinDesign.accentFill(selection)).frame(width: 24, height: 24)
                    .overlay { Circle().strokeBorder(KelvinDesign.line, lineWidth: 1) }
                    .accessibilityHidden(true)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }.buttonStyle(KelvinPressStyle(scales: false)).accessibilityValue(Text(LocalizedStringKey(selection)))
        .sheet(isPresented: $presented) {
            NavigationStack {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: min(200, swatchWidth)), spacing: 16)], spacing: 20) {
                        ForEach(KelvinDesign.accents, id: \.0) { item in
                            Button {
                                guard selection != item.0 else { return }
                                KelvinHaptics.selection()
                                selection = item.0
                            } label: {
                                VStack(spacing: 8) {
                                    Circle().fill(KelvinDesign.accentFill(item.0)).frame(width: 48, height: 48)
                                        .overlay { Circle().strokeBorder(KelvinDesign.line, lineWidth: 1) }
                                        .overlay { if selection == item.0 { Image(systemName: "checkmark").font(.headline).dynamicTypeSize(...DynamicTypeSize.xxxLarge).foregroundStyle(KelvinDesign.accentLabel(item.0)) } }
                                        .accessibilityHidden(true)
                                    Text(LocalizedStringKey(item.0)).font(.caption).foregroundStyle(.primary)
                                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                                }.frame(maxWidth: .infinity, minHeight: 76).contentShape(Rectangle())
                            }.buttonStyle(KelvinPressStyle(scales: false)).accessibilityAddTraits(selection == item.0 ? .isSelected : [])
                        }
                    }.padding(20)
                }.navigationTitle("Accent color").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { presented = false } } }
            }.presentationDetents(dynamicType.isAccessibilitySize ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

struct KelvinChatHeader: View {
    let title: String
    let connected: Bool
    var modelName: String? = nil
    let action: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    private var status: String {
        let connection = KelvinLanguage.text(connected ? "Connected" : "Not connected", locale: locale)
        return connection + ", " + (modelName ?? "ChatGPT")
    }
    var body: some View {
        Button(action: action) {
            // At large sizes, keep one readable line in the system toolbar.
            // The full connection state stays available to VoiceOver and on tap.
            Group {
                if typeSize >= .xxLarge || verticalSize == .compact {
                    HStack(spacing: 6) {
                        if !connected { connectionWarning }
                        Text(LocalizedStringKey(title)).font(KelvinDesign.TypeScale.section)
                        chevron
                    }
                } else {
                    VStack(spacing: 1) {
                        Text(LocalizedStringKey(title)).font(KelvinDesign.TypeScale.section)
                        HStack(spacing: 4) {
                            if !connected { connectionWarning }
                            Text(verbatim: modelName ?? "ChatGPT").font(.caption)
                                .foregroundStyle(KelvinDesign.secondaryLabel)
                            chevron
                        }
                    }
                }
            }.foregroundStyle(.primary).lineLimit(1)
                .frame(minWidth: KelvinDesign.target, minHeight: KelvinDesign.target).contentShape(Rectangle())
        }.buttonStyle(KelvinPressStyle(scales: false)).accessibilityLabel(Text("ChatGPT connection and model"))
            .accessibilityValue(Text(verbatim: status))
    }
    private var connectionWarning: some View {
        Image(systemName: "exclamationmark.circle")
            .font(.caption.weight(.semibold))
            .foregroundStyle(KelvinDesign.secondaryLabel).accessibilityHidden(true)
    }
    private var chevron: some View {
        Image(systemName: "chevron.down")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(KelvinDesign.secondaryLabel).accessibilityHidden(true)
    }
}

enum KelvinVaultCategory: String, CaseIterable, Hashable {
    case passwords, accessKeys, documents, notes
    var title: String {
        switch self { case .passwords: return "Passwords"; case .accessKeys: return "API keys"; case .documents: return "Documents"; case .notes: return "Secure notes" }
    }
    var color: Color { KelvinDesign.foreground }
    var symbol: String {
        switch self { case .passwords: return "lock"; case .accessKeys: return "key"; case .documents: return "doc.text"; case .notes: return "note.text" }
    }
}

struct KelvinVaultCategoryTile: View {
    let category: KelvinVaultCategory
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: KelvinDesign.Layout.rowGap) {
                Image(systemName: category.symbol).font(KelvinDesign.TypeScale.symbol).foregroundStyle(category.color)
                    .accessibilityHidden(true)
                Text(LocalizedStringKey(category.title)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
                .padding(.horizontal, KelvinDesign.Layout.gutter).padding(.vertical, KelvinDesign.Layout.rowGap)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.smallRadius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: KelvinDesign.smallRadius))
        }.buttonStyle(KelvinPressStyle(scales: false))
    }
}


private struct KelvinCircleGlass: ViewModifier {
    var prominent: Bool
    var accent: Color
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduced, contrast != .increased {
            content.glassEffect(.regular.tint(prominent ? accent : nil).interactive(), in: Circle())
        } else {
            content.background(prominent ? accent : KelvinDesign.surface, in: Circle())
                .overlay { Circle().strokeBorder(KelvinDesign.line, lineWidth: 1).allowsHitTesting(false) }
        }
    }
}

// Native UITextField clear control and keyboard behavior, with Apple's public glass material.
struct KelvinGlassSearch: View {
    let prompt: String
    @Binding var text: String
    var autoFocus = false
    var onBeginEditing: () -> Void = {}
    var onSubmit: () -> Void = {}
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.body.weight(.medium)).foregroundStyle(KelvinDesign.secondaryLabel)
                .accessibilityHidden(true)
            KelvinNativeSearchText(prompt: prompt, text: $text, autoFocus: autoFocus,
                                   onBeginEditing: onBeginEditing, onSubmit: onSubmit)
                .frame(minHeight: KelvinDesign.target)
        }.padding(.horizontal, 14).padding(.vertical, 1)
            .frame(minHeight: KelvinDesign.Layout.inputHeight)
            .overlayGlassCapsule()
            .overlay {
                if contrast == .increased {
                    Capsule().strokeBorder(KelvinDesign.line, lineWidth: 1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}
private struct KelvinNativeSearchText: UIViewRepresentable {
    let prompt: String
    @Binding var text: String
    let autoFocus: Bool
    let onBeginEditing: () -> Void
    let onSubmit: () -> Void
    @Environment(\.isEnabled) private var enabled
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextField {
        let field = SearchTextField()
        field.autoFocus = autoFocus
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .search
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.accessibilityTraits.insert(.searchField)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if field.placeholder != prompt { field.placeholder = prompt; field.accessibilityLabel = prompt }
        if let search = field as? SearchTextField { search.setFocusRequest(enabled && autoFocus) }
        if field.isEnabled != enabled { field.isEnabled = enabled }
        if !enabled, field.isFirstResponder { field.resignFirstResponder() }
        // Never replace marked IME text during unrelated parent updates.
        if field.text != text, field.markedTextRange == nil || !enabled || !field.isFirstResponder {
            field.text = text
        }
    }
    static func dismantleUIView(_ field: UITextField, coordinator: Coordinator) {
        field.delegate = nil
        (field as? SearchTextField)?.setFocusRequest(false)
        field.removeTarget(coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.resignFirstResponder()
        field.text = nil
    }
    final class SearchTextField: UITextField {
        var autoFocus = false
        private var didFocus = false
        private var requestID = UUID()
        func setFocusRequest(_ requested: Bool) {
            guard autoFocus != requested else { return }
            autoFocus = requested
            requestID = UUID()
            didFocus = false
            if requested { focusIfNeeded() }
            else if isFirstResponder { resignFirstResponder() }
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { requestID = UUID(); didFocus = false; return }
            focusIfNeeded()
        }
        private func focusIfNeeded() {
            guard autoFocus, !didFocus, window != nil else { return }
            didFocus = true
            guard !isFirstResponder else { return }
            let token = requestID
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.requestID, self.autoFocus,
                      let window = self.window, window.isKeyWindow, self.isEnabled,
                      UIApplication.shared.applicationState == .active else { return }
                self.becomeFirstResponder()
            }
        }
    }
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: KelvinNativeSearchText
        init(_ parent: KelvinNativeSearchText) { self.parent = parent }
        func textFieldDidBeginEditing(_ textField: UITextField) { parent.onBeginEditing() }
        @objc func changed(_ field: UITextField) {
            if field.markedTextRange == nil, parent.text != field.text { parent.text = field.text ?? "" }
        }
        func textFieldShouldClear(_ textField: UITextField) -> Bool { parent.text = ""; return true }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            guard textField.markedTextRange == nil else { return false }
            changed(textField)
            parent.onSubmit()
            textField.resignFirstResponder()
            return true
        }
    }
}
