import Foundation
import CoreFoundation

public struct GatewayChallenge: Equatable, Sendable {
    public let nonce: String
    public let timestamp: Int64
    public init(nonce: String, timestamp: Int64) { self.nonce = nonce; self.timestamp = timestamp }
}
public enum GatewayContract {
    public static let protocolVersion = 4
    public static let readScope = "operator.read"
    public static func endpoint(_ raw: String) throws -> URL {
        guard let c = URLComponents(string: raw), c.scheme == "wss", let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil, c.path.isEmpty || c.path == "/", let url = c.url else { throw KelvinError.invalidInput }; return url
    }
    public static func challenge(_ data: Data) throws -> GatewayChallenge {
        guard data.count <= 65_536, let frame = try JSONSerialization.jsonObject(with:data) as? [String:Any], frame["type"] as? String == "event", frame["event"] as? String == "connect.challenge", let body = frame["payload"] as? [String:Any], let nonce = body["nonce"] as? String, let number = body["ts"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let stamp = body["ts"] as? Int64, stamp >= 0, !nonce.isEmpty, nonce.count <= 256, !nonce.contains("|") else { throw KelvinError.invalidResponse }
        return GatewayChallenge(nonce:nonce,timestamp:stamp)
    }
    public static func signingBytes(deviceID: String, token: String, challenge: GatewayChallenge, scope: String = readScope) throws -> Data {
        guard [readScope, RemoteWire.scope].contains(scope), !deviceID.isEmpty, !token.isEmpty, token.count <= 8192, !token.contains("|"), !deviceID.contains("|") else { throw KelvinError.invalidInput }
        return Data(["v3",deviceID,"cli","operator","operator",scope,String(challenge.timestamp),token,challenge.nonce,"ios",""].joined(separator:"|").utf8)
    }
    public static func sessionKey(workspace: UUID, conversation: UUID) -> String { "kelvin-\(workspace.uuidString.lowercased())-\(conversation.uuidString.lowercased())" }
    public static func pairingRequest(_ data:Data,requestID:String) -> String? {
        guard data.count <= 65_536, let frame = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any], frame["type"] as? String == "res", frame["id"] as? String == requestID, frame["ok"] as? Bool == false, let error = frame["error"] as? [String:Any], let details = error["details"] as? [String:Any], details["code"] as? String == "PAIRING_REQUIRED", let id = details["requestId"] as? String, id.range(of:"^[A-Za-z0-9_-]{1,128}$",options:.regularExpression) != nil else { return nil }; return id
    }
    public static func verifyHello(_ data: Data, requestID: String, scope: String = readScope) throws -> String {
        guard data.count <= 4_000_000, let frame = try JSONSerialization.jsonObject(with:data) as? [String:Any], frame["type"] as? String == "res", frame["id"] as? String == requestID, frame["ok"] as? Bool == true,
              let p = frame["payload"] as? [String:Any], p["type"] as? String == "hello-ok", p["protocol"] as? Int == protocolVersion,
              let auth = p["auth"] as? [String:Any], auth["role"] as? String == "operator", let scopes = auth["scopes"] as? [String], [readScope,RemoteWire.scope].contains(scope), Set(scopes) == [scope],
              let server = p["server"] as? [String:Any], let version = server["version"] as? String, !version.isEmpty, version.count <= 128 else { throw KelvinError.denied }
        return version
    }
}
#if canImport(CryptoKit) && canImport(Security)
import CryptoKit
/// Read-only pairing probe. Does not submit agent prompts or expose model credentials.
public enum GatewayPairingError: LocalizedError { case approvalRequired(String); public var errorDescription:String? { switch self { case .approvalRequired(let id):return "Approve device request \(id) on your own OpenClaw host, then reconnect." } } }
public struct GatewayProbe: Sendable {
    public init() {}
    public func check(origin: String, bootstrapToken: String, identity: Data) async throws -> String {
        let url = try GatewayContract.endpoint(origin)
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation:identity)
        let publicKey = key.publicKey.rawRepresentation
        let deviceID = SHA256.hash(data:publicKey).map{String(format:"%02x",$0)}.joined()
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 30; config.timeoutIntervalForResource = 30; config.httpShouldSetCookies = false
        let session = URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
        let ws = session.webSocketTask(with:url); ws.maximumMessageSize = 4_000_000; ws.resume()
        defer { ws.cancel(with:.goingAway,reason:nil); session.invalidateAndCancel() }
        // Explicit watchdog cancels the socket even when the gateway never sends a frame.
        let watchdog = Task { try? await Task.sleep(for:.seconds(30)); if !Task.isCancelled { ws.cancel(with:.goingAway,reason:nil) } }
        defer { watchdog.cancel() }
        return try await withTaskCancellationHandler(operation: {
            let challenge = try GatewayContract.challenge(try await receive(ws))
            let signature = try key.signature(for:GatewayContract.signingBytes(deviceID:deviceID,token:bootstrapToken,challenge:challenge))
            func b64(_ bytes:Data)->String { bytes.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"") }
            let id = UUID().uuidString
            let params:[String:Any] = ["minProtocol":4,"maxProtocol":4,"client":["id":"cli","version":"0.3.0","platform":"ios","mode":"operator"],"role":"operator","scopes":[GatewayContract.readScope],"caps":[],"auth":["token":bootstrapToken],"device":["id":deviceID,"publicKey":b64(publicKey),"signature":b64(signature),"signedAt":challenge.timestamp,"nonce":challenge.nonce]]
            let request:[String:Any] = ["type":"req","id":id,"method":"connect","params":params]
            let data = try JSONSerialization.data(withJSONObject:request)
            try await ws.send(.string(String(decoding:data,as:UTF8.self)))
            for _ in 0..<16 {
                try Task.checkCancellation(); let response = try await receive(ws)
                guard let frame = try JSONSerialization.jsonObject(with:response) as? [String:Any] else { throw KelvinError.invalidResponse }
                if frame["type"] as? String == "res", frame["id"] as? String == id { if let pairing = GatewayContract.pairingRequest(response,requestID:id) { throw GatewayPairingError.approvalRequired(pairing) }; return try GatewayContract.verifyHello(response,requestID:id) }
            }
            throw KelvinError.invalidResponse
        }, onCancel: { ws.cancel(with:.goingAway,reason:nil) })
    }
    private func receive(_ ws: URLSessionWebSocketTask) async throws -> Data { switch try await ws.receive() { case .data(let d): return d; case .string(let s): return Data(s.utf8); @unknown default: throw KelvinError.invalidResponse } }
}
#endif
