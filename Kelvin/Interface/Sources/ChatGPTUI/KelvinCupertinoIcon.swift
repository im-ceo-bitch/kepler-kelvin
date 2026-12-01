#if os(iOS)
import SwiftUI
import UIKit

/// Uses raster glyphs generated from the official Flutter Cupertino Icons asset package.
/// System controls retain SF Symbols, and unmapped or unavailable glyphs have a native fallback.
@MainActor public struct KelvinCupertinoIcon: View {
    public let symbol: String
    public let size: CGFloat
    public let weight: Font.Weight
    private static let cache = NSCache<NSString, UIImage>()
    public init(symbol: String, size: CGFloat = 20, weight: Font.Weight = .regular) {
        self.symbol = symbol; self.size = size; self.weight = weight
    }
    public static func image(_ symbol: String) -> UIImage? {
        if let cached = cache.object(forKey: symbol as NSString) { return cached }
        guard symbol.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil,
              let url = Bundle.main.url(forResource: symbol, withExtension: "png", subdirectory: "KelvinCupertino"),
              let loaded = UIImage(contentsOfFile: url.path), let cg = loaded.cgImage else { return nil }
        let image = UIImage(cgImage: cg, scale: 6, orientation: .up).withRenderingMode(.alwaysTemplate)
        cache.setObject(image, forKey: symbol as NSString)
        return image
    }
    public var body: some View {
        Group {
            if let image = Self.image(symbol) {
                Image(uiImage: image).resizable().scaledToFit().frame(width: size, height: size).accessibilityLabel(Text(symbol))
            } else if symbol == "square.on.square" {
                ChatCopySymbol.image.font(.system(size: size, weight: weight))
            } else {
                Image(systemName: symbol).font(.system(size: size, weight: weight))
            }
        }
    }
}

struct KelvinNativeLabel: View {
    let title: String
    let symbol: String
    var body: some View {
        HStack(spacing: 12) { KelvinCupertinoIcon(symbol: symbol, size: 21).frame(width: 25); Text(title) }
            .accessibilityElement(children: .combine)
    }
}
#endif
