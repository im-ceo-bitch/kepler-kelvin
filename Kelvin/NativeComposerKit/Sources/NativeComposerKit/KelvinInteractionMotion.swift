import Foundation

/// App and composer share the same vocabulary. System navigation, the keyboard
/// and continuous gesture tracking deliberately have no replacement curve.
public enum KelvinInteractionMotion: CaseIterable, Sendable {
  case press, selection, presentation, dismissal, feedback, scroll
  case resize, insertion, removal, disclosure, search, success, error, content, status

  public enum Timing: Equatable, Sendable {
    case spring(response: Double, damping: Double, blend: Double)
    case easeOut(duration: Double)
    case easeInOut(duration: Double)
  }

  public func timing(reduced: Bool) -> Timing? {
    guard !reduced else { return nil }
    switch self {
    case .press:        return .spring(response: 0.22, damping: 0.90, blend: 0.06)
    case .selection:    return .spring(response: 0.30, damping: 0.87, blend: 0.08)
    case .presentation: return .spring(response: 0.38, damping: 0.90, blend: 0.10)
    case .dismissal:    return .easeInOut(duration: 0.22)
    case .feedback:     return .easeOut(duration: 0.15)
    case .scroll:       return .easeOut(duration: 0.22)
    case .resize:       return .spring(response: 0.28, damping: 1.00, blend: 0.08)
    case .insertion:    return .spring(response: 0.32, damping: 0.94, blend: 0.08)
    case .removal:      return .easeInOut(duration: 0.18)
    case .disclosure:   return .spring(response: 0.34, damping: 0.97, blend: 0.09)
    case .search:       return .easeOut(duration: 0.16)
    case .success:      return .spring(response: 0.31, damping: 0.88, blend: 0.08)
    case .error:        return .easeOut(duration: 0.12)
    case .content:      return .easeOut(duration: 0.20)
    case .status:       return .easeInOut(duration: 0.16)
    }
  }
}

/// Prevent a second activation of the *same* intent while the host publishes
/// its next state. An edit, a new session, or a switch to Stop is immediate.
/// No draft text, identifiers or attachment bytes are kept here.
struct ComposerActivationGate {
  enum Intent { case send, stop }
  private var previous: Intent?
  var hasPendingSend: Bool { previous == .send }
  private var lastTime: TimeInterval = -.infinity

  mutating func accept(_ intent: Intent, now: TimeInterval) -> Bool {
    guard now.isFinite else { return false }
    if intent == previous, now >= lastTime, now - lastTime < 0.18 { return false }
    previous = intent
    lastTime = now
    return true
  }
}
