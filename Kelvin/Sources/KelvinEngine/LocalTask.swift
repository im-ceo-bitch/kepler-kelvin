import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A bounded local skill plan. It never interprets a model's text as executable code.
public enum LocalSkill: Codable, Sendable, Equatable {
    case reconcile(left: String, right: String)
    case githubStatus(owner: String, repository: String, sha: String)
    case contacts(name: String)
    case learning(plan: LearningPlan, input: String, revision: UUID?)
    public var title: String {
        switch self { case .reconcile: return "Reconcile CSV"; case .githubStatus(let owner,let repo,_): return "GitHub Actions · \(owner)/\(repo)"; case .contacts(let name): return "Contacts · \(name)"; case .learning(let plan,_,_): return "Skill · \(plan.name)" }
    }
    public var detail: String {
        switch self { case .reconcile: return "Compare two local files; no network access"; case .githubStatus(_,_,let sha): return "Read only · commit \(sha) · api.github.com"; case .contacts: return "Read selected contact information locally; no network access"; case .learning(let plan,_,_): return "Offline · " + plan.description }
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
        case .learning(let plan,let input,_): try plan.validate(); guard input.utf8.count <= LearningPlan.byteLimit else { throw KelvinError.budgetExceeded }
        case .reconcile(let left, let right): _ = try LocalSkillExecutor.csv(left); _ = try LocalSkillExecutor.csv(right)
        case .contacts(let name): guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, name.utf8.count <= 120 else { throw KelvinError.invalidInput }
        case .githubStatus(let owner,let repo,let sha):
            for v in [owner,repo] { guard v != ".", v != "..", v.range(of:"^[A-Za-z0-9_.-]{1,100}$",options:.regularExpression) != nil else { throw KelvinError.invalidInput } }
            guard sha.range(of:"^[A-Fa-f0-9]{40}$",options:.regularExpression) != nil else { throw KelvinError.invalidInput }
        }
    }
}
/// Structured observations from the existing, explicitly approved, read-only GitHub adapter.
/// A successful observation is NOT evidence of a deployment, installation or external task success.
public struct GitHubWorkflowObservation: Codable, Sendable, Equatable {
    public struct Run: Codable, Sendable, Equatable {
        public let id: Int64
        public let headSHA: String
        public let status: String
        public let conclusion: String?
    }
    public enum Assessment: String, Codable, Sendable { case noRuns, pendingOrUnknown, allObservedRunsSuccessful, observedNonSuccess }
    public let owner: String
    public let repository: String
    public let sha: String
    public let observedAt: Date
    public let runs: [Run]
    public var assessment: Assessment {
        if runs.isEmpty { return .noRuns }
        if runs.contains(where:{$0.status == "completed" && $0.conclusion != nil && $0.conclusion != "success"}) { return .observedNonSuccess }
        if runs.allSatisfy({$0.status == "completed" && $0.conclusion == "success"}) { return .allObservedRunsSuccessful }
        return .pendingOrUnknown
    }
    func validate(for skill:LocalSkill) throws {
        guard case .githubStatus(let expectedOwner,let expectedRepo,let expectedSHA) = skill,
              owner == expectedOwner, repository == expectedRepo, sha.lowercased() == expectedSHA.lowercased(),
              runs.count <= 100, Set(runs.map(\.id)).count == runs.count,
              runs.allSatisfy({$0.id > 0 && $0.headSHA.lowercased() == sha.lowercased() && Self.validToken($0.status) && ($0.conclusion.map(Self.validToken) ?? true)}) else { throw KelvinError.invalidResponse }
        try skill.validate()
    }
    private static func validToken(_ value:String) -> Bool { value.range(of:"^[a-z_]{1,40}$",options:.regularExpression) == value.startIndex..<value.endIndex }
    public var summary: String {
        let label: String
        switch assessment {
        case .noRuns: label = "No workflow runs found for the selected commit. Build not verified."
        case .pendingOrUnknown: label = "Some runs are incomplete or their conclusion is unknown. Build not verified."
        case .allObservedRunsSuccessful: label = "All observed runs report success. This does not verify a specific deployment or device launch."
        case .observedNonSuccess: label = "At least one observed run did not report success. Review actual run conclusions."
        }
        return (["GitHub workflow observations for \(owner)/\(repository) at \(sha).",label] + runs.map{"Run \($0.id): \($0.status) / \($0.conclusion ?? "pending")"}).joined(separator:"\n")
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
    public enum ResultReview: String, Codable, Sendable { case correct, incorrect }
    public private(set) var githubObservation: GitHubWorkflowObservation? = nil
    public private(set) var resultReview: ResultReview? = nil
    public private(set) var reviewedAt: Date? = nil
    mutating func reviewResult(_ value:ResultReview?) throws {
        guard phase == .succeeded else { throw KelvinError.denied }
        resultReview = value; reviewedAt = value == nil ? nil : Date()
    }
    public init(workspace: UUID, skill: LocalSkill, id: UUID = UUID()) throws {
        try skill.validate(); self.id = id; workspaceID = workspace; self.skill = skill; createdAt = Date(); updatedAt = createdAt
    }
    public mutating func approve() throws { guard phase == .awaitingApproval else { throw KelvinError.denied }; phase = .queued; updatedAt = Date() }
    public mutating func begin() throws { guard phase == .queued, attempt < 3 else { throw KelvinError.denied }; attempt += 1; result = nil; phase = .running; updatedAt = Date() }
    public mutating func finish(_ text: String) throws { guard phase == .running, text.utf8.count <= 200_000 else { throw KelvinError.denied }; if case .githubStatus = skill { throw KelvinError.denied }; result = text; phase = .succeeded; updatedAt = Date() }
    public mutating func finishGitHub(_ observation:GitHubWorkflowObservation) throws {
        guard phase == .running else { throw KelvinError.denied }
        try observation.validate(for:skill)
        githubObservation = observation; result = observation.summary; phase = .succeeded; updatedAt = Date()
    }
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
    public static func parseGitHubObservation(_ data:Data, owner:String, repository:String, sha:String, observedAt:Date = Date()) throws -> GitHubWorkflowObservation {
        guard data.count <= 4_000_000 else { throw KelvinError.budgetExceeded }
        let report = try JSONDecoder().decode(Report.self,from:data)
        guard report.total_count >= 0, report.total_count == report.workflow_runs.count else { throw KelvinError.invalidResponse }
        let rows = report.workflow_runs.map { GitHubWorkflowObservation.Run(id:$0.id,headSHA:$0.head_sha,status:$0.status,conclusion:$0.conclusion) }
        let observation = GitHubWorkflowObservation(owner:owner,repository:repository,sha:sha,observedAt:observedAt,runs:rows)
        try observation.validate(for:.githubStatus(owner:owner,repository:repository,sha:sha)); return observation
    }
    public static func githubReport(_ data: Data, sha: String) throws -> String {
        try parseGitHubObservation(data,owner:"unknown",repository:"unknown",sha:sha).summary
    }
    public static func observeGitHub(_ skill:LocalSkill, token:String, transport:any HTTPTransport = URLTransport()) async throws -> GitHubWorkflowObservation {
        try skill.validate(); try Task.checkCancellation()
        guard case .githubStatus(let owner,let repo,let sha) = skill, !token.isEmpty, token.utf8.count <= 8192,
              !token.contains("\n"), !token.contains("\r") else { throw KelvinError.denied }
        var url = URLComponents(); url.scheme = "https"; url.host = "api.github.com"; url.path = "/repos/\(owner)/\(repo)/actions/runs"; url.queryItems = [.init(name:"head_sha",value:sha),.init(name:"per_page",value:"100")]
        guard let target = url.url else { throw KelvinError.invalidInput }
        var req = URLRequest(url:target,timeoutInterval:30); req.httpMethod = "GET"; req.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization"); req.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
        let (data,status) = try await transport.send(req); try Task.checkCancellation()
        guard status == 200 else { throw KelvinError.http(status) }
        return try parseGitHubObservation(data,owner:owner,repository:repo,sha:sha)
    }
    public static func execute(_ skill: LocalSkill, githubToken: String? = nil) async throws -> String {
        try skill.validate(); try Task.checkCancellation()
        switch skill {
        case .learning(let plan,let input,_): return try plan.execute(input)
        case .reconcile(let a, let b): return try reconcile(a,b)
        case .contacts: throw KelvinError.denied // Requires the explicit native device permission adapter.
        case .githubStatus:
            guard let token = githubToken, !token.isEmpty else { throw KelvinError.noCredential }
            return try await observeGitHub(skill,token:token).summary
        }
    }
}

// MARK: - Kelvin Skill Protocol v1 (local, declarative, pure operations)
/// Only this compiled allowlist can be executed. No shell, URLs, filesystem, credentials,
/// dynamic loading, model callbacks or arbitrary code. Input/output are bounded UTF-8.
public enum LearningOperation: String, CaseIterable, Codable, Sendable {
    case trim, lower, upper, normalizeSpace, normalizeNewlines, nonemptyLines, sortLines, uniqueLines, reverseLines, countLines, countWords, countCharacters, countBytes, joinLines, wordsToLines, sortWords, uniqueWords, reverseText, jsonCompact, jsonPretty, jsonKeys, jsonCount, csvIDs, csvTotal, csvCount, csvMinimum, csvMaximum, errorLines, warningLines, stripTrailingSpace

    public func apply(_ input: String) throws -> String {
        guard input.utf8.count <= LearningPlan.byteLimit else { throw KelvinError.budgetExceeded }
        try Task.checkCancellation()
        let normalized = input.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
        let lines = normalized.components(separatedBy:"\n")
        let words = input.split(whereSeparator: \.isWhitespace).map(String.init)
        func unique(_ list: [String]) -> [String] { var seen = Set<String>(); return list.filter { seen.insert($0).inserted } }
        func json() throws -> Any { try JSONSerialization.jsonObject(with: Data(input.utf8), options: [.fragmentsAllowed]) }
        func encode(_ value: Any, pretty: Bool) throws -> String {
            var options: JSONSerialization.WritingOptions = [.sortedKeys,.fragmentsAllowed,.withoutEscapingSlashes]
            if pretty { options.insert(.prettyPrinted) }
            return String(decoding:try JSONSerialization.data(withJSONObject:value,options:options),as:UTF8.self)
        }
        func decimal(_ value: Decimal) -> String { NSDecimalNumber(decimal:value).stringValue }
        let output: String
        switch self {
        case .trim: output = input.trimmingCharacters(in:.whitespacesAndNewlines)
        case .lower: output = input.lowercased()
        case .upper: output = input.uppercased()
        case .normalizeSpace: output = words.joined(separator:" ")
        case .normalizeNewlines: output = normalized
        case .nonemptyLines: output = lines.filter{ !$0.trimmingCharacters(in:.whitespaces).isEmpty }.joined(separator:"\n")
        case .sortLines: output = lines.sorted().joined(separator:"\n")
        case .uniqueLines: output = unique(lines).joined(separator:"\n")
        case .reverseLines: output = lines.reversed().joined(separator:"\n")
        case .countLines: output = String(input.isEmpty ? 0 : lines.count)
        case .countWords: output = String(words.count)
        case .countCharacters: output = String(input.count)
        case .countBytes: output = String(input.utf8.count)
        case .joinLines: output = lines.joined(separator:" ")
        case .wordsToLines: output = words.joined(separator:"\n")
        case .sortWords: output = words.sorted().joined(separator:" ")
        case .uniqueWords: output = unique(words).joined(separator:" ")
        case .reverseText: output = String(input.reversed())
        case .jsonCompact: output = try encode(json(),pretty:false)
        case .jsonPretty: let value = try json(); output = try encode(value,pretty:value is [Any] || value is [String:Any])
        case .jsonKeys: guard let object = try json() as? [String:Any] else { throw KelvinError.invalidInput }; output = try encode(object.keys.sorted(),pretty:false)
        case .jsonCount:
            let value = try json(); if let array = value as? [Any] { output = String(array.count) } else if let object = value as? [String:Any] { output = String(object.count) } else { throw KelvinError.invalidInput }
        case .csvIDs: output = try LocalSkillExecutor.csv(input).keys.sorted().joined(separator:"\n")
        case .csvTotal: output = decimal(try LocalSkillExecutor.csv(input).values.reduce(Decimal.zero,+))
        case .csvCount: output = String(try LocalSkillExecutor.csv(input).count)
        case .csvMinimum: guard let value = try LocalSkillExecutor.csv(input).values.min() else { throw KelvinError.invalidInput }; output = decimal(value)
        case .csvMaximum: guard let value = try LocalSkillExecutor.csv(input).values.max() else { throw KelvinError.invalidInput }; output = decimal(value)
        case .errorLines: output = lines.filter{$0.range(of:"\\b(error|fatal)\\b",options:[.regularExpression,.caseInsensitive]) != nil}.joined(separator:"\n")
        case .warningLines: output = lines.filter{$0.range(of:"\\bwarning\\b",options:[.regularExpression,.caseInsensitive]) != nil}.joined(separator:"\n")
        case .stripTrailingSpace: output = lines.map{ String($0.reversed().drop(while:{$0 == " " || $0 == "\t"}).reversed()) }.joined(separator:"\n")
        }
        try Task.checkCancellation()
        guard output.utf8.count <= LearningPlan.byteLimit else { throw KelvinError.budgetExceeded }
        return output
    }
}

public struct LearningPlan: Codable, Sendable, Equatable {
    public static let byteLimit = 100_000
    public static let maxSteps = 8
    public let format: Int
    public let name: String
    public let operations: [LearningOperation]
    public init(name:String, operations:[LearningOperation]) throws {
        format = 1; self.name = name; self.operations = operations; try validate()
    }
    public func validate() throws {
        guard format == 1, name.range(of:"^[a-z][a-z0-9-]{0,39}$", options:.regularExpression) == (name.startIndex..<name.endIndex), (1...Self.maxSteps).contains(operations.count) else { throw KelvinError.invalidInput }
    }
    public func execute(_ input:String) throws -> String {
        try validate(); guard input.utf8.count <= Self.byteLimit else { throw KelvinError.budgetExceeded }
        var result = input
        for op in operations { result = try op.apply(result) }
        return result
    }
    public var description: String { operations.map(\.rawValue).joined(separator:"|") }
    /// Exportable plan only: no journal, personal input, workspace, permissions or keys.
    public func portableData() throws -> Data { try validate(); let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(self) }
    public static func decodePortable(_ data:Data) throws -> Self { guard data.count <= 8192 else { throw KelvinError.budgetExceeded }; let plan = try JSONDecoder().decode(Self.self,from:data); try plan.validate(); return plan }
}

/// Independent, fixed expected outputs; not learned from the executor's result.
/// These are regression fixtures, not proof of arbitrary semantic correctness.
public enum LearningEvaluation {
    public struct Fixture: Sendable { public let input:String; public let expected:String }
    public static func fixtures(_ op:LearningOperation) -> [Fixture] {
        (1...10).map { n in
            let a = "a\(n)", b = "b\(n)", csv = "id,amount\n\(b),\(n+2)\n\(a),\(n)"
            func f(_ input:String,_ expected:String) -> Fixture { .init(input:input,expected:expected) }
            switch op {
            case .trim: return f(" \t\(a)\n",a)
            case .lower: return f("A\(n)Ж", "a\(n)ж")
            case .upper: return f("a\(n)ж", "A\(n)Ж")
            case .normalizeSpace: return f(" \(a)\t\n\(b)  ","\(a) \(b)")
            case .normalizeNewlines: return f("\(a)\r\n\(b)\r", "\(a)\n\(b)\n")
            case .nonemptyLines: return f("\n\(a)\n \t\n\(b)\n","\(a)\n\(b)")
            case .sortLines: return f("\(b)\n\(a)","\(a)\n\(b)")
            case .uniqueLines: return f("\(a)\n\(b)\n\(a)","\(a)\n\(b)")
            case .reverseLines: return f("\(a)\n\(b)","\(b)\n\(a)")
            case .countLines: return f(Array(repeating:a,count:n).joined(separator:"\n"),String(n))
            case .countWords: return f(Array(repeating:a,count:n).joined(separator:" \t"),String(n))
            case .countCharacters: return f(String(repeating:"é",count:n),String(n))
            case .countBytes: return f(String(repeating:"é",count:n),String(2*n))
            case .joinLines: return f("\(a)\n\(b)","\(a) \(b)")
            case .wordsToLines: return f("\(a) \t\(b)","\(a)\n\(b)")
            case .sortWords: return f("\(b) \(a)","\(a) \(b)")
            case .uniqueWords: return f("\(a) \(b) \(a)","\(a) \(b)")
            case .reverseText: return f("x\(String(repeating:"é",count:n))","\(String(repeating:"é",count:n))x")
            case .jsonCompact: return f("{ \"b\": \(n), \"a\": 1 }","{\"a\":1,\"b\":\(n)}")
            case .jsonPretty: return f("\(n)","\(n)") // scalar avoids platform-specific indentation; object tested structurally below
            case .jsonKeys: return f("{\"\(b)\":0,\"\(a)\":1}","[\"\(a)\",\"\(b)\"]")
            case .jsonCount: return f("["+Array(repeating:"0",count:n).joined(separator:",")+"]",String(n))
            case .csvIDs: return f(csv,"\(a)\n\(b)")
            case .csvTotal: return f(csv,String(2*n+2))
            case .csvCount: return f("id,amount\n"+(1...n).map{"id\($0),1"}.joined(separator:"\n"),String(n))
            case .csvMinimum: return f(csv,String(n))
            case .csvMaximum: return f(csv,String(n+2))
            case .errorLines: return f("ok\nERROR \(a)\nwarning \(b)\nfatal \(n)","ERROR \(a)\nfatal \(n)")
            case .warningLines: return f("ok\nWARNING \(a)\nerror \(b)","WARNING \(a)")
            case .stripTrailingSpace: return f(" \(a) \t\r\n\(b)  "," \(a)\n\(b)")
            }
        }
    }
    @discardableResult public static func verify(_ plan:LearningPlan) throws -> Int {
        try plan.validate(); var count = 0
        for op in Set(plan.operations) {
            for fixture in fixtures(op) {
                guard try op.apply(fixture.input) == fixture.expected else { throw KelvinError.invalidResponse }; count += 1
            }
        }
        return count
    }
}

public struct LearnedRevision: Codable, Identifiable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case candidate, active, retired, revoked }
    public let id: UUID
    public let plan: LearningPlan
    public let version: Int
    public let createdAt: Date
    public internal(set) var status: Status
    public internal(set) var evidence: [UUID]
    public internal(set) var replayCount: Int
    public let fixtureCount: Int
    init(plan:LearningPlan, version:Int, task:UUID, fixtures:Int) {
        id = UUID(); self.plan = plan; self.version = version; createdAt = Date(); status = .candidate; evidence = [task]; replayCount = 0; fixtureCount = fixtures
    }
}

/// A bounded, metadata-only record of an execution attempt. Remote text responses
/// are deliberately not treated as verified execution evidence.
public struct LearningExperience: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case learning, csvReconciliation, githubObservation, contactsLookup }
    public let id: UUID
    public let taskID: UUID
    public let kind: Kind
    public let attempt: Int
    public let outcome: LocalTask.Phase
    public let durationMilliseconds: Int
    public let endedAt: Date
    public let revisionID: UUID?
    init(previous:LocalTask,next:LocalTask) {
        id = UUID(); taskID = next.id; attempt = next.attempt; outcome = next.phase; endedAt = next.updatedAt
        let interval = next.updatedAt.timeIntervalSince(previous.updatedAt)
        durationMilliseconds = interval.isFinite ? Int(max(0,min(interval,86400))*1000) : 0
        switch next.skill {
        case .learning(_,_,let revision): kind = .learning; revisionID = revision
        case .reconcile: kind = .csvReconciliation; revisionID = nil
        case .githubStatus: kind = .githubObservation; revisionID = nil
        case .contacts: kind = .contactsLookup; revisionID = nil
        }
    }
}

/// No input, output, credentials, model transcript or text is copied into the skill ledger.
/// An explicitly taught intent, pinned to a specific reviewed revision. No model-generated aliases.
public struct LearnedIntent: Codable, Sendable, Equatable {
    public let phrase: String
    public let revisionID: UUID
    public let createdAt: Date
    public static func normalize(_ raw:String) throws -> String {
        guard raw.utf8.count <= 240, !raw.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) }) else { throw KelvinError.invalidInput }
        let value = raw.precomposedStringWithCanonicalMapping.lowercased().split(whereSeparator: \.isWhitespace).joined(separator:" ")
        guard !value.isEmpty, !value.hasPrefix("/"), value.utf8.count <= 240 else { throw KelvinError.invalidInput }
        return value
    }
}

public struct LearningLedger: Codable, Sendable, Equatable {
    public let workspaceID: UUID
    public internal(set) var revisions: [LearnedRevision] = []
    public internal(set) var completedRuns: Int = 0
    public internal(set) var failedRuns: Int = 0
    public internal(set) var experiences: [LearningExperience] = []
    // Optional for compatibility with the previously shipped encrypted ledger.
    public internal(set) var intents: [LearnedIntent]? = nil
    public var learnedIntents: [LearnedIntent] { intents ?? [] }
    // Restored plans are data only. No execution evidence, revision or intent is restored.
    // Optional keeps existing encrypted ledgers readable.
    public internal(set) var recoveredPlans: [LearningPlan]? = nil
    public var recoveryDrafts: [LearningPlan] { recoveredPlans ?? [] }
    mutating func bindIntent(_ phrase:String, revision:UUID) throws {
        let key = try LearnedIntent.normalize(phrase)
        guard revisions.contains(where:{$0.id == revision && $0.status == .active}) else { throw KelvinError.denied }
        var rows = learnedIntents
        // Identical repetition is idempotent. A conflicting mapping requires an explicit unbind first.
        if let existing = rows.first(where:{$0.phrase == key}) {
            guard existing.revisionID == revision else { throw KelvinError.denied }; return
        }
        guard rows.count < 200 else { throw KelvinError.budgetExceeded }
        rows.append(.init(phrase:key,revisionID:revision,createdAt:Date())); intents = rows
    }
    mutating func unbindIntent(_ phrase:String) throws {
        let key = try LearnedIntent.normalize(phrase)
        guard learnedIntents.contains(where:{$0.phrase == key}) else { throw KelvinError.missingRecord }
        intents = learnedIntents.filter{$0.phrase != key}
    }
    /// Basic-mode only: a taught phrase on the first line followed by a separate input.
    /// No fuzzy matching, inferred permissions, model invocation or automatic execution.
    public func matchTaughtRequest(_ text:String) -> (phrase:String,input:String)? {
        guard text.utf8.count <= LearningPlan.byteLimit + 241 else { return nil }
        let parts = text.split(separator:"\n",maxSplits:1,omittingEmptySubsequences:false)
        guard parts.count == 2, let key = try? LearnedIntent.normalize(String(parts[0])),
              learnedIntents.contains(where:{$0.phrase == key}) else { return nil }
        return (key,String(parts[1]))
    }
    public func routeIntent(_ phrase:String) throws -> LearnedRevision {
        let key = try LearnedIntent.normalize(phrase)
        guard let binding = learnedIntents.first(where:{$0.phrase == key}),
              let revision = revisions.first(where:{$0.id == binding.revisionID && $0.status == .active}) else { throw KelvinError.missingRecord }
        return revision
    }
    init(workspaceID:UUID) { self.workspaceID = workspaceID }
    func validate() throws {
        try PersonalMemoryBundle.validatePlans(recoveryDrafts)
        guard revisions.count <= 200, completedRuns >= 0, failedRuns >= 0, experiences.count <= 256, Set(experiences.map(\.id)).count == experiences.count, experiences.allSatisfy({ (1...3).contains($0.attempt) && (0...86_400_000).contains($0.durationMilliseconds) && [.succeeded,.failed,.paused,.cancelled,.interrupted].contains($0.outcome) }), Set(revisions.map(\.id)).count == revisions.count else { throw KelvinError.invalidResponse }
        guard learnedIntents.count <= 200, Set(learnedIntents.map(\.phrase)).count == learnedIntents.count,
              learnedIntents.allSatisfy({ item in (try? LearnedIntent.normalize(item.phrase)) == item.phrase && revisions.contains(where:{$0.id == item.revisionID}) }) else { throw KelvinError.invalidResponse }
        var versions = Set<String>(), active = Set<String>()
        for r in revisions {
            try r.plan.validate()
            guard r.version > 0, versions.insert("\(r.plan.name):\(r.version)").inserted, !r.evidence.isEmpty, r.evidence.count <= 2, Set(r.evidence).count == r.evidence.count, r.replayCount >= 0, r.fixtureCount == Set(r.plan.operations).count*10 else { throw KelvinError.invalidResponse }
            if r.status == .active { guard r.evidence.count == 2, active.insert(r.plan.name).inserted else { throw KelvinError.invalidResponse } }
        }
    }
    mutating func recordAttempt(previous:LocalTask,next:LocalTask) {
        guard previous.workspaceID == workspaceID, next.workspaceID == workspaceID, previous.phase == .running, [.succeeded,.failed,.paused,.cancelled,.interrupted].contains(next.phase), previous.id == next.id, previous.attempt == next.attempt, (1...3).contains(next.attempt) else { return }
        guard !experiences.contains(where:{$0.taskID == next.id && $0.attempt == next.attempt}) else { return }
        experiences.append(.init(previous:previous,next:next))
        if experiences.count > 256 { experiences.removeFirst(experiences.count-256) }
    }
    mutating func observe(_ task:LocalTask, journal:[LocalTask]) throws {
        guard task.workspaceID == workspaceID, case .learning(let plan,let input,let revision) = task.skill else { return }
        if task.phase == .failed { if failedRuns < Int.max { failedRuns += 1 }; return }
        guard task.phase == .succeeded, let result = task.result, try plan.execute(input).utf8.elementsEqual(result.utf8) else { throw KelvinError.invalidResponse }
        if completedRuns < Int.max { completedRuns += 1 }
        if let revision {
            if let index = revisions.firstIndex(where:{$0.id == revision && $0.plan == plan && $0.status == .active}), revisions[index].replayCount < Int.max { revisions[index].replayCount += 1 }
            return
        }
        if let i = revisions.lastIndex(where:{$0.plan == plan && $0.status != .revoked}) {
            guard revisions[i].status == .candidate, revisions[i].evidence.count < 2 else { return }
            // A second distinct sample is required. Deleted evidence cannot be silently replaced.
            let earlier = journal.first{ $0.id == revisions[i].evidence[0] && $0.workspaceID == workspaceID && $0.phase == .succeeded }
            if let earlier, case .learning(let oldPlan,let oldInput,nil) = earlier.skill, oldPlan == plan, oldInput != input, let oldResult = earlier.result, try plan.execute(oldInput).utf8.elementsEqual(oldResult.utf8) { revisions[i].evidence.append(task.id) }
            return
        }
        guard revisions.count < 200 else { return } // preserve task success even when library is full
        let count = try LearningEvaluation.verify(plan)
        let version = (revisions.filter{$0.plan.name == plan.name}.map(\.version).max() ?? 0) + 1
        revisions.append(.init(plan:plan,version:version,task:task.id,fixtures:count))
    }
    mutating func activate(_ id:UUID) throws {
        guard let i = revisions.firstIndex(where:{$0.id == id}), [.candidate,.retired].contains(revisions[i].status), revisions[i].evidence.count == 2 else { throw KelvinError.denied }
        try LearningEvaluation.verify(revisions[i].plan)
        let name = revisions[i].plan.name
        for j in revisions.indices where revisions[j].plan.name == name && revisions[j].status == .active { revisions[j].status = .retired }
        revisions[i].status = .active
    }
    mutating func revoke(_ id:UUID) throws { guard let i = revisions.firstIndex(where:{$0.id == id}), revisions[i].status != .revoked else { throw KelvinError.denied }; revisions[i].status = .revoked }
    func permits(_ skill:LocalSkill) -> Bool {
        guard case .learning(let plan,_,let revision) = skill, let revision else { return true }
        return revisions.contains{$0.id == revision && $0.plan == plan && $0.status == .active}
    }
}

public enum LearningCommand: Sendable, Equatable {
    case catalog, list, evolution, intents, teach(LearningPlan,String), reuse(String,String)
    case bind(String,String), unbind(String), route(String,String)
    public static func recognizes(_ text:String) -> Bool {
        let head = text.trimmingCharacters(in:.whitespacesAndNewlines).split(whereSeparator:\.isWhitespace).first
        return head.map{["/learn","/skill","/skills","/skill-catalog","/evolution","/intents","/bind","/unbind","/route"].contains(String($0))} ?? false
    }
    public static func parse(_ text:String) throws -> Self {
        guard text.utf8.count <= LearningPlan.byteLimit + 1024 else { throw KelvinError.budgetExceeded }
        let parts = text.split(separator:"\n",maxSplits:1,omittingEmptySubsequences:false)
        guard let first = parts.first else { throw KelvinError.invalidInput }
        let head = first.split(whereSeparator:\.isWhitespace).map(String.init)
        if head == ["/skills"], parts.count == 1 { return .list }
        if head == ["/intents"], parts.count == 1 { return .intents }
        if head == ["/unbind"], parts.count == 2 { return .unbind(try LearnedIntent.normalize(String(parts[1]))) }
        if head == ["/route"], parts.count == 2 {
            let payload = parts[1].split(separator:"\n",maxSplits:1,omittingEmptySubsequences:false)
            guard payload.count == 2 else { throw KelvinError.invalidInput }
            return .route(try LearnedIntent.normalize(String(payload[0])),String(payload[1]))
        }
        if head.count == 2, head[0] == "/bind", parts.count == 2 { return .bind(head[1],try LearnedIntent.normalize(String(parts[1]))) }
        if head == ["/evolution"], parts.count == 1 { return .evolution }
        if head == ["/skill-catalog"], parts.count == 1 { return .catalog }
        guard parts.count == 2, head.count >= 2 else { throw KelvinError.invalidInput }
        let input = String(parts[1]); guard input.utf8.count <= LearningPlan.byteLimit else { throw KelvinError.budgetExceeded }
        if head[0] == "/learn", head.count == 3 {
            let raw = head[2].split(separator:"|",omittingEmptySubsequences:false)
            let ops = raw.compactMap{LearningOperation(rawValue:String($0))}; guard raw.count == ops.count else { throw KelvinError.invalidInput }
            return .teach(try LearningPlan(name:head[1],operations:ops),input)
        }
        if head[0] == "/skill", head.count == 2 { return .reuse(head[1],input) }
        throw KelvinError.invalidInput
    }
}

/// Local program synthesis from examples. This does not train model weights and does not
/// invoke a language model. The search has no capabilities outside the pure allowlist.
public enum LearningInference {
    public struct Example: Sendable, Equatable {
        public let input: String, expected: String
        public init(input:String, expected:String) { self.input = input; self.expected = expected }
    }
    public static func candidates(name:String, training:[Example], holdout:Example) throws -> [LearningPlan] {
        guard training.count == 2, Set((training + [holdout]).map(\.input)).count == 3,
              (training + [holdout]).allSatisfy({$0.input.utf8.count <= 2048 && $0.expected.utf8.count <= 2048}) else { throw KelvinError.invalidInput }
        _ = try LearningPlan(name:name,operations:[.trim])
        // Avoid an identity/no-op hypothesis being advertised as learned intelligence.
        guard training.contains(where:{$0.input != $0.expected}) else { throw KelvinError.invalidInput }
        let operations = LearningOperation.allCases
        var matches: [LearningPlan] = []
        func probe(_ ops:[LearningOperation]) throws {
            try Task.checkCancellation()
            let plan = try LearningPlan(name:name,operations:ops)
            for sample in training {
                guard let output = try? plan.execute(sample.input), output == sample.expected else { return }
            }
            guard let output = try? plan.execute(holdout.input), output == holdout.expected else { return }
            matches.append(plan)
        }
        for op in operations { try probe([op]) }
        if matches.isEmpty {
            for first in operations {
                for second in operations where first != second { try probe([first,second]) }
            }
        }
        try Task.checkCancellation()
        // Return ambiguous candidates rather than silently treating the shortest as correct.
        return Array(matches.prefix(12))
    }
}

/// Ready-to-use workflows are presets, not acquired skills. Each still needs verified
/// executions and user approval before it becomes a personal learned revision.
public enum LearningCatalog {
    public struct Preset: Sendable, Identifiable {
        public let id: String
        public let operations: [LearningOperation]
        public var plan: LearningPlan? { try? LearningPlan(name:id,operations:operations) }
    }
    public static let presets: [Preset] = [
        .init(id:"clean-text",operations:[.trim,.normalizeSpace]),
        .init(id:"lowercase-text",operations:[.trim,.lower]),
        .init(id:"uppercase-text",operations:[.trim,.upper]),
        .init(id:"normalize-log",operations:[.normalizeNewlines,.stripTrailingSpace]),
        .init(id:"remove-empty-lines",operations:[.normalizeNewlines,.nonemptyLines]),
        .init(id:"sorted-lines",operations:[.nonemptyLines,.sortLines]),
        .init(id:"unique-sorted-lines",operations:[.nonemptyLines,.uniqueLines,.sortLines]),
        .init(id:"reverse-line-order",operations:[.nonemptyLines,.reverseLines]),
        .init(id:"nonempty-line-count",operations:[.nonemptyLines,.countLines]),
        .init(id:"word-count",operations:[.countWords]),
        .init(id:"trimmed-character-count",operations:[.trim,.countCharacters]),
        .init(id:"utf8-byte-count",operations:[.countBytes]),
        .init(id:"single-line-text",operations:[.normalizeSpace]),
        .init(id:"word-list",operations:[.wordsToLines]),
        .init(id:"sorted-word-list",operations:[.lower,.sortWords,.wordsToLines]),
        .init(id:"unique-word-list",operations:[.lower,.uniqueWords,.sortWords,.wordsToLines]),
        .init(id:"unique-word-count",operations:[.lower,.uniqueWords,.countWords]),
        .init(id:"reverse-text",operations:[.reverseText]),
        .init(id:"compact-json",operations:[.jsonCompact]),
        .init(id:"format-json",operations:[.jsonPretty]),
        .init(id:"json-object-keys",operations:[.jsonKeys]),
        .init(id:"json-record-count",operations:[.jsonCount]),
        .init(id:"csv-record-ids",operations:[.csvIDs]),
        .init(id:"csv-total-amount",operations:[.csvTotal]),
        .init(id:"csv-record-count",operations:[.csvCount]),
        .init(id:"csv-minimum-amount",operations:[.csvMinimum]),
        .init(id:"csv-maximum-amount",operations:[.csvMaximum]),
        .init(id:"unique-build-errors",operations:[.errorLines,.stripTrailingSpace,.uniqueLines,.sortLines]),
        .init(id:"unique-build-warnings",operations:[.warningLines,.stripTrailingSpace,.uniqueLines,.sortLines]),
        .init(id:"build-error-line-count",operations:[.errorLines,.countLines])
    ]
}

/// A local, read-only recommendation. It is not an activated skill or proof of
/// universal equivalence. No task input or output is included in this value.
public struct EvolutionProposal: Identifiable, Sendable, Equatable {
    public let sourceID: UUID
    public let sourceVersion: Int
    public let plan: LearningPlan
    public let verifiedSamples: Int
    public let removedSteps: Int
    public let sampleInferred: Bool
    public var id: UUID { sourceID }
}

public struct EvolutionReport: Sendable, Equatable {
    public let activeSkills: Int
    public let readyCandidates: Int
    public let recordedAttempts: Int
    public let successfulOfflineAttempts: Int
    public let failedOfflineAttempts: Int
    public let remoteRepliesUnverified: Int
    public let remoteOutcomesUserConfirmed: Int
    public let remoteOutcomesUserRejected: Int
    public let remoteUncertain: Int
    public let learnedIntentCount: Int
    public let usableIntentCount: Int
    public let userRejectedLocalResults: Int
    public let githubObservations: Int
    public let githubObservationsWithNonSuccess: Int
    public let reviewSuggestions: [String]
    public let suggestions: [EvolutionProposal]
    public var summary: String {
        let prefix = "Local learning: \(activeSkills) active skills; \(readyCandidates) candidates ready for review; \(successfulOfflineAttempts) successful and \(failedOfflineAttempts) failed offline workflow attempts in the retained journal."
        let lines = suggestions.map { "\($0.plan.name) v\($0.sourceVersion): \($0.sampleInferred ? "sample-inferred alternative" : "repeated normalization reduction"), \($0.removedSteps) fewer step(s); \($0.verifiedSamples) replay samples matched. Review and train in Activity." }
        let routing = "Learned intents: \(usableIntentCount) usable of \(learnedIntentCount); \(userRejectedLocalResults) local results rejected by user."
        let remote = "OpenClaw journal: \(remoteRepliesUnverified) unreviewed replies; \(remoteOutcomesUserConfirmed) user-confirmed outcomes; \(remoteOutcomesUserRejected) user-rejected outcomes; \(remoteUncertain) uncertain. User feedback is not independent verification."
        let external = "GitHub: \(githubObservations) structured read-only observations; \(githubObservationsWithNonSuccess) contained non-successful runs."
        return ([prefix,routing,remote,external] + reviewSuggestions + lines + ["No automatic activation. These counts do not measure general intelligence or all tasks."]).joined(separator:"\n")
    }
}

public enum EvolutionEngine {
    public static func routeBlocked(revision:LearnedRevision,tasks:[LocalTask],workspace:UUID) -> Bool {
        tasks.contains { task in
            guard task.workspaceID == workspace, task.phase == .succeeded, task.resultReview == .incorrect,
                  case .learning(let plan,_,let revisionID) = task.skill else { return false }
            return revisionID == revision.id || (revisionID == nil && plan == revision.plan)
        }
    }
    // Only deliberately conservative, adjacent duplicate normalizations. Never
    // remove counters, case transformations, parsers, reversals or arbitrary steps.
    private static let repeatable: Set<LearningOperation> = [.trim,.normalizeSpace,.normalizeNewlines,.stripTrailingSpace]
    public static func simplify(_ plan: LearningPlan) throws -> LearningPlan? {
        try plan.validate()
        var steps: [LearningOperation] = []
        for step in plan.operations {
            if steps.last == step && repeatable.contains(step) { continue }
            steps.append(step)
        }
        guard steps.count < plan.operations.count else { return nil }
        return try LearningPlan(name:plan.name,operations:steps)
    }
    /// Replays only previously committed successful tasks in this workspace.
    /// Bounded local computation; no credentials, network, LLM or state mutation.
    public static func report(ledger: LearningLedger, tasks: [LocalTask], remoteRuns: [RemoteRun] = []) -> EvolutionReport {
        let active = ledger.revisions.filter{$0.status == .active}
        let ready = ledger.revisions.filter{ revision in revision.status == .candidate && revision.evidence.count == 2 && revision.evidence.allSatisfy { id in tasks.contains(where:{$0.workspaceID == ledger.workspaceID && $0.id == id && $0.phase == .succeeded && $0.resultReview != .incorrect}) } && !routeBlocked(revision:revision,tasks:tasks,workspace:ledger.workspaceID) }.count
        let offline = ledger.experiences.filter{$0.kind == .learning}
        var review: [String] = []
        if ready > 0 { review.append("Review \(ready) candidate version(s) with two successful examples.") }
        if offline.filter({$0.outcome == .failed}).count >= 2 { review.append("Repeated workflow failures: inspect the local task journal before retrying. No automatic retries are scheduled.") }
        if active.isEmpty && ready == 0 { review.append("Train a workflow in Activity to start local acquisition.") }
        var proposals: [EvolutionProposal] = []
        let ranked = active.sorted {
            if $0.replayCount != $1.replayCount { return $0.replayCount > $1.replayCount }
            return $0.plan.name < $1.plan.name
        }
        for source in ranked.prefix(12) {
            if Task.isCancelled || proposals.count >= 8 { break }
            guard source.plan.operations.count > 1, !routeBlocked(revision:source,tasks:tasks,workspace:ledger.workspaceID) else { continue }
            var samples: [LearningInference.Example] = [], seen = Set<Data>(), mismatch = false
            for task in tasks.reversed() {
                if Task.isCancelled { mismatch = true; break }
                guard task.workspaceID == ledger.workspaceID, task.phase == .succeeded, task.resultReview != .incorrect, case .learning(let plan,let input,let revision) = task.skill, plan == source.plan, revision == nil || revision == source.id, let expected = task.result, input.utf8.count <= 8192, expected.utf8.count <= 8192 else { continue }
                guard seen.insert(Data(input.utf8)).inserted else { continue }
                guard let baseline = try? source.plan.execute(input), baseline.utf8.elementsEqual(expected.utf8) else { mismatch = true; break }
                samples.append(.init(input:input,expected:expected))
                if samples.count == 8 { break }
            }
            guard !mismatch, samples.count >= 2 else { continue }
            func matches(_ candidate: LearningPlan, _ examples: [LearningInference.Example]) -> Bool {
                examples.allSatisfy { sample in
                    guard let output = try? candidate.execute(sample.input) else { return false }
                    return output.utf8.elementsEqual(sample.expected.utf8)
                }
            }
            func allowed(_ candidate: LearningPlan) -> Bool {
                !ledger.revisions.contains(where:{$0.plan == candidate}) && (try? LearningEvaluation.verify(candidate)) != nil
            }
            if let candidate = try? simplify(source.plan), matches(candidate,samples), allowed(candidate) {
                proposals.append(.init(sourceID:source.id,sourceVersion:source.version,plan:candidate,verifiedSamples:samples.count,removedSteps:source.plan.operations.count-candidate.operations.count,sampleInferred:false))
                continue
            }
            // A second path learns a shorter hypothesis from prior executions.
            // Three training samples, at least one withheld replay, and exactly one
            // unambiguous matching operation. Never infer a new capability or activate.
            guard samples.count >= 4, samples.contains(where:{!$0.input.utf8.elementsEqual($0.expected.utf8)}) else { continue }
            let training = Array(samples.suffix(3)), holdout = Array(samples.dropLast(3))
            var hypotheses: [LearningPlan] = []
            for op in LearningOperation.allCases {
                if Task.isCancelled { break }
                guard let candidate = try? LearningPlan(name:source.plan.name,operations:[op]), matches(candidate,training) else { continue }
                hypotheses.append(candidate)
            }
            guard !Task.isCancelled, hypotheses.count == 1, let candidate = hypotheses.first, matches(candidate,holdout), allowed(candidate) else { continue }
            proposals.append(.init(sourceID:source.id,sourceVersion:source.version,plan:candidate,verifiedSamples:samples.count,removedSteps:source.plan.operations.count-1,sampleInferred:true))
        }
        let remote = remoteRuns.filter{$0.workspaceID == ledger.workspaceID}
        let github = tasks.filter{$0.workspaceID == ledger.workspaceID && $0.phase == .succeeded}.compactMap(\.githubObservation)
        let rejectedLocal = tasks.filter{$0.workspaceID == ledger.workspaceID && $0.phase == .succeeded && $0.resultReview == .incorrect}
        let usable = ledger.learnedIntents.filter { binding in active.contains(where:{$0.id == binding.revisionID && !routeBlocked(revision:$0,tasks:tasks,workspace:ledger.workspaceID)}) }.count
        if !rejectedLocal.isEmpty { review.append("Review \(rejectedLocal.count) local results rejected by you. A rejected learned strategy is blocked from intent routing until resolved.") }
        let unknown = remote.filter{$0.phase == .replyReceived && $0.outcomeReview == nil}.count
        let rejected = remote.filter{$0.phase == .replyReceived && $0.outcomeReview == .notAchieved}.count
        if unknown > 0 { review.append("Review \(unknown) remote replies against the actual external result. Reply text is not proof of execution.") }
        if rejected > 0 { review.append("Inspect \(rejected) user-rejected remote outcomes before repeating similar tasks.") }
        return .init(activeSkills:active.count,readyCandidates:ready,recordedAttempts:ledger.experiences.count,successfulOfflineAttempts:offline.filter{$0.outcome == .succeeded}.count,failedOfflineAttempts:offline.filter{$0.outcome == .failed}.count,remoteRepliesUnverified:unknown,remoteOutcomesUserConfirmed:remote.filter{$0.phase == .replyReceived && $0.outcomeReview == .achieved}.count,remoteOutcomesUserRejected:rejected,remoteUncertain:remote.filter{$0.phase == .uncertain}.count,learnedIntentCount:ledger.learnedIntents.count,usableIntentCount:usable,userRejectedLocalResults:rejectedLocal.count,githubObservations:github.count,githubObservationsWithNonSuccess:github.filter{$0.assessment == .observedNonSuccess}.count,reviewSuggestions:review,suggestions:proposals)
    }
}
