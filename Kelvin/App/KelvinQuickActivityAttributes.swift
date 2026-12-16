import ActivityKit
import Foundation

// System-visible data is intentionally generic; no prompts, account or Vault details.
struct KelvinQuickActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case working, done, failed }
        let phase: Phase
    }
}
