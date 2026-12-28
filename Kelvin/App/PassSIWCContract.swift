import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Public mobile OAuth client configuration. Never contains a client secret or gateway token.
struct PassSIWCConfiguration: Equatable, Sendable {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    let clientID: String
    let redirect: URL
    static let dynamicClient = "dynamic_agent_client"
    static func issuedID(_ value: String) -> Bool {
        value.range(of: "^oaiapp_[A-Za-z0-9_-]{1,160}$", options: .regularExpression) != nil
    }
    init(clientID: String, redirect: String) throws {
        guard let c = URLComponents(string: redirect), let host = c.host,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              let url = c.url else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        let loopback = c.scheme == "http" && host == "127.0.0.1" && c.path == "/auth/callback" && c.port.map { (1...65535).contains($0) } == true
        let registered = c.scheme == "https" && host.contains(".") && host != "localhost" && c.port == nil && !c.path.isEmpty && c.path != "/"
        guard (loopback && (clientID == Self.dynamicClient || Self.issuedID(clientID))) || (registered && Self.issuedID(clientID)) else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        self.clientID = clientID; self.redirect = url
    }
    static func loopback(port: UInt16, clientID: String = dynamicClient) throws -> Self {
        try Self(clientID:clientID, redirect:"http://127.0.0.1:\(port)/auth/callback")
    }
    func authorizationURL(state: String, nonce: String, challenge: String, hostID: String, idTokenHint: String? = nil, requestConsent: Bool = false) throws -> URL {
        var c = URLComponents(); c.scheme = "https"; c.host = "auth.openai.com"; c.path = "/api/accounts/authorize"
        var query = ["client_id":clientID,"redirect_uri":redirect.absoluteString,"response_type":"code","scope":Self.scope,"resource":Self.resource,"state":state,"nonce":nonce,"code_challenge":challenge,"code_challenge_method":"S256","ext_agent_host_id":hostID]
        if clientID == Self.dynamicClient { query["agent_name_hint"] = "Kelvin" }
        else {
            if let idTokenHint { query["id_token_hint"] = idTokenHint }
            // Explicitly enabling previously declined plan usage needs consent again.
            // Regular reconnect never forces a consent screen.
            if requestConsent { query["prompt"] = "consent" }
        }
        c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name:$0.key,value:$0.value) }
        guard let url = c.url else { throw PassChatGPTError(code:"INVALID_ACTION") }; return url
    }
    func registration(from callback: URL, state: String) throws -> (code: String, clientID: String) {
        guard let a = URLComponents(url: callback, resolvingAgainstBaseURL: false), let b = URLComponents(url: redirect, resolvingAgainstBaseURL: false),
              a.scheme == b.scheme, a.host == b.host, a.port == b.port, a.percentEncodedPath == b.percentEncodedPath,
              a.fragment == nil, a.user == nil, a.password == nil, let items = a.queryItems else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        func one(_ key:String) -> String? { let matches = items.filter { $0.name == key }; return matches.count == 1 ? matches[0].value : nil }
        guard !state.isEmpty, one("state") == state, Set(items.map(\.name)).count == items.count else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        if let issuer = one("iss"), issuer != Self.issuer { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        if items.contains(where: {$0.name == "error"}) {
            let code = one("error")
            if code == "access_denied" { throw PassChatGPTError(code:"AUTH_CANCELLED") }
            if code == "invalid_client" || code == "unauthorized_client" { throw PassChatGPTError(code:"CLIENT_CONFIGURATION_REQUIRED") }
            throw PassChatGPTError(code:"OAUTH_REQUEST_FAILED", diagnostic:["OAUTH_CALLBACK", PassSIWCDiagnostics.safeCode(code)].compactMap { $0 }.joined(separator:" · "))
        }
        let issued = one("client_id") ?? clientID
        guard Self.issuedID(issued), clientID == Self.dynamicClient || issued == clientID,
              let code = one("code"), !code.isEmpty, code.utf8.count <= 8192, !code.unicodeScalars.contains(where: {CharacterSet.controlCharacters.contains($0)}) else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        return (code,issued)
    }
    func code(from callback: URL, state: String) throws -> String { try registration(from:callback,state:state).code }
    /// Correlate a malformed response with this attempt without accepting its code.
    func matchesAttempt(_ callback: URL, state: String) -> Bool {
        guard !state.isEmpty, let a = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              let b = URLComponents(url: redirect, resolvingAgainstBaseURL: false),
              a.scheme == b.scheme, a.host == b.host, a.port == b.port, a.percentEncodedPath == b.percentEncodedPath,
              a.user == nil, a.password == nil, a.fragment == nil else { return false }
        let states = (a.queryItems ?? []).filter { $0.name == "state" }
        return states.count == 1 && states[0].value == state
    }

    /// Only accept a browser GET to this attempt's exact loopback callback; no arbitrary proxying.
    func httpCallback(_ data: Data) throws -> URL {
        guard data.count <= 32768, let text=String(data:data,encoding:.utf8), let end=text.range(of:"\r\n\r\n"), end.upperBound == text.endIndex else {throw PassChatGPTError(code:"INVALID_CALLBACK")}
        let lines=text[..<end.lowerBound].components(separatedBy:"\r\n")
        let parts=lines.first?.split(separator:" ",omittingEmptySubsequences:false) ?? []
        guard parts.count==3,parts[0]=="GET",parts[2]=="HTTP/1.1" || parts[2]=="HTTP/1.0",parts[1].hasPrefix("/auth/callback?"),let port=redirect.port else {throw PassChatGPTError(code:"INVALID_CALLBACK")}
        let hosts=lines.dropFirst().filter{$0.lowercased().hasPrefix("host:")}
        guard hosts.count==1,hosts[0].dropFirst(5).trimmingCharacters(in:.whitespaces)=="127.0.0.1:\(port)",let url=URL(string:"http://127.0.0.1:\(port)"+String(parts[1])),url.fragment==nil else {throw PassChatGPTError(code:"INVALID_CALLBACK")}
        return url
    }
    static func hasPlanScope(_ scope: String) -> Bool {
        let values = Set(scope.split(whereSeparator: \.isWhitespace).map(String.init))
        return ["resource.invoke","chatgpt.tokens.use.direct","offline_access"].allSatisfy { values.contains($0) }
    }
    static func form(_ values: [String:String]) -> Data {
        let safe = CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(values.sorted {$0.key < $1.key}.map { $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters:safe) ?? "") }.joined(separator:"&").utf8)
    }
    static func base64URL(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"") }
    static func decodeBase64(_ value: String) -> Data? {
        guard !value.isEmpty, value.range(of:"^[A-Za-z0-9_-]+$",options:.regularExpression) != nil, value.count % 4 != 1 else { return nil }
        return Data(base64Encoded:value.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/") + String(repeating:"=",count:(4-value.count%4)%4))
    }
    // The account catalog owns eligibility and order. Ignore malformed individual
    // rows, as OpenClaw does, but never invent models or accept a different envelope.
    static func models(_ data: Data) throws -> [String] {
        func invalid(_ reason: String) -> PassChatGPTError {
            PassChatGPTError(code:"INVALID_SERVER_RESPONSE", diagnostic:"MODEL_CATALOG · HTTP 200 · " + reason)
        }
        guard !data.isEmpty else { throw invalid("EMPTY_BODY") }
        guard let json = try? JSONSerialization.jsonObject(with:data) else { throw invalid("INVALID_JSON") }
        guard let root = json as? [String:Any] else { throw invalid("INVALID_ENVELOPE") }
        guard let rows = root["models"] as? [Any] else {
            throw invalid(root["models"] != nil ? "MODELS_NOT_ARRAY" : (root["data"] is [Any] ? "UNEXPECTED_DATA_ENVELOPE" : "MODELS_MISSING"))
        }
        var seen = Set<String>()
        var result = [String]()
        for row in rows {
            guard let record = row as? [String:Any], record["visibility"] as? String == "list",
                  let raw = record["slug"] as? String else { continue }
            let model = "openai/" + raw.trimmingCharacters(in:.whitespacesAndNewlines)
            guard PassChatGPTStatus.validModel(model), seen.insert(model).inserted else { continue }
            result.append(model)
            if result.count == 80 { break }
        }
        return result
    }
    // Optional provider-advertised context capacity. Missing or ambiguous metadata is unknown.
    // The subscription endpoint is not assumed to provide this field on every account.
    static func contextLimits(_ data: Data, eligible: [String]) -> [String: Int] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let rows = root["models"] as? [[String: Any]] else { return [:] }
        let allowed = Set(eligible); var limits: [String: Int] = [:]; var seen = Set<String>(); var ambiguous = Set<String>()
        for row in rows {
            guard row["visibility"] as? String == "list", let slug = row["slug"] as? String else { continue }
            let model = "openai/" + slug.trimmingCharacters(in: .whitespacesAndNewlines)
            guard allowed.contains(model) else { continue }
            guard seen.insert(model).inserted else { ambiguous.insert(model); continue }
            if let count = row["context_window"] as? Int, (4096...2_000_000).contains(count) { limits[model] = count }
        }
        for model in ambiguous { limits.removeValue(forKey: model) }
        return limits
    }
    static func rsaPKCS1(modulus: Data, exponent: Data) -> Data? {
        func length(_ n:Int) -> Data { if n < 128 {return Data([UInt8(n)])}; var x=n; var b=[UInt8](); while x>0 {b.insert(UInt8(x&255),at:0);x >>= 8};return Data([0x80|UInt8(b.count)]+b) }
        func integer(_ data:Data)->Data { var b=Array(data.drop(while:{$0==0})); if b.isEmpty {b=[0]}; if b[0]&0x80 != 0 {b.insert(0,at:0)}; return Data([2])+length(b.count)+Data(b) }
        let m=Array(modulus.drop(while:{$0==0})); let e=Array(exponent.drop(while:{$0==0})); guard (256...1024).contains(m.count), m.count>256 || m[0]&0x80 != 0, (1...4).contains(e.count) else {return nil}
        let exp=e.reduce(UInt64(0)) {($0<<8)|UInt64($1)}; guard exp>=3, exp<=2147483647, exp%2==1 else{return nil}
        let body=integer(Data(m))+integer(Data(e));return Data([0x30])+length(body.count)+body
    }
}

struct PassResponseInfo: Sendable {
    var model: String? = nil
    var citations: [PassCitation] = []
    var searched = false
}
struct PassCitation: Sendable, Equatable { let title: String; let url: String }
enum PassResponseEvent: Sendable { case text(String), thinking, webSearch, completed(PassResponseInfo) }
final class PassResponseCapture: @unchecked Sendable {
    private let lock = NSLock(); private var info = PassResponseInfo()
    func receive(_ event: PassResponseEvent) { if case .completed(let value) = event { lock.lock(); info = value; lock.unlock() } }
    func snapshot() -> PassResponseInfo { lock.lock(); defer { lock.unlock() }; return info }
}
/// Consumes actual Responses SSE events; a truncated response is never a valid vault command.
struct PassSIWCResponseParser {
    private(set) var text = ""
    private(set) var completed = false
    private(set) var info = PassResponseInfo()
    private var lines: [String] = []
    private var eventName: String?
    private var bytes = 0
    private var rawBytes = 0
    private var pending = Data()
    private var afterCR = false
    private var firstLine = true
    private var requireFramingEvidence = false
    private var sawFraming = false

    init() {}
    init(contentType: String?) throws {
        try Self.validateContentType(contentType)
        requireFramingEvidence = Self.mediaType(contentType) == nil
    }

    static func invalid(_ reason: String) -> PassChatGPTError {
        PassChatGPTError(code:"INVALID_MODEL_RESPONSE", diagnostic:"MODEL_RESPONSE · HTTP 200 · " + reason)
    }
    private static func mediaType(_ value: String?) -> String? {
        guard let media = value?.split(separator:";", maxSplits:1, omittingEmptySubsequences:false).first?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased(), !media.isEmpty else { return nil }
        return media
    }
    static func validateContentType(_ value: String?) throws {
        // Missing metadata is not a protocol failure by itself. The byte parser
        // still requires valid SSE framing, a completed event and nonempty text.
        guard let media = mediaType(value) else { return }
        guard media == "text/event-stream" else {
            let reason = media == "application/json" ? "UNEXPECTED_JSON" : media == "text/html" ? "UNEXPECTED_HTML" : "UNEXPECTED_CONTENT_TYPE"
            throw invalid(reason)
        }
    }
    // Parse the actual wire framing, including CRLF, LF, CR and split UTF-8.
    mutating func feed(_ byte: UInt8) throws {
        rawBytes += 1; guard rawBytes <= 2_000_000 else {throw Self.invalid("STREAM_TOO_LARGE")}
        if afterCR {afterCR=false; if byte==10 {return}}
        if byte==13 || byte==10 {
            try consumePending(); afterCR = byte==13
        } else {pending.append(byte)}
    }
    private mutating func consumePending() throws {
        guard let value=String(data:pending,encoding:.utf8) else {throw Self.invalid("INVALID_UTF8")}
        pending.removeAll(keepingCapacity:true)
        try line(value)
    }
    mutating func line(_ raw: String) throws {
        bytes += raw.utf8.count + 1; guard bytes <= 2_000_000 else {throw Self.invalid("STREAM_TOO_LARGE")}
        var line=raw
        if firstLine {firstLine=false; if line.hasPrefix("\u{FEFF}"){line.removeFirst()}}
        if line.isEmpty { try flush(); return }
        if requireFramingEvidence && !sawFraming {
            // On a headerless response, fail closed on a non-SSE first line.
            // Do not echo the response body in diagnostics.
            if line.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { return }
            let field = line.split(separator:":",maxSplits:1,omittingEmptySubsequences:false).first.map(String.init) ?? ""
            if line.hasPrefix(":") || ["data", "event", "id", "retry"].contains(field) {
                sawFraming = true
            } else {
                let prefix = line.trimmingCharacters(in:.whitespacesAndNewlines)
                let reason = prefix.hasPrefix("<") ? "HEADERLESS_HTML" : prefix.hasPrefix("{") || prefix.hasPrefix("[") ? "HEADERLESS_JSON" : "HEADERLESS_NOT_SSE"
                throw Self.invalid(reason)
            }
        }
        if line.hasPrefix(":") {return}
        let fields=line.split(separator:":",maxSplits:1,omittingEmptySubsequences:false)
        guard let field=fields.first else{return}
        let rest=fields.count==2 ? fields[1] : ""
        let value=String(rest.first == " " ? rest.dropFirst() : rest)
        if field=="data" {lines.append(value)}
        else if field=="event" {eventName=value}
    }
    private mutating func collectCitation(_ annotation: [String: Any]) {
        guard annotation["type"] as? String == "url_citation", let raw = annotation["url"] as? String, raw.utf8.count <= 2048, let url = URLComponents(string: raw), url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return }
        let title = (annotation["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? host
        if info.citations.count < 32 && !info.citations.contains(where: { $0.url == raw }) { info.citations.append(PassCitation(title: String(title.prefix(250)), url: raw)) }
    }
    private mutating func flush() throws {
        let name=eventName;eventName=nil
        guard !lines.isEmpty else {return}; let data=lines.joined(separator:"\n"); lines=[]
        if data == "[DONE]" {return}
        guard !completed else {throw Self.invalid("EVENT_AFTER_COMPLETION")}
        guard let event=(try? JSONSerialization.jsonObject(with:Data(data.utf8))) as? [String:Any] else {throw Self.invalid("INVALID_EVENT_JSON")}
        guard let type=event["type"] as? String ?? name, !type.isEmpty else {throw Self.invalid("MISSING_EVENT_TYPE")}
        if let name, name != "message", name != type {throw Self.invalid("EVENT_TYPE_MISMATCH")}
        switch type {
        case "response.output_text.delta":
            guard let delta=event["delta"] as? String else {throw Self.invalid("INVALID_TEXT_DELTA")}
            guard text.utf8.count+delta.utf8.count<=64_000 else {throw Self.invalid("TEXT_TOO_LARGE")};text += delta
        case "response.output_text.annotation.added":
            if let annotation = event["annotation"] as? [String: Any] { collectCitation(annotation) }
        case "response.web_search_call.in_progress", "response.web_search_call.searching", "response.web_search_call.completed":
            info.searched = true
        case "response.completed":
            guard let response=event["response"] as? [String:Any] else {throw Self.invalid("MISSING_FINAL_RESPONSE")}
            if let status=response["status"], (status as? String) != "completed", !(status is NSNull) {throw Self.invalid("UNEXPECTED_FINAL_STATUS")}
            guard response["error"] == nil || response["error"] is NSNull else {throw Self.invalid("FINAL_RESPONSE_HAS_ERROR")}
            if let model = response["model"] as? String, model.utf8.count <= 128 { info.model = model }
            // The terminal event can carry the authoritative text even when no deltas arrived.
            if let output=response["output"] as? [[String:Any]] {
                if output.contains(where: { $0["type"] as? String == "web_search_call" && $0["status"] as? String == "completed" }) { info.searched = true }
                var final=""
                for item in output where item["type"] as? String == "message" && item["role"] as? String == "assistant" {
                    for part in item["content"] as? [[String:Any]] ?? [] where part["type"] as? String == "output_text" {
                        for annotation in part["annotations"] as? [[String: Any]] ?? [] { collectCitation(annotation) }
                        guard let value=part["text"] as? String else {throw Self.invalid("INVALID_FINAL_TEXT")}
                        guard final.utf8.count+value.utf8.count<=64_000 else {throw Self.invalid("TEXT_TOO_LARGE")};final += value
                    }
                }
                if !final.isEmpty {text=final}
            }
            completed=true
        case "response.failed", "response.incomplete", "error":
            let response=event["response"] as? [String:Any]
            let error=(response?["error"] as? [String:Any]) ?? (event["error"] as? [String:Any])
            let incomplete=response?["incomplete_details"] as? [String:Any]
            let code=(error?["code"] as? String) ?? (event["code"] as? String) ?? (incomplete?["reason"] as? String)
            let local: String
            switch code {
            case "subscription_sharing_usage_limit_exceeded", "rate_limit_exceeded", "usage_limit_reached": local="USAGE_LIMIT"
            case "subscription_sharing_user_not_eligible", "subscription_sharing_route_not_supported", "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context": local="PLAN_ACCESS_DENIED"
            case "subscription_sharing_invalid_user", "token_expired": local="AUTH_EXPIRED"
            case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": local="TEMPORARY_UNAVAILABLE"
            case "subscription_sharing_unsupported_capability": local="UNSUPPORTED_CAPABILITY"
            default: local="INVALID_MODEL_RESPONSE"
            }
            throw PassChatGPTError(code:local, diagnostic:["MODEL_RESPONSE", "HTTP 200", type=="response.failed" ? "STREAM_FAILED" : type=="response.incomplete" ? "STREAM_INCOMPLETE" : "STREAM_ERROR", PassSIWCDiagnostics.safeCode(code)].compactMap{$0}.joined(separator:" · "))
        default: break
        }
    }
    mutating func finish() throws -> String {
        if !pending.isEmpty {try consumePending()}
        try flush()
        if requireFramingEvidence && !sawFraming { throw Self.invalid("HEADERLESS_EMPTY_BODY") }
        guard completed else {throw Self.invalid("MISSING_COMPLETION")}
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw Self.invalid("EMPTY_OUTPUT_TEXT")}
        return text
    }
}

/// Only structured, bounded error codes are shown. Never display server messages,
/// request bodies, URLs, headers, authorization codes, or token values.
enum PassSIWCDiagnostics {
    enum Stage: String { case browser = "OAUTH_CALLBACK", keychain = "KEYCHAIN_SAVE", tokenExchange = "TOKEN_EXCHANGE", refresh = "TOKEN_REFRESH", identity = "ID_TOKEN", catalog = "MODEL_CATALOG", inference = "MODEL_RESPONSE", registration = "REGISTRATION", revocation = "REVOCATION" }
    static func safeCode(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 64,
              value.range(of: "^[a-zA-Z][a-zA-Z0-9_-]{0,63}$", options: .regularExpression) != nil,
              !["sk-", "eyj", "oaiapp_", "bearer", "ghp_", "github_pat_", "sess-"].contains(where: { value.lowercased().hasPrefix($0) }) else { return nil }
        // Error codes are identifiers, not opaque high-entropy strings. Require words.
        guard value.range(of: "^[A-Za-z]+(?:[_-][A-Za-z]+[0-9]{0,4})*$", options: .regularExpression) != nil else { return nil }
        return value
    }
    static func serverCode(_ data: Data) -> String? {
        guard data.count <= 16_384, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let nested = object["error"] as? [String: Any]
        return safeCode(nested?["code"] as? String) ?? safeCode(object["error"] as? String) ?? safeCode(nested?["type"] as? String) ?? safeCode(object["code"] as? String)
    }
    static func terminalRefreshCode(_ code: String?) -> Bool {
        guard let code else { return false }
        return ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"].contains(code)
    }
    static func http(_ stage: Stage, status: Int, body: Data) -> PassChatGPTError {
        let remote = serverCode(body)
        let code: String
        if stage == .refresh && terminalRefreshCode(remote) { code = "AUTH_EXPIRED" }
        else if remote == "invalid_client" || remote == "unauthorized_client" { code = "CLIENT_CONFIGURATION_REQUIRED" }
        else if stage == .tokenExchange && remote == "invalid_grant" { code = "AUTH_CODE_EXPIRED" }
        else if remote == "subscription_sharing_usage_limit_exceeded" { code = "USAGE_LIMIT" }
        else if remote == "subscription_sharing_invalid_user" || remote == "token_expired" { code = "AUTH_EXPIRED" }
        else if ["subscription_sharing_user_not_eligible", "subscription_sharing_route_not_supported", "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context"].contains(remote ?? "") { code = "PLAN_ACCESS_DENIED" }
        else if status == 401 { code = stage == .catalog || stage == .inference || stage == .refresh ? "AUTH_EXPIRED" : "OAUTH_REQUEST_FAILED" }
        else if remote == "subscription_sharing_unsupported_capability" { code = "UNSUPPORTED_CAPABILITY" }
        else if status == 503 || status == 502 || status == 504 || remote == "subscription_sharing_usage_unavailable" || remote == "subscription_sharing_user_unavailable" { code = "TEMPORARY_UNAVAILABLE" }
        else if status == 429 { code = "USAGE_LIMIT" }
        else if status == 403 { code = "PLAN_ACCESS_DENIED" }
        else { code = stage == .inference ? "INVALID_MODEL_RESPONSE" : "OAUTH_REQUEST_FAILED" }
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let parameter = safeCode((object?["error"] as? [String: Any])?["param"] as? String).map { "PARAM_" + $0 }
        let shape = remote == nil && object?["detail"] != nil ? "DETAIL_BODY" : nil
        return PassChatGPTError(code: code, diagnostic: [stage.rawValue, "HTTP \(status)", remote, parameter, shape].compactMap { $0 }.joined(separator: " · "))
    }
    static func local(_ stage: Stage, _ error: Error) -> PassChatGPTError {
        if let known = error as? PassChatGPTError { return PassChatGPTError(code: known.code, diagnostic: known.diagnostic ?? stage.rawValue + " · " + known.code) }
        if let network = error as? URLError { return PassChatGPTError(code: "NETWORK_FAILURE", diagnostic: stage.rawValue + " · URLSession \(network.code.rawValue)") }
        return PassChatGPTError(code: "INVALID_SERVER_RESPONSE", diagnostic: stage.rawValue + " · INVALID_SERVER_RESPONSE")
    }
}

/// Bounded streaming transport. Uses the same Foundation data-task delegate on iOS
/// and in the local HTTP integration tests; no credential or response body is logged.
final class PassSIWCInferenceTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false
    // All fields below are owned by the serial URLSession delegate queue after start.
    private var continuation: CheckedContinuation<String, Error>?
    private var parser: PassSIWCResponseParser?
    private var failure: PassChatGPTError?
    private var status: Int?
    private var received = 0
    private var errorData = Data()
    private var requestID: String?
    private var clientID = ""
    private var media = "unknown"
    private var onEvent: (@Sendable (PassResponseEvent) -> Void)?
    private var nextEmission = DispatchTime(uptimeNanoseconds: 1)
    private var flushScheduled = false
    private var lastText = ""
    private var sentSearch = false

    static func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpCookieStorage = nil; c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil; c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 45; c.timeoutIntervalForResource = 120
        return c
    }
    static func request(prompt: String, model: String, access: String, webSearch: Bool = false) throws -> URLRequest {
        guard PassChatGPTStatus.validModel(model), !prompt.isEmpty, prompt.utf8.count <= 262_144, !access.isEmpty else { throw PassChatGPTError(code:"INVALID_ACTION") }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("kelvin-" + UUID().uuidString.lowercased(), forHTTPHeaderField: "X-Client-Request-Id")
        var payload: [String: Any] = ["model":String(model.dropFirst(7)),"input":[["role":"user","content":prompt]],"store":false,"stream":true]
        if webSearch { payload["tools"] = [["type": "web_search"]]; payload["tool_choice"] = ["type": "web_search"] }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return request
    }
    static func execute(_ request: URLRequest, configuration: URLSessionConfiguration = configuration(), onEvent: (@Sendable (PassResponseEvent) -> Void)? = nil) async throws -> String {
        try await retryDNS { try await executeOnce(request, configuration: configuration, onEvent: onEvent) }
    }
    // Retry only a positively identified DNS failure before any HTTP response.
    // Keep the original request and request ID. Never replay timeouts or partial streams.
    static func retryDNS(_ operation: () async throws -> String) async throws -> String {
        do { return try await operation() }
        catch let error as PassChatGPTError where error.code == "DNS_LOOKUP_FAILED" {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 750_000_000)
            try Task.checkCancellation()
            return try await operation()
        }
    }
    static func isPreHTTPDNSFailure(_ error: Error?, status: Int?, received: Int) -> Bool {
        guard status == nil, received == 0, let network = error as? URLError else { return false }
        return network.code == .cannotFindHost || network.code == .dnsLookupFailed
    }
    private static func executeOnce(_ request: URLRequest, configuration: URLSessionConfiguration, onEvent: (@Sendable (PassResponseEvent) -> Void)?) async throws -> String {
        let transport = PassSIWCInferenceTransport(); transport.onEvent = onEvent
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                transport.start(request, configuration: configuration, continuation: continuation)
            }
        }, onCancel: { transport.cancel() })
    }
    private func start(_ request: URLRequest, configuration: URLSessionConfiguration, continuation: CheckedContinuation<String, Error>) {
        clientID = request.value(forHTTPHeaderField: "X-Client-Request-Id") ?? ""
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        let task = session.dataTask(with: request)
        lock.lock()
        if cancelled {
            lock.unlock(); session.invalidateAndCancel(); continuation.resume(throwing: CancellationError()); return
        }
        self.continuation = continuation; self.task = task
        lock.unlock()
        task.resume()
    }
    private func cancel() {
        lock.lock(); cancelled = true; let current = task; lock.unlock(); current?.cancel()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            failure = PassChatGPTError(code:"NETWORK_FAILURE", diagnostic:"MODEL_RESPONSE · NON_HTTP_RESPONSE"); completionHandler(.cancel); return
        }
        status = http.statusCode
        if let id = http.value(forHTTPHeaderField:"x-request-id"), id.range(of:"^req_[A-Za-z0-9_-]{1,100}$", options:.regularExpression) != nil { requestID = id }
        let raw = http.value(forHTTPHeaderField:"Content-Type")
        let type = raw?.split(separator:";", maxSplits:1).first?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        switch type { case nil, "": media = "missing"; case "text/event-stream": media = "sse"; case "application/json": media = "json"; case "text/html": media = "html"; default: media = "other" }
        if http.statusCode == 200 {
            do { parser = try PassSIWCResponseParser(contentType: raw) }
            catch { failure = PassSIWCDiagnostics.local(.inference,error) }
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        received += data.count
        if status != 200 || failure != nil {
            if errorData.count < 16_384 { errorData.append(data.prefix(16_384-errorData.count)) }
            if received > 16_384 { dataTask.cancel() }
            return
        }
        do {
            for byte in data { try parser?.feed(byte) }
            if let parser, let onEvent {
                if parser.info.searched && !sentSearch { sentSearch = true; onEvent(.webSearch) }
                emitLatest(on: session.delegateQueue)
            }
        } catch {
            failure = PassSIWCDiagnostics.local(.inference,error); dataTask.cancel()
        }
    }
    // A burst may end just inside the throttle interval. Deliver its tail
    // even if the next packet is seconds away. Only the serial delegate queue
    // touches parser state. A delayed operation never retains response text.
    private func emitLatest(on queue: OperationQueue) {
        guard !flushScheduled, continuation != nil, failure == nil, let onEvent,
              let text = parser?.text, text != lastText else { return }
        lock.lock(); let stopped = cancelled; lock.unlock()
        guard !stopped else { return }
        let now = DispatchTime.now()
        if now >= nextEmission {
            nextEmission = now + .milliseconds(80)
            lastText = text
            onEvent(.text(text))
        } else {
            flushScheduled = true
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: nextEmission) { [weak self, weak queue] in
                queue?.addOperation { [weak self, weak queue] in
                    guard let self, let queue else { return }
                    self.flushScheduled = false
                    self.emitLatest(on: queue)
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let continuation else { return }
        self.continuation = nil
        lock.lock(); let wasCancelled = cancelled; self.task = nil; lock.unlock()
        defer { session.finishTasksAndInvalidate() }
        if wasCancelled { continuation.resume(throwing:CancellationError()); return }
        do {
            if let status, status != 200 { throw PassSIWCDiagnostics.http(.inference,status:status,body:errorData) }
            if let failure {
                if PassSIWCDiagnostics.serverCode(errorData) != nil {
                    throw PassSIWCDiagnostics.http(.inference,status:200,body:errorData)
                }
                throw failure
            }
            if let error {
                if Self.isPreHTTPDNSFailure(error, status: status, received: received), let network = error as? URLError {
                    let host = task.originalRequest?.url?.host == "api.openai.com" ? " · HOST=api.openai.com" : ""
                    throw PassChatGPTError(code: "DNS_LOOKUP_FAILED", diagnostic: "MODEL_RESPONSE · DNS_LOOKUP_FAILED · URLSession \(network.code.rawValue)" + host)
                }
                throw error
            }
            guard var parser else { throw PassSIWCResponseParser.invalid("NO_HTTP_RESPONSE") }
            let result = try parser.finish()
            if result != lastText { onEvent?(.text(result)) }
            onEvent?(.completed(parser.info))
            continuation.resume(returning:result)
        } catch {
            let e = PassSIWCDiagnostics.local(.inference,error)
            var fields = [e.diagnostic ?? e.code, "CT=\(media)", "BYTES=\(received)"]
            if let requestID { fields.append(requestID) }
            if clientID.range(of:"^kelvin-[a-f0-9-]{36}$",options:.regularExpression) != nil { fields.append(clientID) }
            continuation.resume(throwing:PassChatGPTError(code:e.code,diagnostic:fields.joined(separator:" · ")))
        }
    }
}
