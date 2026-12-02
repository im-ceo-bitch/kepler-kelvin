import Foundation

public struct Pairing: Codable, Equatable {
    public let origin: URL
    public let token: String
    public init?(origin: String, token: String) {
        guard token.count == 64, token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              var parts = URLComponents(string: origin.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == "https", let host = parts.host, !host.isEmpty, host == host.lowercased(),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/", parts.port.map({(1...65535).contains($0)}) ?? true else { return nil }
        parts.path = "/"
        guard let url = parts.url else { return nil }
        self.origin = url; self.token = token
    }
    public var originHeader: String { String(origin.absoluteString.dropLast()) }
    public func permits(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == origin.host?.lowercased() && (url.port ?? 443) == (origin.port ?? 443) && url.user == nil && url.password == nil
    }
    public func rootDocument(_ url: URL) -> Bool { permits(url) && (url.path.isEmpty || url.path == "/") && url.query == nil && url.fragment == nil }
}
public struct Appearance: Decodable, Equatable { public let shape: String; public let color: String }
public struct ModelSelection: Decodable, Equatable { public let model: String }
public struct Activity: Decodable, Equatable { public let id: String; public let label: String; public let working: Bool }
public struct Agent: Decodable, Identifiable, Equatable {
    public let id: String; public let name: String; public let title: String
    public let appearance: Appearance; public let busy: Bool; public let state: String
    public let lastStatus: String?; public let engineeringJob: Activity?; public let modelSelection: ModelSelection
    public var status: String {
        if state != "ready" { return "Needs reconciliation" }
        if let job = engineeringJob { return job.label }
        if busy { return "Working" }
        switch lastStatus { case "ok": return "Completed"; case "error": return "Failed"; case "unverified": return "Model unverified"; case "aborted", "cancelled": return "Stopped"; default: return "Standby" }
    }
    public var animates: Bool { state == "ready" && busy && !(engineeringJob.map { !$0.working || $0.label.contains("requested") } ?? false) }
}
public struct Job: Decodable, Identifiable, Equatable {
    public let id: String; public let designer: String; public let developer: String; public let goal: String
    public let stage: String; public let status: String; public let iteration: Int; public let updatedAt: Int
    public let paused: Bool; public let stopRequested: Bool; public let reviewRequired: Bool; public let note: String
    public let queued: Bool; public let unresolvedRun: Bool
    public var canStart: Bool { status == "ready" && !paused && !queued && !stopRequested && !unresolvedRun }
    public var canControl: Bool { ["ready","running","awaiting-approval"].contains(status) && !stopRequested }
    public var label: String { stopRequested ? "Stop requested" : paused ? "Pause requested" : reviewRequired ? "Approval required" : queued ? "Queued" : status }
}
public struct Snapshot: Decodable { public let backend: String; public let bots: [Agent]; public let jobs: [Job]; public let workerWatching: Bool }
public struct Issue: Decodable { public let severity: String; public let observation: String; public let expected: String }
public struct Checkpoint: Decodable { public let checkpoint: String; public let summary: String; public let issues: [Issue] }
public struct Report: Decodable { public let iteration: Int; public let checkpoints: [Checkpoint] }
public struct Plan: Decodable { public let summary: String; public let files: [String] }
public struct JobDetails: Decodable { public let job: Job; public let reports: [Report]; public let plan: Plan? }
public enum Operation: String, Encodable { case snapshot = "desktop-snapshot", details = "engineering-details", start = "engineering-start", pause = "engineering-pause", stop = "engineering-stop" }
public struct RequestBody: Encodable {
    public let op: Operation; public let body: [String:String]
    public init(_ op: Operation, id: String? = nil) { self.op = op; self.body = id.map { ["id":$0] } ?? [:] }
}
