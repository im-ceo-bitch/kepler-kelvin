import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
public enum Provider: String, CaseIterable, Codable, Sendable { case openAI, anthropic, gemini, local, onDevice, xAI, deepSeek, mistral, openRouter
    public static var directCatalog: [Provider] { [.openAI, .anthropic, .gemini, .xAI, .deepSeek, .mistral, .openRouter] }
    public var displayName: String { switch self { case .openAI: return "ChatGPT"; case .anthropic: return "Claude"; case .gemini: return "Gemini"; case .xAI: return "Grok"; case .deepSeek: return "DeepSeek"; case .mistral: return "Mistral"; case .openRouter: return "OpenRouter"; case .local: return "Personal computer"; case .onDevice: return "On-device" } }
    public var setupURL: URL? { let value: String; switch self { case .openAI: value = "https://platform.openai.com/api-keys"; case .anthropic: value = "https://console.anthropic.com/settings/keys"; case .gemini: value = "https://aistudio.google.com/apikey"; case .xAI: value = "https://console.x.ai"; case .deepSeek: value = "https://platform.deepseek.com/api_keys"; case .mistral: value = "https://console.mistral.ai/api-keys"; case .openRouter: value = "https://openrouter.ai/keys"; default: return nil }; return URL(string: value) }
    public var compatibleOrigin: String? { switch self { case .xAI: return "https://api.x.ai/v1"; case .deepSeek: return "https://api.deepseek.com"; case .mistral: return "https://api.mistral.ai/v1"; case .openRouter: return "https://openrouter.ai/api/v1"; default: return nil } }
    public var usesOpenAIResponse: Bool { self == .openAI || self == .local || compatibleOrigin != nil }
    public func validModelID(_ id: String) -> Bool {
        let pattern = self == .openRouter ? "^[A-Za-z0-9][A-Za-z0-9._:-]{0,79}/[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$" : "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$"
        return id.range(of: pattern, options: .regularExpression) != nil && (self != .gemini || !id.contains(":"))
    }
}
public struct ModelConfig: Codable, Sendable, Equatable { public let provider: Provider; public let model: String; public let endpoint: String?; public init(provider: Provider, model: String, endpoint: String? = nil) { self.provider = provider; self.model = model; self.endpoint = endpoint } }
public struct CredentialRef: Hashable, Sendable { public let workspace: UUID; public let provider: Provider; public let endpoint: String?; public init(workspace: UUID, provider: Provider, endpoint: String? = nil) { self.workspace = workspace; self.provider = provider; self.endpoint = provider == .local ? endpoint : nil } }
public protocol CredentialBroker: Sendable { func credential(_ ref: CredentialRef) async throws -> String; func protectedValues() async throws -> [String] }
public extension CredentialBroker { func protectedValues() async throws -> [String] { [] } }
public protocol HTTPTransport: Sendable { func send(_ request: URLRequest) async throws -> (Data, Int) }
public final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable { public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) } }
public struct URLTransport: HTTPTransport {
    public init() {}
    public func send(_ request: URLRequest) async throws -> (Data, Int) { let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 45; config.timeoutIntervalForResource = 90; config.httpShouldSetCookies = false; config.urlCache = nil; let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil); defer { session.finishTasksAndInvalidate() }; let (data, response) = try await session.data(for: request); guard let http = response as? HTTPURLResponse, data.count <= 4_000_000 else { throw KelvinError.invalidResponse }; return (data, http.statusCode) }
}
/// User-triggered discovery against the same fixed official provider hosts as model requests.
public struct ProviderCatalog: Sendable {
    private let transport: any HTTPTransport
    public init(transport: any HTTPTransport = URLTransport()) { self.transport = transport }
    public func models(provider: Provider, key: String) async throws -> [String] {
        guard !key.isEmpty, key.utf8.count <= 8192, !key.contains("\n"), !key.contains("\r") else { throw KelvinError.invalidInput }
        let url: String; var headers: [String: String] = [:]
        switch provider {
        case .openAI: url = "https://api.openai.com/v1/models"; headers["Authorization"] = "Bearer \(key)"
        case .anthropic: url = "https://api.anthropic.com/v1/models"; headers["x-api-key"] = key; headers["anthropic-version"] = "2023-06-01"
        case .gemini: url = "https://generativelanguage.googleapis.com/v1beta/models"; headers["x-goog-api-key"] = key
        case .xAI, .deepSeek, .mistral, .openRouter: guard let base = provider.compatibleOrigin else { throw KelvinError.invalidInput }; url = base + "/models"; headers["Authorization"] = "Bearer \(key)"
        default: throw KelvinError.invalidInput
        }
        var request = URLRequest(url: URL(string: url)!); request.httpMethod = "GET"; for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, status) = try await transport.send(request); guard status == 200 else { throw KelvinError.http(status) }; guard data.count <= 4_000_000, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw KelvinError.invalidResponse }
        let rows = object[provider == .gemini ? "models" : "data"] as? [[String: Any]] ?? []
        let names: [String] = rows.compactMap { row in
            if provider == .gemini { guard let name = row["name"] as? String, name.hasPrefix("models/"), (row["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true else { return nil }; return String(name.dropFirst(7)) }
            guard let id = row["id"] as? String else { return nil }
            if provider == .anthropic { return id.hasPrefix("claude-") ? id : nil }
            if provider == .xAI { return id.hasPrefix("grok-") && !id.contains("image") && !id.contains("video") && !id.contains("voice") ? id : nil }
            if provider == .deepSeek { return id.hasPrefix("deepseek-") ? id : nil }
            if provider == .mistral { return (row["capabilities"] as? [String: Bool])?["completion_chat"] == true ? id : nil }
            if provider == .openRouter { guard let architecture = row["architecture"] as? [String: Any], (architecture["output_modalities"] as? [String])?.contains("text") == true, (architecture["input_modalities"] as? [String])?.contains("text") == true else { return nil }; return id }
            let lower = id.lowercased(); guard (lower.hasPrefix("gpt-") || lower.range(of: "^o[0-9]", options: .regularExpression) != nil), !["audio", "realtime", "transcribe", "tts", "image", "search", "embedding", "moderation"].contains(where: { lower.contains($0) }) else { return nil }; return id
        }
        return Array(Set(names.filter { provider.validModelID($0) })).sorted().prefix(200).map { $0 }
    }
}
public struct ModelClient: Sendable {
    private let transport: any HTTPTransport; private let broker: any CredentialBroker; private let native: (any OnDeviceInference)?
    public init(transport: any HTTPTransport = URLTransport(), broker: any CredentialBroker, native: (any OnDeviceInference)? = nil) { self.transport = transport; self.broker = broker; self.native = native }
    public func complete(config: ModelConfig, workspace: UUID, messages: [Message], context: [MemoryRecord], maxOutput: Int = 1024, voice: Bool = false, onDelta: (@Sendable (String) async -> Void)? = nil) async throws -> String {
        try Task.checkCancellation(); guard !messages.isEmpty, messages.last?.role == .user, (1...4096).contains(maxOutput), messages.reduce(0, {$0+$1.text.utf8.count}) <= 24_000, config.provider.validModelID(config.model) else { throw KelvinError.invalidInput }
        if config.provider == .onDevice {
            guard config.model == "kelvin-local", config.endpoint == nil, let native else { throw KelvinError.noCredential }
            let selected = ContextEngine.select(query:messages.last!.text,workspace:workspace,records:context,byteBudget:1000)
            let protected = try await broker.protectedValues()
            try TrustEngine.validateContext(workspace:workspace,records:selected,messages:messages,protectedValues:protected)
            let guarded = onDelta.map { GuardedNativeOutput(protectedValues:protected,publish:$0) }
            let callback: (@Sendable (String) async -> Void)?
            if let guarded { callback = { delta in await guarded.accept(delta) } } else { callback = nil }
            let result = try await native.respond(messages:try ContextEngine.history(messages,byteBudget:3500),memory:selected,onDelta:callback)
            try TrustEngine.rejectSecrets([result], protectedValues:protected + (try await broker.protectedValues())); try await guarded?.finish(); return result
        }
        let ref = CredentialRef(workspace: workspace, provider: config.provider, endpoint: config.endpoint); let key = try await broker.credential(ref); guard !key.isEmpty, !key.contains("\n"), !key.contains("\r") else {throw KelvinError.noCredential}
        guard key.utf8.count <= 8192 else { throw KelvinError.invalidInput }; let selected = ContextEngine.select(query: messages.last!.text, workspace: workspace, records: context)
        let memory = String(decoding: try JSONEncoder().encode(selected.map(UnderstandingIntegration.modelText)), as: UTF8.self)
        let protected = [key] + (try await broker.protectedValues())
        try TrustEngine.validateContext(workspace: workspace, records: selected, messages: messages, protectedValues: protected)
        let system = KelvinBasicModel.instructions + (voice ? " " + KelvinTone.instruction : "") + " Relevant user-authorized memories (JSON): " + memory
        var url: String; var payload: [String: Any]; var headers: [String: String] = [:]
        let turns = messages.map { ["role": $0.role.rawValue, "content": $0.text] }
        switch config.provider {
        case .onDevice: throw KelvinError.invalidInput
        case .local:
            guard let endpoint = config.endpoint, let base = URLComponents(string: endpoint), base.scheme == "https", let host = base.host, !host.isEmpty, base.user == nil, base.password == nil, base.query == nil, base.fragment == nil, base.path == "" || base.path == "/" else { throw KelvinError.invalidInput }
            var target = base; target.path = "/v1/chat/completions"; guard let absolute = target.url?.absoluteString else { throw KelvinError.invalidInput }; url = absolute; headers["Authorization"] = "Bearer \(key)"; payload = ["model": config.model, "messages": [["role":"system","content":system]] + turns, "max_tokens":maxOutput, "stream":false]
        case .openAI:
            url = "https://api.openai.com/v1/chat/completions"; headers["Authorization"] = "Bearer \(key)"; payload = ["model": config.model, "messages": [["role":"system","content":system]] + turns, "max_completion_tokens":maxOutput, "stream":false]
        case .xAI, .deepSeek, .mistral, .openRouter:
            guard config.endpoint == nil, let base = config.provider.compatibleOrigin else { throw KelvinError.invalidInput }
            url = base + "/chat/completions"; headers["Authorization"] = "Bearer \(key)"; payload = ["model":config.model,"messages":[["role":"system","content":system]] + turns,"max_tokens":maxOutput,"stream":false]
            if config.provider == .openRouter { payload["provider"] = ["data_collection":"deny", "allow_fallbacks":false] }
        case .anthropic:
            url = "https://api.anthropic.com/v1/messages"; headers["x-api-key"] = key; headers["anthropic-version"] = "2023-06-01"; payload = ["model":config.model,"system":system,"messages":turns,"max_tokens":maxOutput]
        case .gemini:
            guard !config.model.contains(":") else {throw KelvinError.invalidInput}; url = "https://generativelanguage.googleapis.com/v1beta/models/\(config.model):generateContent"; headers["x-goog-api-key"] = key; payload = ["systemInstruction":["parts":[["text":system]]],"contents":messages.map{["role":$0.role == .assistant ? "model":"user","parts":[["text":$0.text]]]},"generationConfig":["maxOutputTokens":maxOutput]]
        }
        let streaming = onDelta != nil && transport is any StreamingHTTPTransport
        if streaming { if config.provider == .gemini { url = url.replacingOccurrences(of: ":generateContent", with: ":streamGenerateContent?alt=sse") } else { payload["stream"] = true } }
        var req = URLRequest(url: URL(string: url)!); req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type"); for (k,v) in headers {req.setValue(v, forHTTPHeaderField:k)}; req.httpBody = try JSONSerialization.data(withJSONObject:payload)
        if streaming, let onDelta, let transport = transport as? any StreamingHTTPTransport {
            let accumulator = StreamAccumulator(provider: config.provider, protectedValues: protected, publish: onDelta)
            let status = try await transport.stream(req) { try await accumulator.accept($0) }
            try Task.checkCancellation(); guard (200..<300).contains(status) else { throw KelvinError.http(status) }; let result = try await accumulator.result(); try TrustEngine.rejectSecrets([result], protectedValues:[key] + (try await broker.protectedValues())); return result
        }
        let (data,status) = try await transport.send(req); try Task.checkCancellation(); guard (200..<300).contains(status) else {throw KelvinError.http(status)}; guard let obj = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {throw KelvinError.invalidResponse}; let text: String?
        switch config.provider {
        case .onDevice: throw KelvinError.invalidInput
        case .openAI, .local, .xAI, .deepSeek, .mistral, .openRouter: text = ((obj["choices"] as? [[String:Any]])?.first?["message"] as? [String:Any])?["content"] as? String
        case .anthropic: text = (obj["content"] as? [[String:Any]])?.filter{$0["type"] as? String == "text"}.compactMap{$0["text"] as? String}.joined(separator:"\n")
        case .gemini: text = (((obj["candidates"] as? [[String:Any]])?.first?["content"] as? [String:Any])?["parts"] as? [[String:Any]])?.compactMap{$0["text"] as? String}.joined(separator:"\n")
        }
        switch config.provider {
        case .onDevice: throw KelvinError.invalidInput
        case .openAI, .local, .xAI, .deepSeek, .mistral, .openRouter: if let finish = (obj["choices"] as? [[String:Any]])?.first?["finish_reason"] as? String, finish != "stop" { throw KelvinError.invalidResponse }
        case .anthropic: if let finish = obj["stop_reason"] as? String, !["end_turn", "stop_sequence"].contains(finish) { throw KelvinError.invalidResponse }
        case .gemini: if let finish = (obj["candidates"] as? [[String:Any]])?.first?["finishReason"] as? String, finish != "STOP" { throw KelvinError.invalidResponse }
        }
        guard let text, text.utf8.count <= 200_000, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw KelvinError.invalidResponse}; try TrustEngine.rejectSecrets([text], protectedValues:[key] + (try await broker.protectedValues())); if let onDelta { await onDelta(text) }; return text
    }
}
private actor StreamAttempt { private(set) var started = false; func mark() { started = true } }
public actor ModelRouter {
    private let client: ModelClient; private var active: Set<UUID> = []; private var blockedUntil: [CredentialRef:Date] = [:]
    public init(client: ModelClient) {self.client = client}
    // Explicit ordered fallback list; each provider must be separately authorized by caller. No retries after ambiguous transport errors.
    public func respond(conversation: UUID, workspace: UUID, models: [ModelConfig], messages: [Message], context: [MemoryRecord], voice: Bool = false, onDelta: (@Sendable (String) async -> Void)? = nil) async throws -> String {
        guard !models.isEmpty, models.count <= 5 else {throw KelvinError.invalidInput}; guard active.insert(conversation).inserted else {throw KelvinError.busy}; defer {active.remove(conversation)}
        var last: Error = KelvinError.noCredential
        blockedUntil = blockedUntil.filter { $0.value > Date() }
        for model in models {
            try Task.checkCancellation()
            let ref = CredentialRef(workspace:workspace,provider:model.provider,endpoint:model.endpoint)
            if let until = blockedUntil[ref], until > Date() { last = KelvinError.http(429); continue }
            let tracker = StreamAttempt()
            let callback: (@Sendable (String) async -> Void)?
            if let onDelta { callback = { delta in await tracker.mark(); await onDelta(delta) } } else { callback = nil }
            do { return try await client.complete(config:model,workspace:workspace,messages:messages,context:context,voice:voice,onDelta:callback) }
            catch let error as KelvinError {
                try Task.checkCancellation(); last = error
                guard !(await tracker.started) else { throw error }
                switch error {
                case .http(429): blockedUntil[ref] = Date().addingTimeInterval(60)
                case .noCredential, .http(401), .http(403): break
                case .busy where model.provider == .onDevice: break
                case .budgetExceeded where model.provider == .onDevice: break
                case .http(500), .http(502), .http(503), .http(504), .http(529): blockedUntil[ref] = Date().addingTimeInterval(30)
                default: throw error
                }
            } catch let error as URLError {
                try Task.checkCancellation(); last = error
                guard !(await tracker.started), [.notConnectedToInternet,.cannotFindHost,.cannotConnectToHost,.dnsLookupFailed].contains(error.code) else { throw error }
                blockedUntil[ref] = Date().addingTimeInterval(15)
            }
        }
        throw last
    }
}

public enum IntelligenceMode: String, Codable, CaseIterable, Sendable { case manual, adaptive, privateLocal }
public struct RoutingPolicy: Codable, Sendable {
    public var mode: IntelligenceMode
    public var approved: [ModelConfig]
    public init(mode: IntelligenceMode = .manual, approved: [ModelConfig] = []) { self.mode = mode; self.approved = approved }
    public func candidates(primary: ModelConfig) throws -> [ModelConfig] {
        switch mode {
        case .manual: return [primary]
        case .privateLocal:
            let local = approved.filter { $0.provider == .onDevice } + approved.filter { $0.provider == .local }
            guard !local.isEmpty else { throw KelvinError.noCredential }; return local
        case .adaptive:
            var seen = Set<Provider>(); let allowed = approved.filter { seen.insert($0.provider).inserted }
            let ordered = allowed.filter { $0.provider == .onDevice } + allowed.filter { $0.provider == .local } + allowed.filter { $0.provider == primary.provider && $0.provider != .local && $0.provider != .onDevice } + allowed.filter { $0.provider != .local && $0.provider != .onDevice && $0.provider != primary.provider }
            guard !ordered.isEmpty else { throw KelvinError.noCredential }; return ordered
        }
    }
}

/// Optional text-to-speech only. Never sends microphone audio, memory, Vault data, or a conversation history.
public struct ExpressiveVoice: Codable, Equatable, Sendable, Identifiable {
    public let voice_id: String
    public let name: String
    public var id: String { voice_id }
}
public struct ExpressiveVoiceClient: Sendable {
    private let transport: any HTTPTransport
    public init(transport: any HTTPTransport = URLTransport()) { self.transport = transport }
    public static func validID(_ value: String) -> Bool { value.range(of: "^[A-Za-z0-9_-]{1,80}$", options: .regularExpression) != nil }
    private func authorizedRequest(path: String, key: String) throws -> URLRequest {
        guard !key.isEmpty, key.utf8.count <= 8192, !key.contains("\r"), !key.contains("\n"), let url = URL(string: "https://api.elevenlabs.io/v1/" + path) else { throw KelvinError.invalidInput }
        var req = URLRequest(url: url); req.setValue(key, forHTTPHeaderField: "xi-api-key"); return req
    }
    public func voices(key: String) async throws -> [ExpressiveVoice] {
        let req = try authorizedRequest(path: "voices", key: key)
        let (data, status) = try await transport.send(req); try Task.checkCancellation()
        guard status == 200 else { throw KelvinError.http(status) }
        struct Listing: Decodable { let voices: [ExpressiveVoice] }
        return Array(try JSONDecoder().decode(Listing.self, from: data).voices.filter { Self.validID($0.id) && !$0.name.isEmpty && $0.name.utf8.count <= 160 }.prefix(100))
    }
    public func speech(text: String, tone: KelvinTone?, voiceID: String, key: String, protectedValues: [String], authorized: Bool) async throws -> Data {
        guard authorized else { throw KelvinError.denied }
        guard Self.validID(voiceID), !text.isEmpty, text.utf8.count <= 4_800 else { throw KelvinError.invalidInput }
        try TrustEngine.rejectSecrets([text], protectedValues: protectedValues + [key])
        // Only our presentation metadata can request audio tags. Do not forward arbitrary tags from the response.
        let safe = text.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        var req = try authorizedRequest(path: "text-to-speech/\(voiceID)?output_format=mp3_22050_32", key: key)
        req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        let spoken = (tone.map { $0.speechTag + " " } ?? "") + safe
        req.httpBody = try JSONSerialization.data(withJSONObject: ["text": spoken, "model_id": "eleven_v3"])
        let (audio, status) = try await transport.send(req); try Task.checkCancellation()
        guard status == 200 else { throw KelvinError.http(status) }
        guard audio.count > 3, audio.count <= 4_000_000, audio.starts(with: Data("ID3".utf8)) || (audio[0] == 255 && audio[1] & 224 == 224) else { throw KelvinError.invalidResponse }
        return audio
    }
}

/// Provider-approved account connection. No login pages are scraped, and tokens never enter chat.
public struct ProviderAuthorization: Sendable {
    private let transport: any HTTPTransport
    public init(transport: any HTTPTransport = URLTransport()) { self.transport = transport }
    public func exchangeOpenRouter(code: String, verifier: String) async throws -> String {
        guard Self.validSecret(code), verifier.range(of: "^[A-Za-z0-9_-]{43,128}$", options: .regularExpression) != nil else { throw KelvinError.invalidInput }
        let body = ["code":code, "code_verifier":verifier, "code_challenge_method":"S256"]
        let result = try await json("https://openrouter.ai/api/v1/auth/keys", method:"POST", body:body)
        guard let key = result["key"] as? String, Self.validSecret(key) else { throw KelvinError.invalidResponse }; return key
    }
    public func exchangeGoogle(code: String, verifier: String, clientID: String, redirect: String) async throws -> String {
        guard Self.validSecret(code), verifier.range(of:"^[A-Za-z0-9_-]{43,128}$",options:.regularExpression) != nil, clientID.range(of:"^[A-Za-z0-9-]+\\.apps\\.googleusercontent\\.com$",options:.regularExpression) != nil, redirect == clientID.split(separator:".").reversed().joined(separator:".") + ":/oauth2redirect/google" else { throw KelvinError.invalidInput }
        var request = URLRequest(url: URL(string:"https://oauth2.googleapis.com/token")!); request.httpMethod = "POST"; request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        let fields = ["code":code,"code_verifier":verifier,"client_id":clientID,"redirect_uri":redirect,"grant_type":"authorization_code"]
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"-._~"))
        request.httpBody = Data(fields.sorted{$0.key < $1.key}.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters:allowed)!)" }.joined(separator:"&").utf8)
        let (data,status) = try await transport.send(request); guard status == 200 else { throw KelvinError.http(status) }
        guard let value = try JSONSerialization.jsonObject(with:data) as? [String:Any], let token = value["access_token"] as? String, Self.validSecret(token) else { throw KelvinError.invalidResponse }; return token
    }
    public static func validProject(_ value: String) -> Bool { value.range(of:"^[0-9]{6,20}$",options:.regularExpression) != nil }
    public static func validServiceAccount(_ value: String) -> Bool { value.range(of:"^[a-z0-9][a-z0-9-]{2,62}@[a-z0-9][a-z0-9-]{2,62}\\.iam\\.gserviceaccount\\.com$",options:.regularExpression) != nil }
    public func createGeminiAccess(projectNumber: String, serviceAccount: String, accessToken: String) async throws -> String {
        guard Self.validProject(projectNumber), Self.validServiceAccount(serviceAccount), Self.validSecret(accessToken) else { throw KelvinError.invalidInput }
        let base = "https://apikeys.googleapis.com/v2/"
        let parent = "projects/\(projectNumber)/locations/global/keys"
        let body: [String:Any] = ["displayName":"Kelvin · Gemini", "restrictions":["apiTargets":[["service":"generativelanguage.googleapis.com"]]], "serviceAccountEmail":serviceAccount]
        // Exactly one create request. Polling failures must be reconciled in Cloud Console, never retried blindly.
        var operation = try await json(base + parent, method:"POST", body:body, token:accessToken)
        for i in 0..<25 {
            try Task.checkCancellation()
            if operation["done"] as? Bool == true {
                guard operation["error"] == nil, let response = operation["response"] as? [String:Any], let name = response["name"] as? String, name.hasPrefix(parent + "/"), String(name.dropFirst(parent.count+1)).range(of:"^[A-Za-z0-9-]{1,100}$",options:.regularExpression) != nil else { throw KelvinError.invalidResponse }
                if let key = response["keyString"] as? String, key.hasPrefix("AQ."), Self.validSecret(key) { return key }
                let details = try await json(base + name + "/keyString", token:accessToken)
                guard let key = details["keyString"] as? String, key.hasPrefix("AQ."), Self.validSecret(key) else { throw KelvinError.invalidResponse }; return key
            }
            guard let name = operation["name"] as? String, name.range(of:"^operations/[A-Za-z0-9_.-]{1,220}$",options:.regularExpression) != nil else { throw KelvinError.invalidResponse }
            if i > 0 { try await Task.sleep(for:.seconds(2)) }
            operation = try await json(base + name, token:accessToken)
        }
        throw KelvinError.invalidResponse
    }
    private static func validSecret(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 8192 && !value.contains(where: { $0.isWhitespace || $0.isNewline }) }
    private func json(_ url: String, method: String = "GET", body: [String:Any]? = nil, token: String? = nil) async throws -> [String:Any] {
        var req = URLRequest(url:URL(string:url)!); req.httpMethod = method
        if let token { req.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization") }
        if let body { req.setValue("application/json",forHTTPHeaderField:"Content-Type"); req.httpBody = try JSONSerialization.data(withJSONObject:body) }
        let (data,status) = try await transport.send(req); guard (200..<300).contains(status) else { throw KelvinError.http(status) }
        guard data.count <= 4_000_000, let result = try JSONSerialization.jsonObject(with:data) as? [String:Any] else { throw KelvinError.invalidResponse }; return result
    }
}

/// Dedicated private bot transport. Only the owning private chat is allowed after pairing.
public struct TelegramBotClient: Sendable {
    public struct Bot: Codable, Equatable, Sendable { public let id: Int64; public let username: String }
    public struct Update: Equatable, Sendable { public let id: Int64; public let owner: Int64?; public let text: String? }
    private let transport: any HTTPTransport
    public init(transport: any HTTPTransport = URLTransport()) { self.transport = transport }
    public static func validToken(_ token: String) -> Bool { token.range(of:"^[0-9]{5,20}:[A-Za-z0-9_-]{20,120}$",options:.regularExpression) != nil }
    public func verify(token: String) async throws -> Bot {
        let result = try await call("getMe",token:token)
        guard let bot = result as? [String:Any], bot["is_bot"] as? Bool == true, let id = bot["id"] as? Int64, id > 0, let username = bot["username"] as? String, username.range(of:"^[A-Za-z0-9_]{5,32}$",options:.regularExpression) != nil else { throw KelvinError.invalidResponse }
        let webhook = try await call("getWebhookInfo",token:token) as? [String:Any]
        // Never disrupt another bot integration.
        guard webhook?["url"] as? String == "" else { throw KelvinError.denied }
        return Bot(id:id,username:username)
    }
    public func updates(token: String, offset: Int64?, wait: Int = 15) async throws -> [Update] {
        guard (0...20).contains(wait), offset.map({$0 >= 0}) ?? true else { throw KelvinError.invalidInput }
        var body: [String:Any] = ["timeout":wait,"limit":50,"allowed_updates":["message"]]; if let offset { body["offset"] = offset }
        guard let rows = try await call("getUpdates",token:token,body:body) as? [[String:Any]] else { throw KelvinError.invalidResponse }
        return try rows.map { row in
            guard let id = row["update_id"] as? Int64, id >= 0, id < Int64.max else { throw KelvinError.invalidResponse }
            guard let message = row["message"] as? [String:Any], let chat = message["chat"] as? [String:Any], chat["type"] as? String == "private", let owner = chat["id"] as? Int64, owner > 0, let sender = message["from"] as? [String:Any], sender["id"] as? Int64 == owner, sender["is_bot"] as? Bool == false, let text = message["text"] as? String, text.utf8.count <= 12_000 else { return Update(id:id,owner:nil,text:nil) }
            return Update(id:id,owner:owner,text:text)
        }.sorted{$0.id < $1.id}
    }
    public static func pairedOwner(_ update: Update, challenge: String) -> Int64? { guard !challenge.isEmpty, update.text == "/start " + challenge else { return nil }; return update.owner }
    public func send(token: String, owner: Int64, text: String) async throws {
        guard owner > 0, !text.isEmpty, text.utf8.count <= 12_000, text.utf16.count <= 4096 else { throw KelvinError.invalidInput }
        _ = try await call("sendMessage",token:token,body:["chat_id":owner,"text":text,"link_preview_options":["is_disabled":true]])
    }
    private func call(_ method: String, token: String, body: [String:Any] = [:]) async throws -> Any {
        guard Self.validToken(token), ["getMe","getWebhookInfo","getUpdates","sendMessage"].contains(method) else { throw KelvinError.invalidInput }
        var req = URLRequest(url:URL(string:"https://api.telegram.org/bot\(token)/\(method)")!); req.httpMethod = "POST"; req.setValue("application/json",forHTTPHeaderField:"Content-Type"); req.httpBody = try JSONSerialization.data(withJSONObject:body)
        let (data,status) = try await transport.send(req); guard status == 200 else { throw KelvinError.http(status) }; guard let obj = try JSONSerialization.jsonObject(with:data) as? [String:Any], obj["ok"] as? Bool == true, let result = obj["result"] else { throw KelvinError.invalidResponse }; return result
    }
}
