import Foundation

enum ComposerKeyboardGeometry {
  static func isDocked(_ frame: CGRect, in window: CGRect) -> Bool {
    let intersection = window.intersection(frame)
    return !intersection.isNull && intersection.height > 50 &&
      abs(intersection.maxY - window.maxY) < 2 && intersection.width >= window.width * 0.7
  }
}

/// Actual dock used by Pass. Insets reserve 44 pt controls plus spacing and
/// remain fixed when Send changes to Stop or the dictation button disappears.
struct ComposerDockLayout {
  let editorLimit, editorHeight, height, leading, trailing, stripSize: CGFloat
  init(width: CGFloat, compactHeight: Bool, expanded: Bool, secure: Bool,
       menu: Bool, microphone: Bool, limit: CGFloat, measuredHeight: CGFloat,
       lineHeight: CGFloat, empty: Bool, thumbnail: CGFloat) {
    let inline = compactHeight && width >= 440 && !secure
    let stacked = expanded && !inline
    // During a Dynamic Type change the previous measurement can survive for
    // one frame. Reserve at least one complete line even in that frame.
    let line = max(32, (lineHeight.isFinite ? lineHeight.rounded(.up) : 22) + 8)
    editorLimit = max(line, min(compactHeight ? 64 : 240, limit.isFinite ? limit : 120))
    // Clear a tall draft in the sending transaction. The next UIKit measurement
    // is intentionally asynchronous and can arrive a frame later.
    let field = empty || !measuredHeight.isFinite ? line : max(line, min(measuredHeight, editorLimit))
    editorHeight = max(stacked ? 36 : 44, field)
    height = editorHeight + (stacked ? 48 : 0)
    leading = (stacked || !menu) ? 12 : 48
    trailing = stacked ? 12 : (inline && microphone ? 96 : 48)
    stripSize = min(thumbnail, compactHeight ? 48 : 84)
  }
}

/// Mirrors the persistent editor's vertical text insets, independently of UIKit.
/// The maximum is a scrolling threshold, never a reason to clip a single line.
struct ComposerEditorMetrics: Equatable {
  let height: CGFloat
  let scrolling: Bool
  init(fittingHeight: CGFloat, lineHeight: CGFloat, limit: CGFloat) {
    let minimum = max(32, (lineHeight.isFinite ? lineHeight.rounded(.up) : 22) + 8)
    let maximum = max(minimum, limit.isFinite ? limit : minimum)
    let fit = max(minimum, fittingHeight.isFinite ? fittingHeight.rounded(.up) : minimum)
    height = min(maximum, fit)
    scrolling = fit > maximum + 1
  }
}

/// A result from a dismissed picker must not populate another conversation.
struct ComposerPickerSession {
  enum Source { case camera, files, photos }
  private(set) var id = UUID()
  private(set) var source: Source?

  mutating func begin(_ source: Source) {
    id = UUID()
    self.source = source
  }

  mutating func invalidate() {
    id = UUID()
    source = nil
  }

  mutating func consume(_ source: Source, id: UUID) -> Bool {
    guard self.source == source, self.id == id else { return false }
    invalidate()
    return true
  }
}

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

/// Drag positions track the finger, measured from the leading end of the track.
struct ComposerTrackGeometry {
  let travel: CGFloat
  let rightToLeft: Bool
  private let origin: CGFloat = 33 // 10pt outer inset + 3pt edge + 20pt thumb radius

  init(width: CGFloat, rightToLeft: Bool) {
    travel = max(1, (width.isFinite ? width : 0) - 2 * 33)
    self.rightToLeft = rightToLeft
  }

  func position(at x: CGFloat) -> CGFloat {
    guard x.isFinite else { return 0 }
    let raw = min(1, max(0, (x - origin) / travel))
    return rightToLeft ? 1 - raw : raw
  }

  func offset(fraction: CGFloat) -> CGFloat {
    let value = 3 + travel * min(1, max(0, fraction.isFinite ? fraction : 0))
    return rightToLeft ? -value : value
  }
}

/// A permission callback can arrive under the system prompt, before the
/// scene becomes active again. The view consumes each effect in its *current*
/// editor and only after the preceding presentation has finished.
struct ComposerCameraRequest<Context: Equatable>: Equatable {
  enum Step: Equatable {
    case requesting, granted, failed(String), presenting, dismissing, returning, complete
  }
  enum Effect: Equatable { case wait, present, alert(String), refocus, discard }

  let id: UUID
  let context: Context
  let restoreFocus: Bool
  private(set) var step: Step = .requesting

  init(id: UUID, context: Context, restoreFocus: Bool) {
    self.id = id
    self.context = context
    self.restoreFocus = restoreFocus
  }

  mutating func resolve(id: UUID, failure: String?) {
    guard self.id == id, step == .requesting else { return }
    if let failure { step = .failed(failure) } else { step = .granted }
  }

  mutating func end(id: UUID) {
    if self.id == id, step == .presenting { step = .dismissing }
  }

  mutating func didDismiss(id: UUID) {
    if self.id == id, step == .dismissing { step = .returning }
  }

  mutating func advance(context: Context, allowed: Bool, active: Bool, obstructed: Bool) -> Effect {
    guard context == self.context, allowed else { step = .complete; return .discard }
    guard active, !obstructed else { return .wait }
    switch step {
    case .granted:
      step = .presenting
      return .present
    case .failed(let message):
      step = .returning
      return .alert(message)
    case .returning:
      step = .complete
      return restoreFocus ? .refocus : .discard
    case .requesting, .presenting, .dismissing, .complete:
      return .wait
    }
  }
}

/// A hide completion from a previous presentation can follow willShow for
/// a replacement keyboard. In that interval even the guide may still be at rest.
struct ComposerKeyboardTransition {
  private var showingDocked = false
  mutating func willShow(docked: Bool) { showingDocked = docked }
  mutating func didShow() { showingDocked = false }
  mutating func willHide() { showingDocked = false }
  var mayReconcileHiddenFrame: Bool { !showingDocked }
}
