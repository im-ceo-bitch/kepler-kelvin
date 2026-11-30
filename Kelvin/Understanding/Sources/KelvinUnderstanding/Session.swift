import Foundation

/// Own one instance for the authenticated local account. The application supplies scope from trusted state.
/// No providers, Vault, networking or credentials are exposed to the engine.
public actor UnderstandingSession {
    public nonisolated let account: UUID
    private let directory: URL
    private var engines: [MemoryScope: MemoryEngine] = [:]
    public init(account: UUID, directory: URL) { self.account = account; self.directory = directory }
    public func engine(workspace: UUID?) throws -> MemoryEngine {
        let scope = MemoryScope(account:account,workspace:workspace)
        if let e = engines[scope] { return e }
        let e = try MemoryEngine(scope:scope,directory:directory); engines[scope] = e; return e
    }
    public func observeCommittedUserMessage(_ text: String, messageID: UUID, workspace: UUID?, learningEnabled: Bool) async throws -> LearningOutcome {
        let e = try engine(workspace:workspace)
        return try await e.observeUserMessage(text,event:messageID,learningEnabled:learningEnabled)
    }
    public func modelContext(workspace: UUID?, query: String, consent: Bool, maxBytes: Int = 2400) async throws -> Data {
        let e = try engine(workspace:workspace)
        return await e.context(query:query,modelConsent:consent,maxBytes:maxBytes)
    }
    public func profile(workspace: UUID?) async throws -> PersonalizationProfile {
        let e = try engine(workspace:workspace)
        return await PersonalizationProfile.derive(facts:e.list(),scope:e.scope)
    }
    public func discovery(workspace: UUID?, language: String) async throws -> DiscoveryPrompt? {
        let e = try engine(workspace:workspace)
        return await DiscoveryEngine.next(facts:e.list(),scope:e.scope,language:language)
    }
}

/// Explicit migration of individual legacy records. No import from conversations or Vault.
public struct LegacyMemoryRecord: Sendable {
    public let id: UUID
    public let scope: MemoryScope
    public let text: String
    public let modified: Date
    public init(id: UUID, scope: MemoryScope, text: String, modified: Date) {
        self.id=id; self.scope=scope; self.text=text; self.modified=modified
    }
}
public struct MigrationReport: Equatable, Sendable {
    public var imported = 0
    public var skipped = 0
    public var alreadyPresent = 0
}
extension MemoryEngine {
    /// Preserve source data. Migrated notes are local-only and require review before model use.
    public func migrateLegacy(_ records: [LegacyMemoryRecord], approved: Bool) throws -> MigrationReport {
        guard approved else { throw MemoryError.invalid }
        guard records.count <= 1000 else { throw MemoryError.oversized }
        guard records.allSatisfy({$0.scope == scope}) else { throw MemoryError.scope }
        var report = MigrationReport()
        for record in records {
            let predicate = "legacy-" + record.id.uuidString.lowercased()
            let input = MemoryInput(category:.semantic,subject:"legacy-note",predicate:predicate,value:record.text,source:.init(kind:.imported,event:record.id,date:record.modified))
            if list().contains(where: {$0.category == .semantic && $0.subject == "legacy-note" && $0.predicate == predicate}) { report.alreadyPresent += 1; continue }
            do { _ = try self.record(input); report.imported += 1 }
            catch MemoryError.sensitive { report.skipped += 1 }
            catch MemoryError.invalid { report.skipped += 1 }
        }
        return report
    }
}
