import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol StreamingHTTPTransport: HTTPTransport {
    func stream(_ request: URLRequest, event: @Sendable (String) async throws -> Void) async throws -> Int
}
/// Bounded parser for SSE data frames. Ignores comments and event names.
public struct SSEParser: Sendable {
    private var lines: [String] = []
    private var total = 0
    public init() {}
    public mutating func consume(_ line: String) throws -> String? {
        total += line.utf8.count + 1
        guard total <= 4_000_000 else { throw KelvinError.invalidResponse }
        let clean = line.hasSuffix("\r") ? String(line.dropLast()) : line
        if clean.isEmpty {
            guard !lines.isEmpty else { return nil }
            let result = lines.joined(separator: "\n"); lines.removeAll(keepingCapacity: true); return result
        }
        if clean.hasPrefix("data:") {
            var value = String(clean.dropFirst(5)); if value.hasPrefix(" ") { value.removeFirst() }
            lines.append(value)
        }
        return nil
    }
}
public struct ProviderStreamDecoder: Sendable {
    public let provider: Provider
    public private(set) var finished = false
    public private(set) var text = ""
    public init(provider: Provider) { self.provider = provider }
    public mutating func consume(_ event: String) throws -> String? {
        if event == "[DONE]" { guard provider.usesOpenAIResponse, finished else { throw KelvinError.invalidResponse }; return nil }
        guard let obj = try JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any], obj["error"] == nil else { throw KelvinError.invalidResponse }
        var delta: String?
        switch provider {
        case .onDevice: throw KelvinError.invalidInput
        case .openAI, .local, .xAI, .deepSeek, .mistral, .openRouter:
            if let choice = (obj["choices"] as? [[String: Any]])?.first {
                delta = (choice["delta"] as? [String: Any])?["content"] as? String
                if let reason = choice["finish_reason"] as? String { guard reason == "stop" else { throw KelvinError.invalidResponse }; finished = true }
            }
        case .anthropic:
            if obj["type"] as? String == "content_block_delta", let d = obj["delta"] as? [String: Any], d["type"] as? String == "text_delta" { delta = d["text"] as? String }
            if obj["type"] as? String == "message_delta", let d = obj["delta"] as? [String: Any], let reason = d["stop_reason"] as? String { guard ["end_turn","stop_sequence"].contains(reason) else { throw KelvinError.invalidResponse }; finished = true }
            if obj["type"] as? String == "error" { throw KelvinError.invalidResponse }
        case .gemini:
            if let candidate = (obj["candidates"] as? [[String: Any]])?.first {
                let parts = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
                delta = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
                if let reason = candidate["finishReason"] as? String { guard reason == "STOP" else { throw KelvinError.invalidResponse }; finished = true }
            }
        }
        if let delta, !delta.isEmpty { guard !text.isEmpty || delta.utf8.count <= 200_000, text.utf8.count + delta.utf8.count <= 200_000 else { throw KelvinError.invalidResponse }; text += delta; return delta }
        return nil
    }
    public func result() throws -> String { guard finished, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw KelvinError.invalidResponse }; return text }
}
/// Holds any trailing substring that could begin a protected value, including across SSE frames.
/// This prevents showing known credentials in streamed output before final validation.
public struct SecretStreamFilter: Sendable {
    private let secrets: [String]
    private var pending = ""
    public init(protectedValues: [String]) { secrets = Array(Set(protectedValues.filter { !$0.isEmpty })) }
    public mutating func accept(_ delta: String) throws -> String {
        pending += delta
        try TrustEngine.rejectSecrets([pending], protectedValues: secrets)
        var hold = 0
        for secret in secrets {
            let maximum = min(secret.count - 1, pending.count)
            if maximum > hold {
                for count in stride(from: maximum, through: hold + 1, by: -1) {
                    if pending.suffix(count) == secret.prefix(count) { hold = count; break }
                }
            }
        }
        let safe = String(pending.dropLast(hold)); pending = String(pending.suffix(hold)); return safe
    }
    public mutating func finish() throws -> String { try TrustEngine.rejectSecrets([pending], protectedValues: secrets); let rest = pending; pending = ""; return rest }
}
/// Adapter for a native callback that cannot throw. Rejects any later output after a violation.
actor GuardedNativeOutput {
    private var filter: SecretStreamFilter
    private var rejected = false
    private let publish: @Sendable (String) async -> Void
    init(protectedValues: [String], publish: @escaping @Sendable (String) async -> Void) { filter = .init(protectedValues:protectedValues); self.publish = publish }
    func accept(_ delta: String) async { guard !rejected, !Task.isCancelled else { return }; do { let safe = try filter.accept(delta); if !safe.isEmpty { await publish(safe) } } catch { rejected = true } }
    func finish() async throws { guard !rejected else { throw KelvinError.denied }; try Task.checkCancellation(); let safe = try filter.finish(); if !safe.isEmpty { await publish(safe) } }
}
public actor StreamAccumulator {
    private var decoder: ProviderStreamDecoder
    private var filter: SecretStreamFilter
    private let publish: @Sendable (String) async -> Void
    public init(provider: Provider, protectedValues: [String] = [], publish: @escaping @Sendable (String) async -> Void) { decoder = ProviderStreamDecoder(provider: provider); filter = SecretStreamFilter(protectedValues: protectedValues); self.publish = publish }
    public func accept(_ event: String) async throws {
        try Task.checkCancellation()
        if let delta = try decoder.consume(event) { let safe = try filter.accept(delta); if !safe.isEmpty { await publish(safe) } }
    }
    public func result() async throws -> String { let text = try decoder.result(); let rest = try filter.finish(); if !rest.isEmpty { await publish(rest) }; return text }
}
#if !os(Linux)
extension URLTransport: StreamingHTTPTransport {
    public func stream(_ request: URLRequest, event: @Sendable (String) async throws -> Void) async throws -> Int {
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 45; config.timeoutIntervalForResource = 120; config.httpShouldSetCookies = false; config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw KelvinError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { return http.statusCode }
        guard http.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/event-stream") == true else { throw KelvinError.invalidResponse }
        var parser = SSEParser(), buffer = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 10 {
                guard let line = String(data: buffer, encoding: .utf8) else { throw KelvinError.invalidResponse }; buffer.removeAll(keepingCapacity: true)
                if let data = try parser.consume(line) { try await event(data) }
            } else { guard buffer.count < 1_000_000 else { throw KelvinError.invalidResponse }; buffer.append(byte) }
        }
        if !buffer.isEmpty, let line = String(data: buffer, encoding: .utf8), let data = try parser.consume(line) { try await event(data) }
        if let data = try parser.consume("") { try await event(data) }
        return http.statusCode
    }
}
#endif
