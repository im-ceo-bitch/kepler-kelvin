import SwiftUI
import UIKit

struct KelvinLaunchMark: View {
    var collapsed = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    private let widths: [CGFloat] = [141,148,54,160,56,154,56]
    var body: some View {
        GeometryReader { proxy in
            let width = collapsed ? 88 : min(250, proxy.size.width * 0.62)
            let regular = horizontalSizeClass == .regular && proxy.size.width >= 700
            let headerCenter = proxy.size.width / 2 + (regular ? 143 : 0)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(widths.indices, id: \.self) { i in
                        Image("KelvinLetter\(i)").resizable().scaledToFit()
                            .frame(width: width * widths[i] / 769)
                            .offset(y: revealed || reduceMotion ? 0 : 15)
                            .blur(radius: revealed || reduceMotion ? 0 : 8)
                            .opacity(revealed || reduceMotion ? 1 : 0)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.42).delay(Double(i == 6 ? 7 : i) * 0.055), value: revealed)
                    }
                }
                Image("KelvinLaunchSubtitle").resizable().scaledToFit()
                    .frame(width: width)
                    .offset(y: revealed || reduceMotion ? 0 : 8)
                    .blur(radius: revealed || reduceMotion ? 0 : 6)
                    .opacity(revealed || reduceMotion ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.30).delay(0.36), value: revealed)
            }
            .position(x: collapsed ? headerCenter : proxy.size.width / 2, y: collapsed ? 25 : proxy.size.height / 2)
        }
        .background(Color.black.ignoresSafeArea())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Kelvin passwords")
        .accessibilityAddTraits(.isHeader)
        .task { revealed = true }
    }
}
