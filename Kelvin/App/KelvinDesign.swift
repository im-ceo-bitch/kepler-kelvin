import SwiftUI
import UIKit

/// Only animate the state change that provides feedback. Native navigation,
/// interactive keyboard dismissal and direct drags keep their system timing.
enum KelvinMotion {
    static func press(_ reduced: Bool) -> Animation? {
        reduced ? nil : .spring(response: 0.22, dampingFraction: 0.90, blendDuration: 0.06)
    }
    static func selection(_ reduced: Bool) -> Animation? {
        reduced ? nil : .spring(response: 0.30, dampingFraction: 0.87, blendDuration: 0.08)
    }
    static func presentation(_ reduced: Bool) -> Animation? {
        reduced ? nil : .spring(response: 0.38, dampingFraction: 0.90, blendDuration: 0.10)
    }
    static func dismissal(_ reduced: Bool) -> Animation? {
        reduced ? nil : .easeInOut(duration: 0.22)
    }
    static func feedback(_ reduced: Bool) -> Animation? {
        reduced ? nil : .easeOut(duration: 0.15)
    }
    static func scroll(_ reduced: Bool) -> Animation? {
        reduced ? nil : .easeOut(duration: 0.22)
    }
}

/// A rapid series of events may change state on every tap. Only tactile
/// feedback is coalesced, never the user's action.
@MainActor enum KelvinHaptics {
    private static let picker = UISelectionFeedbackGenerator()
    private static let impact = UIImpactFeedbackGenerator(style: .soft)
    private static let notification = UINotificationFeedbackGenerator()
    private static var lastFeedback = -Double.infinity

    private static func accept() -> Bool {
        guard UIApplication.shared.applicationState == .active else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFeedback >= 0.075 else { return false }
        lastFeedback = now
        return true
    }
    static func selection() { if accept() { picker.selectionChanged() } }
    static func soft() { if accept() { impact.impactOccurred(intensity: 0.45) } }
    static func success() { if accept() { notification.notificationOccurred(.success) } }
}

// Design-only primitives. No provider, credential or persistence access.
enum KelvinDesign {
    static let pageInset: CGFloat = 20
    static let radius: CGFloat = 28
    static let smallRadius: CGFloat = 18
    static let target: CGFloat = 44
    static let foreground = adaptive(0x111111, 0xF5F5F5)
    static let surface = adaptive(0xF5F5F7, 0x232323)
    static let background = adaptive(0xFFFFFF, 0x101010)
    static let line = adaptive(0x000000, 0xFFFFFF).opacity(0.10)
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
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity).padding(.horizontal, 20).padding(.vertical, 8).frame(minHeight: 52)
            .foregroundStyle(KelvinDesign.accentLabel(accent)).background(KelvinDesign.accentFill(accent), in: Capsule())
            .contentShape(Capsule()).opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
            .animation(KelvinMotion.press(reduced), value: configuration.isPressed)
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
    var body: some View {
        Image("KelvinWordmark")
            .resizable()
            .environment(\.colorScheme, .dark)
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
            Image(systemName: symbol).font(.system(size: 22, weight: .medium))
                .frame(width: KelvinDesign.target, height: KelvinDesign.target)
                .foregroundStyle(prominent ? KelvinDesign.accentLabel(accent) : (neutral ? Color.primary : KelvinDesign.accent(accent)))
                .modifier(KelvinCircleGlass(prominent: prominent, accent: KelvinDesign.accentFill(accent)))
                .contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(LocalizedStringKey(label))
    }
}

struct KelvinPrimaryButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text(LocalizedStringKey(title)).font(.headline).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 36) }.buttonStyle(KelvinCapsuleAction())
    }
}

extension View {
    @ViewBuilder func kelvinGlass(prominent: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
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
    @Environment(\.locale) private var locale
    let title: String
    let subtitle: String
    var body: some View { VStack(alignment: .leading, spacing: 6) { Text(LocalizedStringKey(title)).font(.system(.largeTitle, design: .default, weight: .semibold)).tracking(["ar", "ja", "ko", "hi"].contains(KelvinLanguage.descriptor(locale.identifier).id) ? 0 : -1.5).fixedSize(horizontal: false, vertical: true); Text(LocalizedStringKey(subtitle)).font(.subheadline).foregroundStyle(.secondary) }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader) }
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
        }.frame(minHeight: 56).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
}



// Shared navigation and selection components for Kelvin's native screens.
// Navigation icons are neutral. Status, warning and destructive roles stay on their own controls.
struct KelvinSettingsIcon: View {
    let symbol: String
    let size: CGFloat
    // Accept the legacy colour argument so existing settings destinations remain source-compatible.
    init(symbol: String, color _: Color, size: CGFloat = 30) {
        self.symbol = symbol
        self.size = size
    }
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.60, weight: .medium))
            .symbolRenderingMode(.monochrome).foregroundStyle(KelvinDesign.foreground)
            .frame(width: size, height: size)
            .background(KelvinDesign.foreground.opacity(0.07), in: RoundedRectangle(cornerRadius: size * 0.30, style: .continuous))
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
        HStack(spacing: 14) {
            KelvinSettingsIcon(symbol: symbol, color: color)
            if let value {
                if dynamicTypeSize.isAccessibilitySize {
                    stacked(value)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Text(LocalizedStringKey(title)).font(.body).fixedSize()
                            Spacer(minLength: 6)
                            Text(value).font(.subheadline).foregroundStyle(.secondary).fixedSize()
                        }
                        stacked(value)
                    }
                }
            } else {
                Text(LocalizedStringKey(title)).font(.body).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
            }
        }.frame(minHeight: 52).padding(.vertical, 4).contentShape(Rectangle())
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .alignmentGuide(.listRowSeparatorLeading) { _ in 44 }
    }
    private func stacked(_ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey(title)).font(.body)
            Text(value).font(.subheadline).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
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
        VStack(spacing: 6) {
            KelvinSettingsIcon(symbol: symbol, color: color, size: 48)
            Text(LocalizedStringKey(title)).font(.title3.weight(.semibold))
                .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            Text(LocalizedStringKey(detail)).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.vertical, 8)
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}
struct KelvinSettingsToggle: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        Toggle(LocalizedStringKey(title), isOn: $isOn).frame(minHeight: 52)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
    }
}
extension View {
    func kelvinSettingsList() -> some View {
        self.listStyle(.insetGrouped).listSectionSpacing(24).environment(\.defaultMinListRowHeight, 52).scrollIndicators(.hidden)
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
    var body: some View {
        Button { presented = true } label: {
            HStack {
                KelvinSettingsRow(title: title, symbol: symbol, value: options.first(where: { $0.0 == selection }).map { KelvinLanguage.text($0.1, locale: locale) })
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }.buttonStyle(.plain)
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
                                Spacer()
                                if selection == option.0 { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.accentColor) }
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(selection == option.0 ? .isSelected : [])
                    }
                }.listStyle(.insetGrouped).navigationTitle(LocalizedStringKey(title)).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { presented = false } } }
            }.presentationDetents(options.count > 5 ? [.large] : [.medium, .large]).presentationDragIndicator(.visible)
        }
    }
}

struct KelvinAccentField: View {
    @Binding var selection: String
    @State private var presented = false
    @ScaledMetric(relativeTo: .caption) private var swatchWidth: CGFloat = 82
    var body: some View {
        Button { presented = true } label: {
            HStack {
                KelvinSettingsRow(title: "Accent color", symbol: "paintpalette")
                Circle().fill(KelvinDesign.accentFill(selection)).frame(width: 24, height: 24)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }.buttonStyle(.plain).accessibilityValue(Text(LocalizedStringKey(selection)))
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
                                        .overlay { if selection == item.0 { Image(systemName: "checkmark").font(.headline).foregroundStyle(KelvinDesign.accentLabel(item.0)) } }
                                    Text(LocalizedStringKey(item.0)).font(.caption).foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }.frame(maxWidth: .infinity, minHeight: 76)
                            }.buttonStyle(.plain).accessibilityAddTraits(selection == item.0 ? .isSelected : [])
                        }
                    }.padding(20)
                }.navigationTitle("Accent color").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { presented = false } } }
            }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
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
    @Environment(\.verticalSizeClass) private var heightClass
    private var status: String {
        let connection = KelvinLanguage.text(connected ? "Connected" : "Not connected", locale: locale)
        return connection + ", " + (modelName ?? "ChatGPT")
    }
    var body: some View {
        Button(action: action) {
            let compact = typeSize.isAccessibilitySize || heightClass == .compact
            let layout = compact ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 2))
            layout {
                Text(LocalizedStringKey(title)).font(.headline).foregroundStyle(.primary)
                    .lineLimit(1).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                HStack(spacing: 4) {
                    if !connected { Circle().fill(.orange).frame(width: 6, height: 6) }
                    if !compact {
                        Text(modelName ?? "ChatGPT").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
            }.frame(minHeight: KelvinDesign.target).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(Text("ChatGPT connection and model"))
            .accessibilityValue(Text(verbatim: status))
    }
}

enum KelvinVaultCategory: String, CaseIterable, Hashable {
    case passwords, accessKeys, documents, notes
    var title: String {
        switch self { case .passwords: return "Passwords"; case .accessKeys: return "Access keys"; case .documents: return "Documents"; case .notes: return "Secure notes" }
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
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: category.symbol).font(.title2.weight(.medium)).foregroundStyle(category.color)
                Text(LocalizedStringKey(category.title)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: KelvinDesign.radius))
        }.buttonStyle(.plain)
    }
}


private struct KelvinCircleGlass: ViewModifier {
    var prominent: Bool
    var accent: Color
    @Environment(\.accessibilityReduceTransparency) private var reduced
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduced {
            content.glassEffect(.regular.tint(prominent ? accent : nil).interactive(), in: Circle())
        } else {
            content.background(prominent ? accent : KelvinDesign.surface, in: Circle())
        }
    }
}

// Native UITextField clear control and keyboard behavior, with Apple's public glass material.
struct KelvinGlassSearch: View {
    // A UIViewRepresentable in a VStack can absorb the ScrollView's height.
    // Reserve one scalable text line and keep the capsule a full tap target.
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 30
    let prompt: String
    @Binding var text: String
    var autoFocus = false
    var onBeginEditing: () -> Void = {}
    var onSubmit: () -> Void = {}
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.body.weight(.medium)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            KelvinNativeSearchText(prompt: prompt, text: $text, autoFocus: autoFocus,
                                   onBeginEditing: onBeginEditing, onSubmit: onSubmit)
        }.padding(.horizontal, 14)
            .frame(height: max(46, lineHeight + 12))
            .overlayGlassCapsule()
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
        field.removeTarget(coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.resignFirstResponder()
        field.text = nil
    }
    final class SearchTextField: UITextField {
        var autoFocus = false
        private var didFocus = false
        func setFocusRequest(_ requested: Bool) {
            guard autoFocus != requested else { return }
            autoFocus = requested
            didFocus = false
            if requested { focusIfNeeded() }
            else if isFirstResponder { resignFirstResponder() }
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            focusIfNeeded()
        }
        private func focusIfNeeded() {
            guard autoFocus, !didFocus, window != nil else { return }
            didFocus = true
            guard !isFirstResponder else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.autoFocus, self.window != nil, self.isEnabled else { return }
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
