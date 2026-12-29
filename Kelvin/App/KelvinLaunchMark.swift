import SwiftUI
import UIKit

struct KelvinLaunchMark: View {
    var collapsed = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    var body: some View {
        GeometryReader { proxy in
            let regular = horizontalSizeClass == .regular && proxy.size.width >= 700
            let headerCenter = proxy.size.width / 2 + (regular ? 143 : 0)
            let markWidth: CGFloat = collapsed ? 160 : min(240, proxy.size.width * 0.62)
            KelvinBrandWordmark(width: markWidth, matchesAppearance: true)
            .position(x: collapsed ? headerCenter : proxy.size.width / 2, y: collapsed ? 44 : proxy.size.height / 2)
        }
        .background(KelvinDesign.background.ignoresSafeArea())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Kelvin")
        .accessibilityAddTraits(.isHeader)
    }
}
