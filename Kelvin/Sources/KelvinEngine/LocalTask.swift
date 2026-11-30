import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A bounded local skill plan. It never interprets a model's text as executable code.
public enum LocalSkill: Codable, Sendable, Equatable {
    case reconcile(left: String, right: String)
    case githubStatus(owner: String, repository: String, sha: String)
    case contacts(name: String)
    public var title: String {
        switch self { case .reconcile: return "Reconcile CSV"; case .githubStatus(let owner,let repo,_): return "GitHub Actions · \(owner)/\(repo)"; case .contacts(let name): return "Contacts · \(name)" }
    }
    public var detail: String {
        switch self { case .reconcile: return "Compare two local files; no network access"; case .githubStatus(_,_,let sha): return "Read only · commit \(sha) · api.github.com"; case .contacts: return "Read selected contact information locally; no network access" }
    }
    public static func command(_ text: String) throws -> LocalSkill {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 3, parts[0] == "/github" else { throw KelvinError.invalidInput }
        let path = parts[1].split(separator:"/",omittingEmptySubsequences:false).map(String.init)
        guard path.count == 2 else { throw KelvinError.invalidInput }
        let skill = LocalSkill.githubStatus(owner:path[0],repository:path[1],sha:parts[2]); try skill.validate(); return skill
    }
    public func validate() throws {
        switch self {
        case .reconcile(let left, let right): _ = try LocalSkillExecutor.csv(left); _ = try LocalSkillExecutor.csv(right)
        case .contacts(let name): guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, name.utf8.count <= 120 else { throw KelvinError.invalidInput }
        case .githubStatus(let owner,let repo,let sha):
            for v in [owner,repo] { guard v != ".", v != "..", v.range(of:"^[A-Za-z0-9_.-]{1,100}$",options:.regularExpression) != nil else { throw KelvinError.invalidInput } }
            guard sha.range(of:"^[A-Fa-f0-9]{40}$",options:.regularExpression) != nil else { throw KelvinError.invalidInput }
        }
    }
}
public struct LocalTask: Codable, Identifiable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable { case awaitingApproval, queued, running, paused, succeeded, failed, cancelled, interrupted }
    public let id: UUID, workspaceID: UUID
    public let skill: LocalSkill
    public let createdAt: Date
    public private(set) var phase: Phase = .awaitingApproval
    public private(set) var result: String?
    public private(set) var attempt = 0
    public private(set) var updatedAt: Date
    public init(workspace: UUID, skill: LocalSkill, id: UUID = UUID()) throws {
        try skill.validate(); self.id = id; workspaceID = workspace; self.skill = skill; createdAt = Date(); updatedAt = createdAt
    }
    public mutating func approve() throws { guard phase == .awaitingApproval else { throw KelvinError.denied }; phase = .queued; updatedAt = Date() }
    public mutating func begin() throws { guard phase == .queued, attempt < 3 else { throw KelvinError.denied }; attempt += 1; result = nil; phase = .running; updatedAt = Date() }
    public mutating func finish(_ text: String) throws { guard phase == .running, text.utf8.count <= 200_000 else { throw KelvinError.denied }; result = text; phase = .succeeded; updatedAt = Date() }
    public mutating func fail(_ reason: String = "Operation not verified") throws { guard phase == .running, reason.utf8.count <= 240 else { throw KelvinError.denied }; result = reason; phase = .failed; updatedAt = Date() }
    public mutating func pause() throws { guard [.queued,.running].contains(phase) else { throw KelvinError.denied }; phase = .paused; updatedAt = Date() }
    public mutating func cancel() throws { guard [.awaitingApproval,.queued,.running,.paused,.interrupted,.failed].contains(phase) else { throw KelvinError.denied }; phase = .cancelled; updatedAt = Date() }
    public mutating func resume() throws { guard [.paused,.interrupted,.failed].contains(phase), attempt < 3 else { throw KelvinError.denied }; phase = .queued; updatedAt = Date() }
    public mutating func recover() { if [.queued,.running].contains(phase) { phase = .interrupted; updatedAt = Date() } }
}
public enum LocalSkillExecutor {
    /// Deliberately strict, single-currency CSV: id,amount, exact decimal comparison.
    public static func csv(_ raw: String) throws -> [String:Decimal] {
        guard raw.utf8.count <= 500_000 else { throw KelvinError.budgetExceeded }
        var text = raw; if text.hasPrefix("\u{feff}") { text.removeFirst() }
        var lines = text.replacingOccurrences(of:"\r\n",with:"\n").components(separatedBy:"\n")
        if lines.last == "" { lines.removeLast() }
        guard lines.first == "id,amount", (2...5001).contains(lines.count) else { throw KelvinError.invalidInput }
        var result: [String:Decimal] = [:]
        for line in lines.dropFirst() {
            try Task.checkCancellation()
            let f = line.components(separatedBy:",")
            guard f.count == 2, f[0].range(of:"^[A-Za-z0-9_.-]{1,80}$",options:.regularExpression) != nil, result[f[0]] == nil, f[1].range(of:"^-?[0-9]{1,15}(\\.[0-9]{1,6})?$",options:.regularExpression) != nil, let amount = Decimal(string:f[1],locale:Locale(identifier:"en_US_POSIX")) else { throw KelvinError.invalidInput }
            result[f[0]] = amount
        }
        return result
    }
    public static func reconcile(_ left: String,_ right: String) throws -> String {
        let a = try csv(left), b = try csv(right), ids = Set(a.keys).union(b.keys).sorted()
        var lines: [String] = []; var count = 0
        for id in ids { try Task.checkCancellation(); if a[id] != b[id] { count += 1; if lines.count < 500 { lines.append("\(id): \(a[id].map{NSDecimalNumber(decimal:$0).stringValue} ?? "missing") / \(b[id].map{NSDecimalNumber(decimal:$0).stringValue} ?? "missing")") } } }
        return (["Compared \(ids.count) unique IDs; \(count) differences. Exact amounts, no currency conversion."] + lines + (count > 500 ? ["Showing first 500 differences."] : [])).joined(separator:"\n")
    }
    private struct Run: Decodable { let id: Int64; let head_sha: String; let status: String; let conclusion: String? }
    private struct Report: Decodable { let total_count: Int; let workflow_runs: [Run] }
    public static func githubReport(_ data: Data, sha: String) throws -> String {
        guard data.count <= 4_000_000 else { throw KelvinError.budgetExceeded }
        let r = try JSONDecoder().decode(Report.self,from:data)
        guard r.total_count >= 0, r.total_count == r.workflow_runs.count else { throw KelvinError.invalidResponse }
        guard r.workflow_runs.allSatisfy({$0.head_sha.lowercased() == sha.lowercased() && $0.id > 0}) else { throw KelvinError.invalidResponse }
        if r.workflow_runs.isEmpty { return "No workflow runs found for the selected commit. Build not verified." }
        return (["Workflow observations for \(sha). Reporting a status does not mean a successful build."] + r.workflow_runs.map { "Run \($0.id): \($0.status) / \($0.conclusion ?? "pending")" }).joined(separator:"\n")
    }
    public static func execute(_ skill: LocalSkill, githubToken: String? = nil) async throws -> String {
        try skill.validate(); try Task.checkCancellation()
        switch skill {
        case .reconcile(let a, let b): return try reconcile(a,b)
        case .contacts: throw KelvinError.denied // Requires the explicit native device permission adapter.
        case .githubStatus(let owner,let repo,let sha):
            guard let token = githubToken, !token.isEmpty else { throw KelvinError.noCredential }
            var url = URLComponents(); url.scheme = "https"; url.host = "api.github.com"; url.path = "/repos/\(owner)/\(repo)/actions/runs"; url.queryItems = [.init(name:"head_sha",value:sha),.init(name:"per_page",value:"100")]
            guard let target = url.url else { throw KelvinError.invalidInput }
            var req = URLRequest(url:target,timeoutInterval:30); req.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization"); req.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
            let session = URLSession(configuration:.ephemeral,delegate:NoRedirect(),delegateQueue:nil); defer { session.invalidateAndCancel() }
            let (data,response) = try await session.data(for:req); try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw KelvinError.invalidResponse }; guard http.statusCode == 200 else { throw KelvinError.http(http.statusCode) }
            return try githubReport(data,sha:sha)
        }
    }
}
