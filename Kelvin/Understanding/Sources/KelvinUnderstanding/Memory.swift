import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum MemoryCategory: String, Codable, CaseIterable, Sendable {
    case identity, behavior, preference, semantic, episodic, procedural, decision, project, goal, feedback, relationship, conversation
}
public enum MemoryStatus: String, Codable, Sendable { case candidate, confirmed }
public enum MemorySharing: String, Codable, Sendable { case local, model }
public enum MemoryError: Error, Equatable { case invalid, sensitive, conflict, missing, scope, unsupported, oversized }
public struct MemoryScope: Codable, Hashable, Sendable {
    public let account: UUID
    public let workspace: UUID?
    public init(account: UUID, workspace: UUID? = nil) { self.account = account; self.workspace = workspace }
}
public struct MemorySource: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case user, inferred, imported, feedback }
    public let kind: Kind
    public let event: UUID
    public let date: Date
    public init(kind: Kind, event: UUID, date: Date = Date()) { self.kind = kind; self.event = event; self.date = date }
}
public struct MemoryRevision: Codable, Equatable, Sendable {
    public let value: String
    public let source: MemorySource
    public let status: MemoryStatus
    public let date: Date
}
public struct MemoryFact: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let scope: MemoryScope
    public let category: MemoryCategory
    public let subject: String
    public let predicate: String
    public var value: String
    public var source: MemorySource
    public var status: MemoryStatus
    public var sharing: MemorySharing
    public var modified: Date
    public var expires: Date?
    public var revision: Int
    public var history: [MemoryRevision]
}
public struct MemoryInput: Codable, Equatable, Sendable {
    public let category: MemoryCategory
    public let subject: String
    public let predicate: String
    public let value: String
    public let source: MemorySource
    public let expires: Date?
    public init(category: MemoryCategory, subject: String, predicate: String, value: String, source: MemorySource, expires: Date? = nil) {
        self.category = category; self.subject = subject; self.predicate = predicate; self.value = value; self.source = source; self.expires = expires
    }
}
public struct MemorySnapshot: Codable, Sendable {
    public let schema: Int
    public let scope: MemoryScope
    public let facts: [MemoryFact]
    // Optional fields preserve version-one backup compatibility.
    public var pending: [LearningCandidate]? = nil
    public var processed: [UUID]? = nil
}
public enum MemoryText {
    public static func canonical(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "ʻ", with: "'").replacingOccurrences(of: "’", with: "'").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
    public static func terms(_ text: String) -> Set<String> {
        Set(canonical(text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 2 })
    }
    // Defense in depth only. Never use this heuristic as proof a text contains no secrets.
    public static func containsLikelySecret(_ text: String) -> Bool {
        let patterns = [#"(?i)-----BEGIN [A-Z ]*PRIVATE KEY-----"#, #"(?i)\b(?:sk-(?:proj-)?[a-z0-9_-]{12,}|gh[pousr]_[a-z0-9_]{12,}|github_pat_[a-z0-9_]{12,}|AIza[a-z0-9_-]{20,})\b"#, #"(?i)\b(?:password|passwd|passphrase|api[ _-]?key|access[ _-]?token|refresh[ _-]?token|token|пароль|токен|parol|maxfiy kalit)\s*[:=]\s*\S+"#, #"(?i)\bBearer\s+[a-z0-9._~-]{8,}"#]
        return patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }
    static func validate(_ text: String, maxBytes: Int) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= maxBytes, !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0.value != 10 && $0.value != 9 }) else { throw MemoryError.invalid }
        guard !containsLikelySecret(text) else { throw MemoryError.sensitive }
    }
}
public actor MemoryEngine {
    public nonisolated let scope: MemoryScope
    private let file: URL
    private var lastCommittedData: Data?
    private var facts: [MemoryFact]
    private var pending: [LearningCandidate] = []
    private var processed: [UUID] = []
    private let maxArchiveBytes = 32 * 1024 * 1024
    // Caller must derive scope from a trusted session, never from model output.
    // Use a separate file per scope, outside caches and shared groups.
    public init(scope: MemoryScope, directory: URL) throws {
        self.scope = scope
        let folder = directory.appendingPathComponent(scope.account.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #if os(iOS) || os(tvOS) || os(watchOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: folder.path)
        #endif
        self.file = folder.appendingPathComponent((scope.workspace?.uuidString ?? "personal") + ".json")
        if FileManager.default.fileExists(atPath: file.path) {
            let bytes = try Data(contentsOf: file)
            guard bytes.count <= 32 * 1024 * 1024 else { throw MemoryError.oversized }
            let snapshot = try JSONDecoder().decode(MemorySnapshot.self, from: bytes)
            try Self.validate(snapshot, scope: scope)
            facts = snapshot.facts
            lastCommittedData = bytes
            pending = snapshot.pending ?? []; processed = snapshot.processed ?? []
        } else { facts = []; lastCommittedData = nil }
    }
    private static func key(_ category: MemoryCategory, _ subject: String, _ predicate: String) -> String {
        [category.rawValue, MemoryText.canonical(subject), MemoryText.canonical(predicate)].joined(separator: "\u{001F}")
    }
    private static func validate(_ snapshot: MemorySnapshot, scope: MemoryScope) throws {
        guard snapshot.schema == 1 else { throw MemoryError.unsupported }
        guard snapshot.scope == scope else { throw MemoryError.scope }
        guard Set(snapshot.facts.map(\.id)).count == snapshot.facts.count,
              Set(snapshot.facts.map { key($0.category, $0.subject, $0.predicate) }).count == snapshot.facts.count else { throw MemoryError.invalid }
        let proposals = snapshot.pending ?? [], events = snapshot.processed ?? []
        guard proposals.count <= 256, events.count <= 4096, Set(events).count == events.count,
              Set(proposals.map(\.id)).count == proposals.count else { throw MemoryError.invalid }
        // A committed message can contain several independent assertions. Never accept duplicate keys within one event.
        let proposalKeys = proposals.map { $0.event.uuidString + "|" + key($0.input.category,$0.input.subject,$0.input.predicate) }
        guard Set(proposalKeys).count == proposalKeys.count else { throw MemoryError.invalid }
        for p in proposals {
            guard p.scope == scope, p.event == p.input.source.event, p.input.source.kind == .user || p.input.source.kind == .feedback else { throw MemoryError.invalid }
            try MemoryText.validate(p.input.subject,maxBytes:256); try MemoryText.validate(p.input.predicate,maxBytes:256); try MemoryText.validate(p.input.value,maxBytes:4096)
        }
        for f in snapshot.facts {
            guard f.scope == scope, f.revision >= 1, f.history.count == f.revision - 1,
                  f.status != .candidate || f.sharing == .local,
                  f.status != .confirmed || f.source.kind != .inferred else { throw MemoryError.invalid }
            try MemoryText.validate(f.subject, maxBytes: 256); try MemoryText.validate(f.predicate, maxBytes: 256); try MemoryText.validate(f.value, maxBytes: 4096)
            for h in f.history { try MemoryText.validate(h.value, maxBytes: 4096) }
        }
    }
    private func encode(_ next: [MemoryFact], pending: [LearningCandidate], processed: [UUID]) throws -> Data {
        let snapshot = MemorySnapshot(schema: 1, scope: scope, facts: next, pending: pending, processed: processed)
        try Self.validate(snapshot, scope: scope)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        guard data.count <= maxArchiveBytes else { throw MemoryError.oversized }; return data
    }
    private func commit(_ next: [MemoryFact], proposals: [LearningCandidate]? = nil, events: [UUID]? = nil) throws {
        let q = proposals ?? pending, e = events ?? processed
        let data = try encode(next, pending: q, processed: e)
        // Serialize cooperating writers, including distinct sessions/processes. Stale instances fail closed.
        // The directory is app-private; never open a caller-provided external/shared location.
        let lock = file.appendingPathExtension("lock")
        let fd = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw MemoryError.invalid }
        defer { _ = close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw MemoryError.invalid }
        defer { _ = flock(fd, LOCK_UN) }
        let current: Data?
        if FileManager.default.fileExists(atPath:file.path) {
            let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max
            guard size <= maxArchiveBytes else { throw MemoryError.oversized }
            current = try Data(contentsOf:file)
        } else { current = nil }
        guard current == lastCommittedData else { throw MemoryError.conflict }
        #if os(iOS) || os(tvOS) || os(watchOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: [.atomic])
        #endif
        lastCommittedData = data
        facts = next; pending = q; processed = e
    }
    public func list() -> [MemoryFact] { facts }
    // An inference never overwrites a fact. A correction must reference the current revision.
    @discardableResult public func record(_ input: MemoryInput, confirmedByUser: Bool = false, replacingRevision: Int? = nil) throws -> MemoryFact {
        try MemoryText.validate(input.subject, maxBytes: 256); try MemoryText.validate(input.predicate, maxBytes: 256); try MemoryText.validate(input.value, maxBytes: 4096)
        guard !confirmedByUser || input.source.kind == .user || input.source.kind == .feedback else { throw MemoryError.invalid }
        let status: MemoryStatus = confirmedByUser ? .confirmed : .candidate
        var next = facts
        let key = Self.key(input.category, input.subject, input.predicate)
        if let i = next.firstIndex(where: { Self.key($0.category, $0.subject, $0.predicate) == key }) {
            var f = next[i]
            if MemoryText.canonical(f.value) == MemoryText.canonical(input.value) && f.status == status { return f }
            guard confirmedByUser, replacingRevision == f.revision else { throw MemoryError.conflict }
            f.history.append(.init(value: f.value, source: f.source, status: f.status, date: f.modified))
            f.value = input.value; f.source = input.source; f.status = status; f.sharing = .local; f.modified = input.source.date; f.expires = input.expires; f.revision += 1
            next[i] = f; try commit(next); return f
        }
        guard replacingRevision == nil else { throw MemoryError.conflict }
        let fact = MemoryFact(id: UUID(), scope: scope, category: input.category, subject: input.subject, predicate: input.predicate, value: input.value, source: input.source, status: status, sharing: .local, modified: input.source.date, expires: input.expires, revision: 1, history: [])
        next.append(fact); try commit(next); return fact
    }
    public func allowModelSharing(_ id: UUID, allowed: Bool) throws {
        var next = facts; guard let i = next.firstIndex(where: { $0.id == id }) else { throw MemoryError.missing }
        guard !allowed || (next[i].status == .confirmed && (next[i].expires.map { $0 > Date() } ?? true)) else { throw MemoryError.invalid }
        next[i].sharing = allowed ? .model : .local; try commit(next)
    }
    public func delete(_ id: UUID) throws {
        guard let f = facts.first(where: {$0.id == id}) else { throw MemoryError.missing }
        let k = Self.key(f.category,f.subject,f.predicate)
        try commit(facts.filter { $0.id != id }, proposals: pending.filter { Self.key($0.input.category,$0.input.subject,$0.input.predicate) != k })
    }
    public func clear() throws { try commit([], proposals: [], events: []) }
    public func exportLocal() throws -> Data { try encode(facts, pending: pending, processed: processed) }
    // Import same-scope backup only, with explicit replacement. Never import active sharing grants.
    public func restore(_ data: Data, confirmedReplace: Bool) throws {
        guard confirmedReplace else { throw MemoryError.invalid }
        guard data.count <= maxArchiveBytes else { throw MemoryError.oversized }
        let snapshot = try JSONDecoder().decode(MemorySnapshot.self, from: data); try Self.validate(snapshot, scope: scope)
        var next = snapshot.facts
        for i in next.indices { next[i].sharing = .local }
        // Imported proposals are untrusted; never re-activate them automatically.
        try commit(next, proposals: [], events: snapshot.processed ?? [])
    }
    public func context(query: String, modelConsent: Bool, maxBytes: Int = 2400, now: Date = Date()) -> Data {
        guard modelConsent, maxBytes >= 2, maxBytes <= 64 * 1024 else { return Data("[]".utf8) }
        let terms = MemoryText.terms(query)
        let eligible = facts.filter { $0.status == .confirmed && $0.sharing == .model && ($0.expires.map { $0 > now } ?? true) }
        let ranked = eligible.compactMap { f -> (MemoryFact, Int)? in
            let keys = MemoryText.terms(f.subject + " " + f.predicate)
            let values = MemoryText.terms(f.value)
            let score = 4 * terms.intersection(keys).count + 2 * terms.intersection(values).count + (f.category == .preference && MemoryText.canonical(f.predicate) == "communication" ? 1 : 0)
            return score > 0 ? (f, score) : nil
        }.sorted { a, b in a.1 != b.1 ? a.1 > b.1 : (a.0.modified != b.0.modified ? a.0.modified > b.0.modified : a.0.id.uuidString < b.0.id.uuidString) }
        struct ContextFact: Codable { let category: String; let subject: String; let predicate: String; let value: String }
        var selected: [ContextFact] = []; var output = Data("[]".utf8); let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        for (f, _) in ranked {
            let candidate = selected + [ContextFact(category: f.category.rawValue, subject: f.subject, predicate: f.predicate, value: f.value)]
            if let data = try? enc.encode(candidate), data.count <= maxBytes { selected = candidate; output = data }
        }
        return output
    }
}


public struct LearningCandidate: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let scope: MemoryScope
    public let event: UUID
    public let input: MemoryInput
    public let expectedRevision: Int?
}
public enum LearningOutcome: Equatable, Sendable { case disabled, duplicate, noSignal, pending(UUID), queueFull }

extension MemoryEngine {
    public func candidates() -> [LearningCandidate] { pending }
    // Invoke only for a genuine, committed user message, with a stable message ID.
    // No assistant/tool content is a trusted source. No raw messages are persisted here.
    public func observeUserMessage(_ text: String, event: UUID, learningEnabled: Bool, date: Date = Date()) throws -> LearningOutcome {
        guard learningEnabled else { return .disabled }
        guard !processed.contains(event), !pending.contains(where: { $0.event == event }) else { return .duplicate }
        guard let proposal = ExplicitLearning.propose(userMessage:text,event:event,date:date) else { return .noSignal }
        let input = proposal.input
        let k = Self.key(input.category,input.subject,input.predicate)
        let current = facts.first { Self.key($0.category,$0.subject,$0.predicate) == k }
        if let current, current.status == .confirmed, MemoryText.canonical(current.value) == MemoryText.canonical(input.value) {
            return .noSignal
        }
        if pending.contains(where: { Self.key($0.input.category,$0.input.subject,$0.input.predicate) == k && MemoryText.canonical($0.input.value) == MemoryText.canonical(input.value) }) { return .noSignal }
        guard pending.count < 256 else { return .queueFull }
        let candidate = LearningCandidate(id:UUID(),scope:scope,event:event,input:input,expectedRevision:current?.revision)
        try commit(facts,proposals:pending + [candidate],events:Array((processed + [event]).suffix(4096)))
        return .pending(candidate.id)
    }
    // Explicit user review, optimistic revision check and queue removal are one atomic commit.
    @discardableResult public func review(_ id: UUID, approve: Bool) throws -> MemoryFact? {
        guard let p = pending.first(where: {$0.id == id}) else { throw MemoryError.missing }
        let remaining = pending.filter {$0.id != id}
        guard approve else { try commit(facts,proposals:remaining); return nil }
        let input = p.input, k = Self.key(input.category,input.subject,input.predicate)
        var next = facts
        if let i = next.firstIndex(where: { Self.key($0.category,$0.subject,$0.predicate) == k }) {
            var f = next[i]; guard p.expectedRevision == f.revision else { throw MemoryError.conflict }
            f.history.append(.init(value:f.value,source:f.source,status:f.status,date:f.modified))
            f.value=input.value; f.source=input.source; f.status = .confirmed; f.sharing = .local; f.modified=Date(); f.expires=input.expires; f.revision += 1
            next[i]=f; try commit(next,proposals:remaining); return f
        }
        guard p.expectedRevision == nil else { throw MemoryError.conflict }
        let f = MemoryFact(id:UUID(),scope:scope,category:input.category,subject:input.subject,predicate:input.predicate,value:input.value,source:input.source,status:.confirmed,sharing:.local,modified:Date(),expires:input.expires,revision:1,history:[])
        next.append(f); try commit(next,proposals:remaining); return f
    }
}

extension MemoryEngine {
    public func validateBackup(_ bytes: Data) throws {
        guard bytes.count <= maxArchiveBytes else {throw MemoryError.oversized}
        try Self.validate(JSONDecoder().decode(MemorySnapshot.self,from:bytes),scope:scope)
    }
    public func exportForSync() throws -> Data {
        var next = facts.filter {$0.status == .confirmed}
        for i in next.indices {next[i].sharing = .local}
        return try encode(next,pending:[],processed:[])
    }
    public func restoreIfUnchanged(_ data: Data, expectedLocal: Data) throws {
        guard try exportLocal() == expectedLocal else {throw SnapshotSyncError.changed}
        try restore(data,confirmedReplace:true)
    }
}

extension MemoryEngine {
    /// Promote a manually reviewed local/imported record without reusing the original assertion as user authority.
    @discardableResult public func confirmFact(_ id: UUID, expectedRevision: Int, userEvent: UUID) throws -> MemoryFact {
        guard let f = facts.first(where: {$0.id == id}) else {throw MemoryError.missing}
        guard f.revision == expectedRevision else {throw MemoryError.conflict}
        return try record(.init(category:f.category,subject:f.subject,predicate:f.predicate,value:f.value,source:.init(kind:.feedback,event:userEvent),expires:f.expires),confirmedByUser:true,replacingRevision:expectedRevision)
    }
    /// Physical removal from the live logical snapshot, including revisions and related queued candidates.
    /// Cannot promise erasure of OS backups or remote copies; caller must manage them separately.
    public func purgeExpired(now: Date = Date()) throws -> Int {
        let expired=facts.filter {$0.expires.map{$0 <= now} ?? false}
        let ids=Set(expired.map(\.id)), keys=Set(expired.map{Self.key($0.category,$0.subject,$0.predicate)})
        let remaining=pending.filter {p in !keys.contains(Self.key(p.input.category,p.input.subject,p.input.predicate)) && (p.input.expires.map{$0 > now} ?? true)}
        try commit(facts.filter{!ids.contains($0.id)},proposals:remaining)
        return expired.count
    }
}


extension MemoryEngine {
    /// One genuine committed user message may contain several independent assertions.
    /// All candidates are committed together; no automatic approval or provider sharing.
    public func observeGroundedMessage(_ text: String, event: UUID, learningEnabled: Bool, date: Date = Date()) throws -> GroundedLearningOutcome {
        guard learningEnabled else { return .disabled }
        guard !processed.contains(event), !pending.contains(where: { $0.event == event }) else { return .duplicate }
        let proposals = GroundedLearning.extract(text,event:event,date:date)
        var group: [String: [MemoryInput]] = [:]
        for p in proposals { group[Self.key(p.category,p.subject,p.predicate),default:[]].append(p) }
        var fresh: [LearningCandidate] = []
        for k in group.keys.sorted() {
            guard let values = group[k], let input = values.first,
                  Set(values.map { MemoryText.canonical($0.value) }).count == 1 else { continue }
            let current = facts.first { Self.key($0.category,$0.subject,$0.predicate) == k }
            if let current, current.status == .confirmed, MemoryText.canonical(current.value) == MemoryText.canonical(input.value) { continue }
            if pending.contains(where:{Self.key($0.input.category,$0.input.subject,$0.input.predicate) == k && MemoryText.canonical($0.input.value) == MemoryText.canonical(input.value)}) { continue }
            fresh.append(.init(id:UUID(),scope:scope,event:event,input:input,expectedRevision:current?.revision))
        }
        guard !fresh.isEmpty else { return .noSignal }
        guard pending.count + fresh.count <= 256 else {return .queueFull}
        try commit(facts,proposals:pending+fresh,events:Array((processed+[event]).suffix(4096)))
        return .pending(fresh.map(\.id))
    }
    /// The prompt must come from the application's own discovery UI, not model output.
    public func observeDiscoveryAnswer(_ text: String, prompt: DiscoveryPrompt, event: UUID, learningEnabled: Bool, date: Date = Date()) throws -> GroundedLearningOutcome {
        guard learningEnabled else {return .disabled}
        guard !processed.contains(event), !pending.contains(where:{$0.event == event}) else {return .duplicate}
        let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.contains("?"), !value.contains("```"), !value.contains("\n") else {return .noSignal}
        do { try MemoryText.validate(value,maxBytes:4096) } catch {return .noSignal}
        let input = DiscoveryEngine.candidate(answer:value,prompt:prompt,event:event,date:date)
        let k = Self.key(input.category,input.subject,input.predicate)
        let current = facts.first {Self.key($0.category,$0.subject,$0.predicate) == k}
        if let current, current.status == .confirmed, MemoryText.canonical(current.value) == MemoryText.canonical(value) {return .noSignal}
        if pending.contains(where:{Self.key($0.input.category,$0.input.subject,$0.input.predicate) == k && MemoryText.canonical($0.input.value) == MemoryText.canonical(value)}) {return .noSignal}
        guard pending.count < 256 else {return .queueFull}
        let p = LearningCandidate(id:UUID(),scope:scope,event:event,input:input,expectedRevision:current?.revision)
        try commit(facts,proposals:pending+[p],events:Array((processed+[event]).suffix(4096)))
        return .pending([p.id])
    }
}
