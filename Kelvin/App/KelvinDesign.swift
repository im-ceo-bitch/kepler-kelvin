import SwiftUI
import UIKit

// Design-only primitives. No provider, credential or persistence access.
enum KelvinDesign {
    static let pageInset: CGFloat = 20
    static let radius: CGFloat = 28
    static let smallRadius: CGFloat = 18
    static let target: CGFloat = 44
    static let foreground = adaptive(0x111111, 0xF5F5F5)
    static let surface = adaptive(0xF4F4F4, 0x232323)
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
    static let accents: [(String, UInt32)] = [("Blue", 0x3067EF), ("Cyan", 0x00B2FD), ("Green", 0x03BB9D), ("Lime", 0xB8D811), ("Yellow", 0xFFCB3C), ("Orange", 0xFF7F67), ("Pink", 0xFF49AE), ("Magenta", 0xDE69DA), ("Purple", 0xA15DFF), ("Red", 0xD71920), ("Black", 0x0D0D0D)]
    static func accent(_ name: String) -> Color {
        guard name != "Black", let rgb = accents.first(where: { $0.0 == name })?.1 else { return foreground }
        return adaptive(rgb, rgb)
    }
    // Primary capsule uses a high-contrast label, even for bright yellow/lime.
    static func accentLabel(_ name: String) -> Color {
        if name == "Black" { return background }
        guard let rgb = accents.first(where: { $0.0 == name })?.1 else { return background }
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
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity).padding(.horizontal, 16).frame(minHeight: 52)
            .foregroundStyle(KelvinDesign.accentLabel(accent)).background(KelvinDesign.accent(accent), in: Capsule())
            .contentShape(Capsule()).opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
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

struct KelvinIconButton: View {
    let symbol: String
    let label: String
    var prominent = false
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(minWidth: 28, minHeight: 28) }
            .buttonBorderShape(.circle).controlSize(.large).kelvinGlass(prominent: prominent).accessibilityLabel(LocalizedStringKey(label))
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
struct KelvinPageTitle: View {
    let title: String
    let subtitle: String
    var body: some View { VStack(alignment: .leading, spacing: 6) { Text(LocalizedStringKey(title)).font(.system(.largeTitle, design: .default, weight: .semibold)).tracking(-1.5); Text(LocalizedStringKey(subtitle)).font(.subheadline).foregroundStyle(.secondary) }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader) }
}
struct KelvinRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { HStack(spacing: 13) {
            Image(systemName: symbol).font(.title3).frame(width: 42, height: 42).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 4) { Text(LocalizedStringKey(title)).font(.body.weight(.medium)); Text(LocalizedStringKey(subtitle)).font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 6); Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }.frame(minHeight: 56).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
}

