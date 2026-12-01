import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(Security) && canImport(CryptoKit)
import Security
import CryptoKit
#endif

/// Session-scoped pairing, supplied explicitly by the owner of the local Mac.
/// A pin authorizes only a canonical private IPv4 address, never a public host.
public struct NekoPairing: Sendable {
    public let endpoint: URL
    public let token: String
    public let pin: String
    public let images: Bool
    public enum Failure: Error { case invalidCode }
    public static func privateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let numbers = parts.compactMap { part -> Int? in
            guard let n = Int(part), (0...255).contains(n), String(n) == String(part) else { return nil }
            return n
        }
        guard numbers.count == 4 else { return false }
        return numbers[0] == 10 || (numbers[0] == 172 && (16...31).contains(numbers[1])) || (numbers[0] == 192 && numbers[1] == 168)
    }
    public init(code: String, now: Date = Date()) throws {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("KLV1."), trimmed.utf8.count <= 2048,
              let raw = Data(base64Encoded: String(trimmed.dropFirst(5))),
              let object = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              Set(object.keys) == Set(["endpoint","token","pin","images","expires"]),
              let address = object["endpoint"] as? String,
              let url = URL(string: address), let c = URLComponents(url:url,resolvingAgainstBaseURL:false),
              c.scheme == "wss", let host = c.host, Self.privateIPv4(host),
              let port = c.port, (1024...65535).contains(port), c.path == "/live", c.percentEncodedPath == "/live",
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              let token = object["token"] as? String, token.range(of:"^[A-Za-z0-9_-]{43,128}$",options:.regularExpression) != nil,
              let pin = object["pin"] as? String, pin.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil,
              let images = object["images"] as? Bool,
              let expires = object["expires"] as? Double, expires.isFinite,
              expires > now.timeIntervalSince1970, expires <= now.timeIntervalSince1970 + 3600 else { throw Failure.invalidCode }
        self.endpoint=url;self.token=token;self.pin=pin;self.images=images
    }
}

private final class NekoNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let pinnedHost: String?
    private let fingerprint: String?
    init(pinnedHost: String? = nil, fingerprint: String? = nil) { self.pinnedHost=pinnedHost; self.fingerprint=fingerprint }
    #if canImport(Security) && canImport(CryptoKit)
    // Optional local acceptance certificate. Exact independently displayed SHA-256,
    // explicit host, normal hostname/validity checks under this single trust anchor.
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let fingerprint, let pinnedHost else { completionHandler(.performDefaultHandling,nil);return }
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == pinnedHost, let trust=challenge.protectionSpace.serverTrust,
              let chain=SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf=chain.first else { completionHandler(.cancelAuthenticationChallenge,nil);return }
        let digest=SHA256.hash(data:SecCertificateCopyData(leaf) as Data).map { String(format:"%02x",$0) }.joined()
        guard digest == fingerprint,
              SecTrustSetPolicies(trust,SecPolicyCreateSSL(true,pinnedHost as CFString)) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust,[leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust,true) == errSecSuccess,
              SecTrustEvaluateWithError(trust,nil) else { completionHandler(.cancelAuthenticationChallenge,nil);return }
        completionHandler(.useCredential,URLCredential(trust:trust))
    }
    #endif
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Explicit loopback or authenticated TLS relay transport. No auto-connect, auto-reconnect, capture or tool execution.
/// The caller must verify the upstream service identity and obtain OS/user consent before opening.
/// For clients outside the host, use the authenticated TLS relay initializer only.
public actor NekoLocalConnection {
    public enum Failure: Error { case alreadyOpen, disconnected, busy, unexpectedFrame }
    private let url: URL
    private let bearer: String?
    private let network: URLSession
    private var socket: URLSessionWebSocketTask?
    private var protocolState = NekoSession()
    private var sending = false
    private var receiving = false
    public init(character: String, port: Int = 48911) throws {
        url = try NekoWire.endpoint(port: port, character: character); bearer = nil
        network = Self.makeNetwork()
    }
    /// TLS trust is evaluated by the operating system; no insecure fallback.
    public init(relay: URL, bearer: String, localCertificateSHA256: String? = nil) throws {
        guard let c = URLComponents(url: relay, resolvingAgainstBaseURL: false), c.scheme == "wss", let host = c.host, !host.isEmpty, c.path == "/live", c.query == nil, c.fragment == nil, c.user == nil, c.password == nil, bearer.range(of: "^[A-Za-z0-9_-]{43,128}$", options: .regularExpression) != nil else { throw NekoWire.Failure.invalidEndpoint }
        let pin=localCertificateSHA256?.lowercased()
        if let pin {
            #if canImport(Security) && canImport(CryptoKit)
            guard host == "127.0.0.1" || NekoPairing.privateIPv4(host),pin.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else { throw NekoWire.Failure.invalidEndpoint }
            #else
            throw NekoWire.Failure.invalidEndpoint
            #endif
        }
        self.url = relay; self.bearer = bearer; network = Self.makeNetwork(pinnedHost:pin == nil ? nil : host,fingerprint:pin)
    }
    private static func makeNetwork(pinnedHost: String? = nil,fingerprint: String? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config, delegate: NekoNoRedirect(pinnedHost:pinnedHost,fingerprint:fingerprint), delegateQueue: nil)
    }
    deinit { network.invalidateAndCancel() }
    public var state: NekoSession.State { protocolState.state }
    public func open(_ mode: NekoWire.Mode, microphoneConsent: Bool = false, language: String = "ru") async throws {
        guard socket == nil, !sending, !receiving else { throw Failure.alreadyOpen }
        var next = NekoSession()
        let commands = try next.begin(mode, microphoneConsent: microphoneConsent, language: language)
        protocolState = next
        var request = URLRequest(url: url); if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }; let ws = network.webSocketTask(with: request); ws.maximumMessageSize = 2_000_000; socket = ws; ws.resume()
        try await transmit(commands)
    }
    /// The consumer must call this sequentially. session_started is the readiness barrier.
    public func nextEvent() async throws -> NekoWire.Event? {
        guard let ws = socket else { throw Failure.disconnected }
        guard !receiving else { throw Failure.busy }; receiving = true
        defer { receiving = false }
        do {
            let message = try await ws.receive()
            guard socket === ws else { throw Failure.disconnected }
            let frame: NekoWire.Frame
            switch message {
            case .data(let bytes): frame = .binary(bytes)
            case .string(let text): frame = .text(Data(text.utf8))
            @unknown default: throw Failure.unexpectedFrame
            }
            let event = try protocolState.receive(frame)
            if protocolState.state == .closed || protocolState.state == .failed { detach(ws) }
            return event
        } catch { detach(ws); throw error }
    }
    public func sendMicrophone(_ pcm: Data, rate: Int) async throws { try await transmit([protocolState.microphone(pcm, rate: rate)]) }
    public func sendText(_ text: String) async throws { try await transmit([protocolState.text(text)]) }
    public func sendImage(_ jpeg: Data, source: String, consent: Bool) async throws { try await transmit([protocolState.image(jpeg, source: source, consent: consent)]) }
    public func reportPlayback(_ id: String, started: Bool) async throws { try await transmit([NekoWire.playback(id, started: started)]) }
    public func greeting() async throws { try await transmit([NekoWire.greeting()]) }
    public func ping() async throws { try await transmit([NekoWire.ping()]) }
    public func interruptPlayback() { protocolState.interrupt() }
    /// If an old frame is in flight, fail closed rather than allowing further capture.
    public func mute() async throws {
        let frame = try protocolState.mute()
        if sending { closeImmediately(); return }
        try await transmit([frame])
    }
    public func close() async {
        guard let ws = socket else { return }
        let frame = try? protocolState.stop()
        if !sending, let frame { try? await transmit([frame]) }
        detach(ws)
    }
    public func closeImmediately() { if let ws = socket { detach(ws) } }
    private func detach(_ ws: URLSessionWebSocketTask) {
        guard socket === ws else { return }
        _ = try? protocolState.stop(); socket = nil; ws.cancel(with: .goingAway, reason: nil)
    }
    private func transmit(_ frames: [NekoWire.Frame]) async throws {
        guard let ws = socket else { throw Failure.disconnected }
        guard !sending else { throw Failure.busy }; sending = true
        defer { sending = false }
        do {
            for frame in frames {
                guard socket === ws else { throw Failure.disconnected }
                switch frame {
                case .binary(let data): try await ws.send(.data(data))
                case .text(let data): try await ws.send(.string(String(decoding: data, as: UTF8.self)))
                }
                guard socket === ws else { throw Failure.disconnected }
            }
        } catch { detach(ws); throw error }
    }
}
