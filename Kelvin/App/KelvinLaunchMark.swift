import SwiftUI
import UIKit

struct KelvinLaunchMark: View {
    var collapsed = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    var body: some View {
        GeometryReader { proxy in
            let regular = horizontalSizeClass == .regular && proxy.size.width >= 700
            let headerCenter = proxy.size.width / 2 + (regular ? 143 : 0)
            let markWidth: CGFloat = collapsed ? 160 : min(240, proxy.size.width * 0.62)
            let lockSize: CGFloat = collapsed ? 44 : 88
            VStack(spacing: collapsed ? 10 : 18) {
                KelvinLockMark(size: lockSize)
                    .scaleEffect(revealed || reduceMotion ? 1 : 0.92)
                    .blur(radius: revealed || reduceMotion ? 0 : 10)
                    .opacity(revealed || reduceMotion ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.34), value: revealed)
                KelvinBrandWordmark(width: markWidth)
                    .offset(y: revealed || reduceMotion ? 0 : 10)
                    .blur(radius: revealed || reduceMotion ? 0 : 8)
                    .opacity(revealed || reduceMotion ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.34).delay(0.05), value: revealed)
            }
            .position(x: collapsed ? headerCenter : proxy.size.width / 2, y: collapsed ? 44 : proxy.size.height / 2)
        }
        .background(Color.black.ignoresSafeArea())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Kelvin passwords")
        .accessibilityAddTraits(.isHeader)
        .task { revealed = true }
    }
}
