import Foundation

public enum ComposerMotion {
  public static func clamp(_ x: Double) -> Double { x.isFinite ? min(1, max(0, x)) : 0 }
  public static func phase(_ x: Double, from: Double, to: Double) -> Double {
    let t = clamp((x - from) / max(0.0001, to - from))
    return t * t * (3 - 2 * t)
  }
  public static func snap(_ x: Double, count: Int) -> Int {
    guard count > 1 else { return 0 }
    let upper = count - 1
    let result = (clamp(x) * Double(upper)).rounded()
    if result >= Double(upper) { return upper }
    return Int(result)
  }
  public static func height(expanded: Bool, text: Double, attachments: Bool) -> Double {
    (expanded ? 44 + min(120, max(28, text.isFinite ? text : 28)) : 44) + (attachments ? 132 : 0)
  }
}

/// Calibrated from the recording at a nominal 375pt viewport, not original app constants.
public struct ComposerGeometry: Equatable, Sendable {
  public struct Frame: Equatable, Sendable {
    public var x, y, width, height: Double
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
  }
  public var height, radius, inset: Double
  public var text, plus, model, mic, send, attachments: Frame
  public init(
    width: Double, expansion: Double, textHeight: Double, attachmentHeight: Double,
    sendVisibility: Double, showMicrophone: Bool = true, recordingVisibility: Double = 0
  ) {
    let w = max(0, width.isFinite ? min(width, 100_000) : 0)
    let p = ComposerMotion.clamp(expansion)
    let s = ComposerMotion.clamp(sendVisibility)
    let a = max(0, attachmentHeight.isFinite ? min(attachmentHeight, 100_000) : 0)
    let t = min(240, max(32, textHeight.isFinite ? textHeight : 32))
    func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * p }
    height = mix(46, 60 + t * (1 - ComposerMotion.clamp(recordingVisibility)) + a)
    radius = mix(23, 22)
    inset = min(w / 4, mix(20, 8))
    let bar = max(0, w - 2 * inset)
    let left = inset
    let right = w - inset
    let b = min(44, bar / 4)
    let rowY = max(0, height - 46)
    plus = Frame(x: left + 1, y: rowY, width: b, height: 46)
    send = Frame(x: right - b - 1, y: rowY, width: b, height: 46)
    mic = Frame(x: right - b - 1 - s * b, y: rowY, width: b, height: 46)
    let trailing = b * (showMicrophone ? 1 + s : s)
    let tx = mix(left + b + 4, left + 16)
    let tr = mix(right - trailing - 4, right - 16)
    text = Frame(x: tx, y: mix(7, 8 + a), width: max(1, tr - tx), height: mix(32, t))
    model = Frame(x: left + b + 4, y: rowY, width: max(0, bar - b - trailing - 12), height: 46)
    attachments = Frame(x: left + 8, y: 8, width: max(0, bar - 16), height: max(0, a - 8))
  }
}
public struct ComposerImportLimits: Equatable, Sendable {
  public var maxCount: Int
  public var maxItemBytes: Int
  public var maxTotalBytes: Int
  public init(
    maxCount: Int = 10, maxItemBytes: Int = 25 * 1024 * 1024, maxTotalBytes: Int = 75 * 1024 * 1024
  ) {
    self.maxCount = max(0, maxCount)
    self.maxItemBytes = max(0, maxItemBytes)
    self.maxTotalBytes = max(0, maxTotalBytes)
  }
  public func permits(itemBytes: Int, existingCount: Int, existingBytes: Int) -> Bool {
    itemBytes >= 0 && existingCount >= 0 && existingBytes >= 0 && existingCount < maxCount
      && itemBytes <= maxItemBytes && existingBytes <= maxTotalBytes
      && itemBytes <= maxTotalBytes - existingBytes
  }
}
