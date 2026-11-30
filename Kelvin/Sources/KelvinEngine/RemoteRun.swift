import Foundation

/// A separate, explicitly authorized OpenClaw task. No local memory or credentials are attached.
public struct RemoteRun: Codable, Sendable, Equatable, Identifiable {
    public enum Phase: String, Codable, Sendable { case prepared, submitting, running, stopping, replyReceived, aborted, failed, uncertain }
    public let id: UUID
    public let workspaceID: UUID
    public let origin: String
    public let prompt: String
    public let createdAt: Date
    public private(set) var phase: Phase = .prepared
    public private(set) var runID: String?
    public private(set) var reply: String?
    public enum OutcomeReview: String, Codable, Sendable { case achieved, notAchieved }
    // A user attestation, NOT evidence that an external side effect occurred.
    public private(set) var outcomeReview: OutcomeReview? = nil
    public private(set) var reviewedAt: Date? = nil
    mutating func reviewOutcome(_ value:OutcomeReview?) throws {
        guard phase == .replyReceived else { throw KelvinError.denied }
        outcomeReview = value; reviewedAt = value == nil ? nil : Date()
    }
    public var sessionKey: String { "agent:main:kelvin-\(workspaceID.uuidString.lowercased())-\(id.uuidString.lowercased())" }
    public var submissionID: String { id.uuidString.lowercased() }
    public init(workspace: UUID, origin: String, prompt: String, id: UUID = UUID()) throws {
        let url = try GatewayContract.endpoint(origin)
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 24_000, !trimmed.hasPrefix("/") else { throw KelvinError.invalidInput }
        self.id = id; workspaceID = workspace; self.origin = url.absoluteString; self.prompt = trimmed; createdAt = Date()
    }
    public mutating func failBeforeSubmission() { if phase == .prepared { phase = .failed } }
    public mutating func markSubmitting() throws { guard phase == .prepared else { throw KelvinError.denied }; phase = .submitting }
    public mutating func acknowledge(_ run: String) throws {
        guard phase == .submitting, Self.validID(run) else { throw KelvinError.invalidResponse }; runID = run; phase = .running
    }
    public mutating func requestStop() throws { guard [.running,.uncertain].contains(phase), runID != nil else { throw KelvinError.denied }; phase = .stopping }
    public mutating func connectionLost() { if [.submitting,.running,.stopping].contains(phase) { phase = .uncertain } }
    public mutating func apply(_ event: RemoteEvent) throws {
        guard event.sessionKey == sessionKey, event.runID == runID, [.running,.stopping,.uncertain].contains(phase) else { throw KelvinError.denied }
        switch event.state {
        case .delta: break // Never confuse an intermediate snapshot with a final result.
        case .final: phase = .replyReceived; reply = event.text
        case .aborted: phase = .aborted; reply = event.text
        case .error: phase = .failed; reply = nil
        }
    }
    public static func validID(_ value: String) -> Bool { value.range(of: "^[A-Za-z0-9_.:-]{1,200}$", options: .regularExpression) != nil }
}
public struct RemoteEvent: Sendable, Equatable {
    public enum State: String, Sendable { case delta, final, aborted, error }
    public let sessionKey: String, runID: String
    public let state: State
    public let text: String?
}
public enum RemoteWire {
    public static func preview(_ event: RemoteEvent, run: RemoteRun, protectedValues: [String]) throws -> String? {
        guard run.phase == .running, event.state == .delta, event.sessionKey == run.sessionKey, event.runID == run.runID, let text = event.text else { return nil }
        var filter = SecretStreamFilter(protectedValues: protectedValues)
        return try filter.accept(text)
    }
    public static let scope = "operator.sessions.write"
    public static func frame(_ method: String, id: String, params: [String: Any]) throws -> Data {
        guard ["chat.send","chat.abort"].contains(method), RemoteRun.validID(id) else { throw KelvinError.denied }
        return try JSONSerialization.data(withJSONObject:["type":"req","id":id,"method":method,"params":params])
    }
    public static func submit(_ run: RemoteRun, requestID: String) throws -> Data {
        guard run.phase == .submitting else { throw KelvinError.denied }
        return try frame("chat.send",id:requestID,params:["sessionKey":run.sessionKey,"message":run.prompt,"idempotencyKey":run.submissionID,"deliver":false])
    }
    public static func stop(_ run: RemoteRun, requestID: String) throws -> Data {
        guard run.phase == .stopping, let id = run.runID else { throw KelvinError.denied }
        return try frame("chat.abort",id:requestID,params:["sessionKey":run.sessionKey,"runId":id])
    }
    static func object(_ data: Data) throws -> [String:Any] {
        guard data.count <= 4_000_000, let value = try JSONSerialization.jsonObject(with:data) as? [String:Any] else { throw KelvinError.invalidResponse }; return value
    }
    public static func acknowledgment(_ data: Data, requestID: String) throws -> String? {
        let frame = try object(data)
        guard frame["type"] as? String == "res", frame["id"] as? String == requestID else { return nil }
        guard frame["ok"] as? Bool == true, let payload = frame["payload"] as? [String:Any], let id = payload["runId"] as? String, RemoteRun.validID(id) else { throw KelvinError.invalidResponse }; return id
    }
    public static func event(_ data: Data) throws -> RemoteEvent? {
        let frame = try object(data)
        guard frame["type"] as? String == "event", frame["event"] as? String == "chat" else { return nil }
        guard let p = frame["payload"] as? [String:Any], let key = p["sessionKey"] as? String, let run = p["runId"] as? String, let raw = p["state"] as? String else { throw KelvinError.invalidResponse }
        guard let state = RemoteEvent.State(rawValue:raw) else { return nil }
        var text: String?
        if let message = p["message"] as? [String:Any], message["role"] as? String == "assistant" {
            if let blocks = message["content"] as? [[String:Any]] { text = blocks.filter{$0["type"] as? String == "text"}.compactMap{$0["text"] as? String}.joined(separator:"\n") }
            else { text = message["content"] as? String }
        }
        guard (text?.utf8.count ?? 0) <= 200_000 else { throw KelvinError.budgetExceeded }
        return RemoteEvent(sessionKey:key,runID:run,state:state,text:text)
    }
    public static func stopAcknowledged(_ data: Data, requestID: String, runID: String) throws -> Bool? {
        let f = try object(data); guard f["type"] as? String == "res", f["id"] as? String == requestID else { return nil }
        guard f["ok"] as? Bool == true, let p = f["payload"] as? [String:Any] else { throw KelvinError.invalidResponse }
        // An RPC acknowledgement alone is not proof of termination. This only confirms the named run was targeted.
        return p["aborted"] as? Bool == true && (p["runIds"] as? [String] ?? []).contains(runID)
    }
}

#if canImport(CryptoKit) && canImport(Security)
import CryptoKit

/// One authenticated connection for a bounded operation. A network timeout never attests remote cancellation.
private final class AgentSocket: @unchecked Sendable {
    let session: URLSession
    let socket: URLSessionWebSocketTask
    init(origin: String) throws {
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 30; config.timeoutIntervalForResource = 180; config.httpShouldSetCookies = false
        session = URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
        socket = session.webSocketTask(with:try GatewayContract.endpoint(origin)); socket.maximumMessageSize = 4_000_000; socket.resume()
    }
    func close() { socket.cancel(with:.goingAway,reason:nil); session.invalidateAndCancel() }
    func receive() async throws -> Data { switch try await socket.receive() { case .data(let d): return d; case .string(let s): return Data(s.utf8); @unknown default: throw KelvinError.invalidResponse } }
    func send(_ data: Data) async throws { try await socket.send(.string(String(decoding:data,as:UTF8.self))) }
    func authenticate(token: String, identity: Data) async throws {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation:identity), publicKey = key.publicKey.rawRepresentation
        let deviceID = SHA256.hash(data:publicKey).map{String(format:"%02x",$0)}.joined()
        let challenge = try GatewayContract.challenge(try await receive())
        let signature = try key.signature(for:GatewayContract.signingBytes(deviceID:deviceID,token:token,challenge:challenge,scope:RemoteWire.scope))
        func b64(_ bytes: Data) -> String { bytes.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"") }
        let id = UUID().uuidString
        let params: [String:Any] = ["minProtocol":GatewayContract.protocolVersion,"maxProtocol":GatewayContract.protocolVersion,"client":["id":"cli","version":"0.3.0","platform":"ios","mode":"operator"],"role":"operator","scopes":[RemoteWire.scope],"caps":["chat-only-assistant-text"],"auth":["token":token],"device":["id":deviceID,"publicKey":b64(publicKey),"signature":b64(signature),"signedAt":challenge.timestamp,"nonce":challenge.nonce]]
        try await send(JSONSerialization.data(withJSONObject:["type":"req","id":id,"method":"connect","params":params]))
        for _ in 0..<32 {
            let data = try await receive(), f = try RemoteWire.object(data)
            guard f["type"] as? String == "res", f["id"] as? String == id else { continue }
            if let pairing = GatewayContract.pairingRequest(data,requestID:id) { throw GatewayPairingError.approvalRequired(pairing) }
            _ = try GatewayContract.verifyHello(data,requestID:id,scope:RemoteWire.scope)
            guard let payload = f["payload"] as? [String:Any], let features = payload["features"] as? [String:Any], let methods = features["methods"] as? [String], Set(methods).isSuperset(of:["chat.send","chat.abort"]) else { throw KelvinError.unsupportedVersion }; return
        }
        throw KelvinError.invalidResponse
    }
}
public struct RemoteAgentClient: Sendable {
    public init() {}
    /// `onChange` is a durability barrier. A submission is never sent before its ID is committed.
    public func run(_ initial: RemoteRun, token: String, identity: Data, store: MemoryStore, protectedValues: [String], onChange: @escaping @Sendable () async -> Void, onPreview: @escaping @Sendable (String) async -> Void = { _ in }) async throws {
        let channel = try AgentSocket(origin:initial.origin)
        defer { channel.close() }
        let deadline = Task { try? await Task.sleep(for:.seconds(180)); if !Task.isCancelled { channel.close() } }; defer { deadline.cancel() }
        try await withTaskCancellationHandler(operation: {
            try await channel.authenticate(token:token,identity:identity)
            try Task.checkCancellation()
            try TrustEngine.rejectSecrets([initial.prompt],protectedValues:protectedValues + [token])
            var current = initial, submitted = initial; try submitted.markSubmitting(); try await store.updateRemoteRun(previous:current,next:submitted); current = submitted; await onChange()
            do {
                let requestID = UUID().uuidString
                try await channel.send(RemoteWire.submit(current,requestID:requestID))
                // Handle the occasional terminal event arriving before the acknowledgment without guessing its owner.
                var early: [RemoteEvent] = []
                for _ in 0..<1024 {
                    try Task.checkCancellation(); let data = try await channel.receive()
                    if current.phase == .submitting, let id = try RemoteWire.acknowledgment(data,requestID:requestID) {
                        var next = current; try next.acknowledge(id); try await store.updateRemoteRun(previous:current,next:next); current = next; await onChange()
                        if let terminal = early.first(where:{$0.sessionKey == current.sessionKey && $0.runID == id && $0.state != .delta}) { try await settle(terminal, run:current, store:store, secrets:protectedValues + [token]); await onChange(); return }; early.removeAll(); continue
                    }
                    guard let event = try RemoteWire.event(data), event.sessionKey == current.sessionKey else { continue }
                    if event.state == .delta { if let safe = try RemoteWire.preview(event, run: current, protectedValues: protectedValues + [token]) { await onPreview(safe) }; continue }
                    if current.phase == .submitting { if early.count < 8 { early.append(event) }; continue }
                    guard event.runID == current.runID else { continue }
                    try await settle(event,run:current,store:store,secrets:protectedValues + [token]); await onChange(); return
                }
                throw KelvinError.invalidResponse
            } catch {
                // Stop may have updated the record concurrently. Never revert a terminal event.
                try await markUncertain(run:initial,store:store); await onChange(); throw error
            }
        },onCancel:{ channel.close() })
    }
    private func settle(_ event: RemoteEvent, run: RemoteRun, store: MemoryStore, secrets: [String]) async throws {
        try TrustEngine.rejectSecrets([event.text ?? ""],protectedValues:secrets)
        for _ in 0..<3 {
            guard let current = try await store.remoteRuns(workspace:run.workspaceID).first(where:{$0.id == run.id}) else { throw KelvinError.missingRecord }
            var next = current; try next.apply(event)
            do { try await store.updateRemoteRun(previous:current,next:next); return } catch KelvinError.denied { continue }
        }
        throw KelvinError.busy
    }
    private func markUncertain(run:RemoteRun,store:MemoryStore) async throws {
        for _ in 0..<3 {
            guard let current = try await store.remoteRuns(workspace:run.workspaceID).first(where:{$0.id == run.id}) else { return }; var next = current; next.connectionLost(); if next == current { return }
            do { try await store.updateRemoteRun(previous:current,next:next); return } catch KelvinError.denied { continue }
        }
        throw KelvinError.busy
    }
    public func stop(_ run: RemoteRun, token:String, identity:Data, store:MemoryStore, onChange:@escaping @Sendable () async -> Void) async throws {
        guard let id = run.runID else { throw KelvinError.denied }
        var next = run; try next.requestStop(); try await store.updateRemoteRun(previous:run,next:next); await onChange()
        do {
            let channel = try AgentSocket(origin:run.origin); defer { channel.close() }
            let deadline = Task { try? await Task.sleep(for:.seconds(30)); if !Task.isCancelled { channel.close() } }; defer { deadline.cancel() }
            try await withTaskCancellationHandler(operation:{
                try await channel.authenticate(token:token,identity:identity)
                let requestID = UUID().uuidString; try await channel.send(RemoteWire.stop(next,requestID:requestID))
                for _ in 0..<128 { if let targeted = try RemoteWire.stopAcknowledged(try await channel.receive(),requestID:requestID,runID:id) { guard targeted else { throw KelvinError.invalidResponse }; return } }
                throw KelvinError.invalidResponse
            },onCancel:{channel.close()})
        } catch { try await markUncertain(run:run,store:store); await onChange(); throw error }
        // A stop acknowledgement does not prove that the task terminated. The original socket can still deliver a final event.
        try await markUncertain(run:run,store:store); await onChange()
    }
}
#endif
