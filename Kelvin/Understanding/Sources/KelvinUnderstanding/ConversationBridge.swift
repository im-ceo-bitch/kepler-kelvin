import Foundation

/// Construct exclusively from a trusted persisted local profile, never from an LLM/tool payload.
/// Recreate when the account or its authorized workspace set changes.
public actor ConversationMemoryBridge {
    public nonisolated let account: UUID
    private let session: UnderstandingSession
    private let authorizedWorkspaces: Set<UUID>
    public init(account: UUID, authorizedWorkspaces: Set<UUID>, privateDirectory: URL) {
        self.account = account
        self.authorizedWorkspaces = authorizedWorkspaces
        self.session = UnderstandingSession(account:account,directory:privateDirectory)
    }
    private func authorized(_ workspace: UUID?) throws {
        if let workspace, !authorizedWorkspaces.contains(workspace) {throw MemoryError.scope}
    }
    /// Call only after the actual chat storage commit, retaining the same message ID on retry.
    /// Use policy from the user's real settings. Never learn from assistant/system/tool messages.
    public func didCommit(_ message: CommittedConversationMessage, learningEnabled: Bool) async throws -> GroundedLearningOutcome {
        try authorized(message.workspace)
        guard message.role == .user, learningEnabled else {return .disabled}
        let engine = try await session.engine(workspace:message.workspace)
        return try await engine.observeGroundedMessage(message.text,event:message.id,learningEnabled:true,date:message.date)
    }
    /// Explicit answers to the engine's own discovery questions. Do not infer them from assistant text.
    public func didAnswerDiscovery(_ answer: String, prompt: DiscoveryPrompt, messageID: UUID, workspace: UUID?, learningEnabled: Bool) async throws -> GroundedLearningOutcome {
        try authorized(workspace)
        let engine = try await session.engine(workspace:workspace)
        return try await engine.observeDiscoveryAnswer(answer,prompt:prompt,event:messageID,learningEnabled:learningEnabled)
    }
    public func nextQuestion(workspace: UUID?, language: String, discoveryEnabled: Bool) async throws -> DiscoveryPrompt? {
        try authorized(workspace)
        guard discoveryEnabled else {return nil}
        return try await session.discovery(workspace:workspace,language:language)
    }
    public func candidates(workspace: UUID?) async throws -> [LearningCandidate] {
        try authorized(workspace); return await (try await session.engine(workspace:workspace)).candidates()
    }
    @discardableResult public func review(candidateID: UUID, workspace: UUID?, approvedByUser: Bool) async throws -> MemoryFact? {
        try authorized(workspace); return try await (try await session.engine(workspace:workspace)).review(candidateID,approve:approvedByUser)
    }
    public func localProfile(workspace: UUID?) async throws -> PersonalizationProfile {
        try authorized(workspace); return try await session.profile(workspace:workspace)
    }
    public func localFacts(workspace: UUID?) async throws -> [MemoryFact] {
        try authorized(workspace); return await (try await session.engine(workspace:workspace)).list()
    }
    /// Separate UI action from reviewing a fact. Grants never come from inferred preferences.
    public func setSharing(factID: UUID, workspace: UUID?, allowedByUser: Bool) async throws {
        try authorized(workspace); try await (try await session.engine(workspace:workspace)).allowModelSharing(factID,allowed:allowedByUser)
    }
    /// Only a minimal, consent-filtered JSON data payload for the chosen provider. Do not use as system instructions.
    /// User's message and any chat history have their own transmission policy outside this module.
    public func providerData(workspace: UUID?, query: String, userConsentedToProviderMemory: Bool, maxBytes: Int = 2400) async throws -> Data {
        try authorized(workspace)
        guard userConsentedToProviderMemory else {return Data("[]".utf8)}
        return try await session.modelContext(workspace:workspace,query:query,consent:true,maxBytes:maxBytes)
    }
    public func forget(factID: UUID, workspace: UUID?) async throws {
        try authorized(workspace); try await (try await session.engine(workspace:workspace)).delete(factID)
    }
    public func clear(workspace: UUID?, confirmedByUser: Bool) async throws {
        try authorized(workspace); guard confirmedByUser else {throw MemoryError.invalid}
        try await (try await session.engine(workspace:workspace)).clear()
    }
    public func export(workspace: UUID?, approvedByUser: Bool) async throws -> Data {
        try authorized(workspace); guard approvedByUser else {throw MemoryError.invalid}
        return try await (try await session.engine(workspace:workspace)).exportLocal()
    }
    public func restore(_ data: Data, workspace: UUID?, confirmedByUser: Bool) async throws {
        try authorized(workspace)
        try await (try await session.engine(workspace:workspace)).restore(data,confirmedReplace:confirmedByUser)
    }
}

public struct CommittedConversationMessage: Sendable {
    public enum Role: Sendable {case user, assistant, system, tool}
    public let id: UUID
    public let workspace: UUID?
    public let role: Role
    public let text: String
    public let date: Date
    public init(id: UUID, workspace: UUID?, role: Role, text: String, date: Date = Date()) {
        self.id=id; self.workspace=workspace; self.role=role; self.text=text; self.date=date
    }
}

public struct AccountMemoryBackup: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public let scope: MemoryScope
        public let snapshot: Data
    }
    public let schema: Int
    public let account: UUID
    public let entries: [Entry]
}

extension ConversationMemoryBridge {
    /// Explicit user export of confirmed memory and its history across the current authorized scopes.
    /// No Vault, chat transcript, pending candidates or model-sharing grants. Quiesce app writers
    /// during export if a globally consistent snapshot is required; each scope is internally atomic.
    public func exportConfirmedAccount(approvedByUser: Bool) async throws -> Data {
        guard approvedByUser else {throw MemoryError.invalid}
        guard authorizedWorkspaces.count <= 500 else {throw MemoryError.oversized}
        let scopes: [UUID?] = [nil] + authorizedWorkspaces.sorted{$0.uuidString < $1.uuidString}.map(Optional.some)
        var entries:[AccountMemoryBackup.Entry]=[]
        var total=0
        for workspace in scopes {
            let engine=try await session.engine(workspace:workspace)
            let data=try await engine.exportForSync()
            total += data.count
            guard total <= 32*1024*1024 else {throw MemoryError.oversized}
            entries.append(.init(scope:engine.scope,snapshot:data))
        }
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let data=try encoder.encode(AccountMemoryBackup(schema:1,account:account,entries:entries))
        guard data.count <= 48*1024*1024 else {throw MemoryError.oversized}
        return data
    }
    /// Restore into a new private directory, never overwrite the live account. The caller must
    /// explicitly switch the app's memory root only after success and keep the old root for recovery.
    /// A failed restore removes the staging directory and does not mutate the active memory.
    public func restoreConfirmedAccountToNewDirectory(_ data: Data, privateParent: URL, confirmedByUser: Bool) async throws -> URL {
        guard confirmedByUser else {throw MemoryError.invalid}
        guard data.count <= 48*1024*1024 else {throw MemoryError.oversized}
        let backup=try JSONDecoder().decode(AccountMemoryBackup.self,from:data)
        guard backup.schema == 1 else {throw MemoryError.unsupported}
        guard backup.account == account else {throw MemoryError.scope}
        guard !backup.entries.isEmpty, backup.entries.count <= 501,
              Set(backup.entries.map(\.scope)).count == backup.entries.count else {throw MemoryError.invalid}
        for entry in backup.entries {
            guard entry.scope.account == account else {throw MemoryError.scope}
            try authorized(entry.scope.workspace)
        }
        let expected=Set([MemoryScope(account:account)] + authorizedWorkspaces.map{MemoryScope(account:account,workspace:$0)})
        guard Set(backup.entries.map(\.scope)) == expected else {throw MemoryError.scope}
        let fm=FileManager.default
        try fm.createDirectory(at:privateParent,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let id=UUID().uuidString
        let stage=privateParent.appendingPathComponent(".understanding-restore-"+id,isDirectory:true)
        let final=privateParent.appendingPathComponent("understanding-restored-"+id,isDirectory:true)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        var finished=false
        defer {if !finished {try? fm.removeItem(at:stage)}}
        for entry in backup.entries {
            let engine=try MemoryEngine(scope:entry.scope,directory:stage)
            try await engine.restore(entry.snapshot,confirmedReplace:true)
            // Never let unconfirmed imported records or permissions become active on the new root.
            let restored=await engine.list()
            guard restored.allSatisfy({$0.status == .confirmed && $0.sharing == .local}) else {throw MemoryError.invalid}
        }
        try fm.moveItem(at:stage,to:final)
        finished=true
        return final
    }
}
