import Foundation
import CoreText
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Build-host tool only: converts the official icon font into transparent PNGs.
// The font is never embedded in the iOS application.
let arguments = CommandLine.arguments
if arguments.count != 4 { fatalError("Usage: render-cupertino.swift font map.json output-directory") }
let fontURL = URL(fileURLWithPath: arguments[1])
let mapURL = URL(fileURLWithPath: arguments[2])
let output = URL(fileURLWithPath: arguments[3], isDirectory: true)
guard let provider = CGDataProvider(url: fontURL as CFURL), let graphicsFont = CGFont(provider) else { fatalError("Invalid Cupertino asset") }
let font = CTFontCreateWithGraphicsFont(graphicsFont, 100, nil, nil)
let map = try JSONDecoder().decode([String: UInt32].self, from: Data(contentsOf: mapURL))
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let side = 144
var generated: [String] = []
for (name, code) in map.sorted(by: { $0.key < $1.key }) {
    guard name.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil, code <= UInt16.max else { continue }
    var ch = UniChar(code), glyph = CGGlyph()
    guard CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1), glyph != 0,
          let path = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
    let bounds = path.boundingBoxOfPath
    guard !bounds.isEmpty, !bounds.isInfinite, bounds.width.isFinite, bounds.height.isFinite,
          bounds.width > 0, bounds.height > 0,
          let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
    ctx.clear(CGRect(x: 0, y: 0, width: side, height: side))
    let scale = CGFloat(side - 18) / max(bounds.width, bounds.height)
    ctx.translateBy(x: CGFloat(side) / 2, y: CGFloat(side) / 2)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: -bounds.midX, y: -bounds.midY)
    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
    ctx.addPath(path); ctx.fillPath()
    guard let image = ctx.makeImage(), let destination = CGImageDestinationCreateWithURL(output.appendingPathComponent(name + ".png") as CFURL, UTType.png.identifier as CFString, 1, nil) else { continue }
    CGImageDestinationAddImage(destination, image, nil)
    if CGImageDestinationFinalize(destination) { generated.append(name) }
}
try JSONEncoder().encode(generated).write(to: output.appendingPathComponent("generated.json"))
print("Cupertino glyphs rendered: \(generated.count)")
