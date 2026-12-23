import Foundation
import CryptoKit

// Compiled into both native targets. No SwiftUI/UIKit, provider tokens, or Vault data.
struct WorkspaceDevice: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let state: String
    let expires: Int
    let last_seen: Int?
    let worker_running: Int
    var engine_protocol: Int? = nil
    var engine_operator: Int? = nil
    let created: Int
    var active: Bool { state == "active" }
}
struct WorkspaceJob: Codable, Identifiable, Sendable {
    let id: String
    let device_id: String
    let intent: String
    let kind: String
    let text: String
    let priority: Int
    let state: String
    let created: Int
    let updated: Int
    let attempt: Int
    let lease_until: Int?
    let result: String?
    let execution_mode: String?
    let engine_receipt: String?
    var engine_protocol: Int? = nil
    var engine_operator: Int? = nil
    var engine_agent: String? = nil
    var engine_provider: String? = nil
    let engineResult: WorkspaceEngineResult?
    var cancellable: Bool { ["held", "queued", "running"].contains(state) }
    var displayState: String {
        switch state {
        case "held": return "Waiting for engine"
        case "queued": return "Queued"
        case "running": return "In progress"
        case "completed": return "Completed"
        case "cancelled": return "Cancelled"
        case "failed": return "Failed"
        case "uncertain": return "Needs attention"
        default: return "Unknown"
        }
    }
    var verified: Bool { state == "completed" && result == "connectivity_verified" }
}
struct WorkspaceEngineResult: Codable, Sendable {
    let provider: String
    let text: String
    let outcome: String
}
struct WorkspacePair: Decodable, Identifiable {
    let id: String
    let code: String
    let expires: Int
}
struct WorkspaceClaim: Decodable {
    let id: String
    let lease: String
    let leaseUntil: Int
}
struct WorkspaceJobs: Decodable { let tasks: [WorkspaceJob]; let serverTime: Int }
struct WorkspaceDevices: Decodable { let devices: [WorkspaceDevice]; let serverTime: Int }
struct WorkspaceTaskResult: Decodable { let task: WorkspaceJob }
struct WorkspaceDeviceResult: Decodable { let device: WorkspaceDevice; let serverTime: Int }
struct WorkspaceClaimResult: Decodable { let claim: WorkspaceClaim? }
struct WorkspaceOK: Decodable { let ok: Bool; let result: String? }
struct WorkspaceActivation: Decodable { let id: String }
struct WorkspaceEmpty: Encodable {}
struct WorkspaceID: Encodable { let id: String }
struct WorkspacePairRequest: Encodable { let name: String; var deviceId: String? = nil }
struct WorkspaceHeartbeat: Encodable { let running: Bool; var protocolVersion: Int? = nil; var operatorVersion: Int? = nil }
struct WorkspaceActivateRequest: Encodable { let credential: String }
struct WorkspaceCompletion: Encodable { let id: String; let lease: String }
struct WorkspaceSubmission: Encodable {
    let deviceId: String
    let intent: String
    let kind: String
    let text: String
    let priority: Bool
    var mode: String? = nil
    var engineProtocol: Int? = nil
    var agent: String? = nil
    var providerPreference: String? = nil
    var operatorVersion: Int? = nil
}
enum WorkspaceRoute {
    static let agents=["kelvin","kelvin-engineer","sales-agency","sales-freelance","sales-linkedin"]
    static let providers=["auto","codex","claude"]
    static let legacyTools=["system.health","provider.status","git.version","github.version","cloudflare.version","xcode.version","simulator.list","mac.permissions","browser.apps"]
    static let parityTools=["agents.list","skills.list","projects.list","mac.frontmost","project.status","project.diff","project.files"]
    static let operatorTools=["operator.catalog","operator.request","operator.status"]
    static func isOperator(_ tool:String)->Bool { operatorTools.contains(tool) }
    static func requiresOperatorInput(_ tool:String)->Bool { tool=="operator.request"||tool=="operator.status" }
    static let projectTools=["project.status","project.diff","project.files"]
    static func requiresProject(_ tool:String)->Bool { projectTools.contains(tool) }
    static func toolAgent(_ tool:String)->String { requiresProject(tool)||tool=="projects.list" ? "kelvin-engineer" : "kelvin" }
    static func toolText(_ tool:String,project:String)->String? {
        guard (legacyTools+parityTools+operatorTools).contains(tool) else{return nil}
        if isOperator(tool) {
            var payload:[String:Any]=["operation":tool]
            if tool=="operator.request" {
                guard project.utf8.count<=11000,let data=project.data(using:.utf8),
                      let plan=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                      let steps=plan["steps"] as? [[String:Any]],!steps.isEmpty,steps.count<=8,plan.count==1 else{return nil}
                payload["plan"]=plan
            } else if tool=="operator.status" {
                guard let id=UUID(uuidString:project) else{return nil}
                payload["id"]=id.uuidString.lowercased()
            }
            guard let data=try? JSONSerialization.data(withJSONObject:payload,options:.sortedKeys) else{return nil}
            return String(data:data,encoding:.utf8)
        }
        if !requiresProject(tool){return tool}
        guard (1...40).contains(project.utf8.count),
              let first=project.utf8.first, (65...90).contains(first)||(97...122).contains(first)||(48...57).contains(first),
              project.utf8.allSatisfy({ (65...90).contains($0)||(97...122).contains($0)||(48...57).contains($0)||$0==45||$0==95 }) else{return nil}
        guard let data=try? JSONSerialization.data(withJSONObject:["operation":tool,"project":project],options:.sortedKeys) else{return nil}
        return String(data:data,encoding:.utf8)
    }
    // Route identity stays deterministic across UI reopening and lost submission replies.
    static func routedIntent(revision:UUID,device:String,agent:String,provider:String)->String {
        let key="kelvin-route-v2|\(revision.uuidString.lowercased())|\(device.lowercased())|\(agent)|\(provider)"
        var b=Array(SHA256.hash(data:Data(key.utf8)).prefix(16))
        b[6]=(b[6]&0x0f)|0x80; b[8]=(b[8]&0x3f)|0x80
        return UUID(uuid:(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15])).uuidString
    }
}
enum WorkspaceConnectionError: Error {
    case http(Int, String)
    case invalid
    var disconnected: Bool { if case .http(401, _) = self { return true }; return false }
    var display: String {
        switch self {
        case .http(503, "OPERATOR_DISABLED"): return "Operator extension disabled on server"
        case .http(409, "OPERATOR_DEVICE_UNSUPPORTED"): return "Update the Mac operator extension"
        case .http(503, "ENGINE_V2_DISABLED"): return "Agent routing is not enabled on the server"
        case .http(409, "ENGINE_DEVICE_UNSUPPORTED"): return "Update and connect the Mac worker for agent routing"
        case .http(503, "WORKSPACE_DISABLED"), .http(503, "ENGINE_DISABLED"), .http(404, "NOT_FOUND"): return "Workspace service unavailable"
        case .http(401, _): return "Connection revoked or expired"
        case .http(409, "INTENT_CONFLICT"): return "Task submission conflict"
        case .http(409, _): return "Task or device unavailable"
        default: return "Connection unavailable"
        }
    }
}
private struct WorkspaceFault: Decodable { let error: String }
private final class WorkspaceNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
struct WorkspaceAPI: Sendable {
    let token: String
    // Keep auth on the existing API origin. Use synthetic credentials for staging.
    static let base = URL(string: "https://api.kelvin.ac/v1/workspace/")!
    private static let client: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 35
        return URLSession(configuration: config, delegate: WorkspaceNoRedirect(), delegateQueue: nil)
    }()
    func get<R: Decodable>(_ path: String) async throws -> R { try await request(path, data: nil) }
    func post<B: Encodable, R: Decodable>(_ path: String, _ body: B) async throws -> R {
        try await request(path, data: JSONEncoder().encode(body))
    }
    private func request<R: Decodable>(_ path: String, data: Data?) async throws -> R {
        // Paths are fixed internal routes, never user inputs.
        guard token.utf8.count == 43 else { throw WorkspaceConnectionError.invalid }
        let url = path.split(separator: "/").reduce(Self.base) { $0.appendingPathComponent(String($1)) }
        var req = URLRequest(url: url)
        req.httpMethod = data == nil ? "GET" : "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let data { req.httpBody = data; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (bytes,response) = try await Self.client.bytes(for: req)
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https", http.url?.host == Self.base.host else { throw WorkspaceConnectionError.invalid }
        var buffer = Data()
        buffer.reserveCapacity(8192)
        for try await byte in bytes {
            guard buffer.count < 8 * 1024 * 1024 else { throw WorkspaceConnectionError.invalid }
            buffer.append(byte)
        }
        try Task.checkCancellation()
        guard (200..<300).contains(http.statusCode) else {
            throw WorkspaceConnectionError.http(http.statusCode, (try? JSONDecoder().decode(WorkspaceFault.self, from: buffer).error) ?? "")
        }
        return try JSONDecoder().decode(R.self, from: buffer)
    }
}
