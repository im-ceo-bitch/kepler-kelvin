import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Isolated subscription bridge; never accepts a vault object or attachment.
struct PassChatGPTConnection: Codable, Equatable, Sendable {
    let origin: String
    let workspace: UUID
    let token: String
    init(origin: String, workspace: String, token: String) throws {
        let clean = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: clean), c.scheme?.lowercased() == "https",
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil, c.path.isEmpty || c.path == "/",
              let url = c.url, let id = UUID(uuidString: workspace.trimmingCharacters(in: .whitespacesAndNewlines)),
              token.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw PassChatGPTError(code: "INVALID_PAIRING") }
        self.origin = url.absoluteString; self.workspace = id; self.token = token
    }
    static func fromSetupCode(_ code: String) throws -> Self {
        let text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "SPIDERPASS1."
        guard text.hasPrefix(prefix), text.utf8.count <= 4096,
              let data = Data(base64Encoded: String(text.dropFirst(prefix.count))),
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else {
            throw PassChatGPTError(code: "INVALID_PAIRING")
        }
        return try Self(origin: decoded.origin, workspace: decoded.workspace.uuidString, token: decoded.token)
    }
    func endpoint() throws -> URL {
        // Revalidate decoded Keychain contents as well as initial input.
        let checked = try Self(origin: origin, workspace: workspace.uuidString, token: token)
        guard var c = URLComponents(string: checked.origin) else { throw PassChatGPTError(code: "INVALID_PAIRING") }
        c.path = "/v1/spider-pass/chatgpt"
        guard let url = c.url else { throw PassChatGPTError(code: "INVALID_PAIRING") }
        return url
    }
}

enum PassChatGPTAction: String, Sendable { case status, start, inspect, test, cancel, disconnect, ask }
struct PassChatGPTStatus: Codable, Sendable {
    let state: String
    let code: String
    let models: [String]
    var model: String? = nil
    var account: String? = nil
    var deviceCode: String? = nil
    var url: String? = nil
    var operation: String? = nil
    var reply: String? = nil
    var working: Bool { ["starting", "awaiting", "checking", "cancelling"].contains(state) }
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
    var officialDeviceCode: String? {
        guard state == "awaiting", url == "https://auth.openai.com/codex/device", let deviceCode,
              deviceCode.range(of: "^[A-Z0-9]{4,5}-[A-Z0-9]{4,5}$", options: .regularExpression) != nil else { return nil }
        return deviceCode
    }
}
struct PassChatGPTError: Error {
    let code: String
    let diagnostic: String?
    init(code: String, diagnostic: String? = nil) { self.code = code; self.diagnostic = diagnostic }
}

/// Defense in depth for explicitly reviewed text. Not a general-purpose secret detector.
/// Never use this check to authorize unreviewed arbitrary user input.
enum PassCloudPrivacy {
    static func permits(_ text: String, secrets: [String]) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= 2500,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0.value != 10 && $0.value != 9 }) else { return false }
        let patterns = [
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
    static func priorInputs(_ inputs: [String], secrets: [String]) -> [String] {
        // No assistant output is fed back automatically; old approved user input is rechecked.
        Array(inputs.suffix(4)).filter { $0.utf8.count <= 500 && permits($0, secrets: secrets) }
    }
}
private final class PassChatGPTNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
/// One private session per logical operation, reused across all status polls.
private final class PassChatGPTTransport: @unchecked Sendable {
    let session: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral; config.urlCache = nil; config.httpShouldSetCookies = false; config.requestCachePolicy = .reloadIgnoringLocalCacheData; config.httpCookieStorage = nil; config.urlCredentialStorage = nil; config.timeoutIntervalForResource = 20
        session = URLSession(configuration: config, delegate: PassChatGPTNoRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
}
struct PassChatGPTClient: Sendable {
    static let maxPromptBytes = 8192
    let connection: PassChatGPTConnection
    private let transport = PassChatGPTTransport()
    init(connection: PassChatGPTConnection) { self.connection = connection }

    /// Adaptive polling, measured with a monotonic clock. Never retries a mutation.
    static func pollDelay(_ attempt: Int) -> Duration {
        if attempt < 4 { return .milliseconds(250) }
        if attempt < 12 { return .milliseconds(500) }
        return .seconds(1)
    }
    static func canRecover(_ error: Error) -> Bool {
        (error as? PassChatGPTError)?.code == "GATEWAY_UNREACHABLE"
    }
    /// Recover only by reading the same operation; never resend an ambiguous ask.
    func startAsk(model: String, operation: UUID, prompt: String) async throws -> PassChatGPTStatus {
        do { return try await request(.ask, model: model, operation: operation, prompt: prompt) }
        catch {
            try Task.checkCancellation()
            guard Self.canRecover(error) else { throw error }
            return try await request(.status, operation: operation)
        }
    }
    func awaitCompletion(_ initial: PassChatGPTStatus, operation: UUID, deadline: ContinuousClock.Instant) async throws -> PassChatGPTStatus {
        try await Self.poll(initial, deadline: deadline) { try await request(.status, operation: operation) }
    }
    // Injectable read-only status fetch for portable behavioral tests.
    static func poll(_ initial: PassChatGPTStatus, deadline: ContinuousClock.Instant, fetch: () async throws -> PassChatGPTStatus) async throws -> PassChatGPTStatus {
        var status = initial; var attempt = 0; var failures = 0
        let clock = ContinuousClock()
        while status.working {
            try Task.checkCancellation()
            guard clock.now < deadline else { throw PassChatGPTError(code: "NETWORK_FAILURE") }
            try await Task.sleep(for: Self.pollDelay(attempt)); attempt += 1
            try Task.checkCancellation()
            guard clock.now < deadline else { throw PassChatGPTError(code: "NETWORK_FAILURE") }
            do { status = try await fetch(); failures = 0 }
            catch {
                try Task.checkCancellation()
                guard Self.canRecover(error), failures < 2 else { throw error }
                failures += 1
            }
        }
        return status
    }
    func request(_ action: PassChatGPTAction, model: String? = nil, operation: UUID? = nil, prompt: String? = nil) async throws -> PassChatGPTStatus {
        var body = ["workspace": connection.workspace.uuidString.lowercased(), "action": action.rawValue]
        if let model { guard action == .test || action == .ask, PassChatGPTStatus.validModel(model) else { throw PassChatGPTError(code: "MODEL_UNAVAILABLE") }; body["model"] = model }
        if action == .ask {
            guard model != nil, operation != nil, let prompt, !prompt.isEmpty, prompt.utf8.count <= Self.maxPromptBytes else { throw PassChatGPTError(code: "INVALID_ACTION") }
            body["prompt"] = prompt
        } else if prompt != nil { throw PassChatGPTError(code: "INVALID_ACTION") }
        if let operation { body["operation"] = operation.uuidString.lowercased() }
        var req = URLRequest(url: try connection.endpoint()); req.httpMethod = "POST"; req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer " + connection.token, forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONEncoder().encode(body)
        let session = transport.session
        let data: Data; let response: URLResponse
        do {
#if canImport(Darwin)
            let (bytes, received) = try await session.bytes(for: req)
            guard received.expectedContentLength <= 450_000 else { throw PassChatGPTError(code: "CLI_CONTRACT_UNKNOWN") }
            var bounded = Data(); bounded.reserveCapacity(4096)
            for try await byte in bytes {
                guard bounded.count < 450_000 else { throw PassChatGPTError(code: "CLI_CONTRACT_UNKNOWN") }
                bounded.append(byte)
            }
            data = bounded; response = received
#else
            (data, response) = try await session.data(for: req)
#endif
        } catch let error as PassChatGPTError { throw error }
        catch { try Task.checkCancellation(); throw PassChatGPTError(code: "GATEWAY_UNREACHABLE") }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw PassChatGPTError(code: "GATEWAY_UNREACHABLE") }
        if http.statusCode == 403 { throw PassChatGPTError(code: "PAIRING_DENIED") }
        if http.statusCode == 404 { throw PassChatGPTError(code: "BRIDGE_UPDATE_REQUIRED") }
        guard [200, 409].contains(http.statusCode), data.count <= 450_000,
              let status = try? JSONDecoder().decode(PassChatGPTStatus.self, from: data), status.valid, (status.reply?.utf8.count ?? 0) <= 64_000 else { throw PassChatGPTError(code: "CLI_CONTRACT_UNKNOWN") }
        if http.statusCode == 409 { throw PassChatGPTError(code: status.code) }
        if let operation, action != .cancel, status.operation != operation.uuidString.lowercased() { throw PassChatGPTError(code: "OPERATION_MISMATCH") }
        return status
    }
}
