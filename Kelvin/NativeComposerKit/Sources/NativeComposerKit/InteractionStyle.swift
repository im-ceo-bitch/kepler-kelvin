#if os(iOS)
import SwiftUI

extension KelvinInteractionMotion.Timing {
  var animation: Animation {
    switch self {
    case let .spring(response, damping, blend):
      return .spring(response: response, dampingFraction: damping, blendDuration: blend)
    case let .easeOut(duration): return .easeOut(duration: duration)
    case let .easeInOut(duration): return .easeInOut(duration: duration)
    }
  }
}

public extension KelvinInteractionMotion {
  func animation(reduced: Bool) -> Animation? { timing(reduced: reduced)?.animation }
}

/// Native Button tracks touch-down, hold, exit, cancellation and activation.
/// The visual response never replaces it with a simultaneous tap recognizer.
public struct KelvinPressStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.isEnabled) private var enabled
  private let scales: Bool
  private let dimsDisabled: Bool

  public init(scales: Bool = true, dimsDisabled: Bool = true) {
    self.scales = scales
    self.dimsDisabled = dimsDisabled
  }

  public func makeBody(configuration: Configuration) -> some View {
    let down = enabled && configuration.isPressed
    return configuration.label
      .opacity(!enabled && dimsDisabled ? 0.52 : (down ? 0.68 : 1))
      .scaleEffect(scales && !reduced && down ? 0.955 : 1)
      .animation(down ? nil : KelvinInteractionMotion.press.animation(reduced: reduced), value: down)
  }
}
#endif
