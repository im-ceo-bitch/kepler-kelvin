import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct PassChatGPTStatus: Codable, Sendable {
    let state: String
    let code: String
    let models: [String]
    var model: String? = nil
    var operation: String? = nil
    var reply: String? = nil
    var verified: Bool { state == "connected" && code == "VERIFIED" && model != nil }
    var valid: Bool {
        ["unknown", "starting", "awaiting", "checking", "cancelling", "connected", "unverified", "disconnected", "error"].contains(state) &&
        code.range(of: "^[A-Z_]{1,64}$", options: .regularExpression) != nil && models.count <= 80 && models.allSatisfy(Self.validModel) &&
        (model.map(Self.validModel) ?? true)
    }
    var confirmedModel: String? {
        guard verified, valid, let model, models.contains(model) else { return nil }
        return model
    }
    static func validModel(_ value: String) -> Bool { value.range(of: "^openai/[A-Za-z0-9][A-Za-z0-9._-]{0,127}$", options: .regularExpression) != nil }

}
struct PassChatGPTError: Error {
    let code: String
    let diagnostic: String?
    init(code: String, diagnostic: String? = nil) { self.code = code; self.diagnostic = diagnostic }
}

/// Defense in depth for text deliberately shared in a reviewed or opted-in direct chat,
/// or a protected-card description. Not a general-purpose secret detector.
/// Never use this check as a substitute for explicit consent or protected input.
enum PassCloudPrivacy {
    static func permits(_ text: String, secrets: [String], maxBytes: Int = 2500) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= maxBytes, !KelvinPasteGuard.shared.matches(text),
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0.value != 10 && $0.value != 9 }) else { return false }
        let patterns = [
            #"KVC1-[A-Za-z0-9_-]{43}"#,
            #"(?i)[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#,
            #"(?i)(?:password|passphrase|пароль|parol|api[ _-]?(?:key|ключ)|token|токен|secret|private key|seed phrase|recovery phrase|сид-фраза|приватный ключ)\s*[:=]\s*\S"#,
            #"(?i)-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
            #"(?i)\b(?:sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9_]{12,}|github_pat_[A-Za-z0-9_]{12,}|AKIA[A-Z0-9]{16}|AIza[A-Za-z0-9_-]{30,})\b"#,
            #"(?i)\bBearer\s+[A-Za-z0-9._~+/-]{8,}"#,
            #"\beyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}\b"#,
            #"(?i)\b(?:0x)?[a-f0-9]{64}\b"#,
            #"(?i)https?://[^\s/@]+:[^\s/@]+@"#
        ]
        guard !patterns.contains(where: { text.range(of: $0, options: .regularExpression) != nil }) else { return false }
        for secret in secrets where !secret.isEmpty {
            // Short passwords may be normal words: reject exact input or whole-token matches,
            // not every occurrence of a one-character password inside normal prose.
            if text == secret { return false }
            if secret.count >= 4 && text.range(of: secret, options: .literal) != nil { return false }
            if secret.count < 4 {
                let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: secret) + #"(?![\p{L}\p{N}])"#
                if text.range(of: pattern, options: .regularExpression) != nil { return false }
            }
        }
        return true
    }
}

/// Keychain-only model catalog. A snapshot is usable only for the same verified account/client.
struct PassSIWCModelSnapshot: Codable {
    let subject: String
    let clientID: String
    let models: [String]
    let limits: [String: Int]
    let selected: String
    let checkedAt: Date
    var requiresConsent: Bool? = nil
    // Only a completed real Responses request sets this flag; a catalog is not a probe.
    var testedModel: String? = nil
    var connectionID: UUID? = nil
    func matches(subject: String, clientID: String, connectionID: UUID? = nil) -> Bool {
        self.subject == subject && self.clientID == clientID && self.connectionID == connectionID && !models.isEmpty && models.count <= 80 &&
        models.allSatisfy(PassChatGPTStatus.validModel) && models.contains(selected)
    }
}

// Short-lived paste protection for a value the user just copied or typed.
// No keychain access, clipboard reads, account ID, network, or persisted index.
// These process-randomized Swift hashes are transient equality hints only.
final class KelvinPasteGuard: @unchecked Sendable {
    static let shared = KelvinPasteGuard()
    private struct Hint {
        let length: Int
        let prefix: Int
        let whole: Int
        let expires: ContinuousClock.Instant
    }
    private let lock = NSLock()
    private var hints: [Hint] = []

    private func fingerprint(_ bytes: UnsafeRawBufferPointer) -> Int {
        var hasher = Hasher()
        hasher.combine(bytes: bytes)
        return hasher.finalize()
    }

    func remember(_ value: String, now: ContinuousClock.Instant = .now) {
        guard (1...8192).contains(value.utf8.count) else { return }
        let hint = Data(value.utf8).withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Hint in
            Hint(length: raw.count, prefix: fingerprint(.init(rebasing: raw.prefix(4))),
                 whole: fingerprint(raw), expires: now.advanced(by: .seconds(300)))
        }
        lock.withLock {
            hints.removeAll { $0.expires <= now || $0.whole == hint.whole }
            if hints.count >= 16 { hints.removeFirst() }
            hints.append(hint)
        }
    }

    func matches(_ text: String, now: ContinuousClock.Instant = .now) -> Bool {
        let live = lock.withLock {
            hints.removeAll { $0.expires <= now }
            return hints
        }
        guard !live.isEmpty, !text.isEmpty else { return false }
        return Data(text.utf8).withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            let groups = Dictionary(grouping: live) { min($0.length, 4) }
            var budget = 4 * 1024 * 1024
            for (width, group) in groups where width <= raw.count {
                let byPrefix = Dictionary(grouping: group, by: \.prefix)
                for offset in 0...(raw.count - width) {
                    let prefix = fingerprint(.init(rebasing: raw[offset..<(offset + width)]))
                    guard let possible = byPrefix[prefix] else { continue }
                    for hint in possible {
                        let end = offset + hint.length
                        guard end <= raw.count else { continue }
                        // Avoid matching a single digit inside unrelated prose.
                        if hint.length < 4 {
                            let word = { (b: UInt8) in b >= 128 || (48...57).contains(b) ||
                                (65...90).contains(b) || (97...122).contains(b) }
                            if (offset > 0 && word(raw[offset - 1])) || (end < raw.count && word(raw[end])) { continue }
                        }
                        budget -= hint.length
                        if budget < 0 || fingerprint(.init(rebasing: raw[offset..<end])) == hint.whole { return true }
                    }
                }
            }
            return false
        }
    }
}
