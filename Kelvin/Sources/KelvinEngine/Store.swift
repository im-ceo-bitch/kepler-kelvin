import Foundation
public protocol DataCipher: Sendable { func seal(_ data: Data) throws -> Data; func open(_ data: Data) throws -> Data }
public actor MemoryStore {
    private typealias State = MemoryState
    private var state: State
    // Uniqueness must span all private segments, including archived ones. Build
    // lazily and invalidate on wholesale changes. The index contains no text.
    private var privatePassLocations: [UUID: Int]?
    private let database: EncryptedMemoryDatabase
    private let checkpointURL: URL
    private let checkpointCipher: any DataCipher
    private static let checkpointMagic = Data("kelvin-cloud-baseline-v1\0".utf8)
    private static let checkpointLimit = 25 * 1024 * 1024
    public init(file: URL, cipher: any DataCipher) throws {
        let (database, state) = try EncryptedMemoryDatabase.open(file:file,cipher:cipher)
        self.database = database; self.state = state
        checkpointURL = file.appendingPathExtension("cloud-baseline-v1")
        checkpointCipher = cipher
    }
    // The optional sync base is not a recovery database. Use the existing local
    // memory key and a distinct authenticated envelope; no plaintext on disk.
    func loadCloudCheckpoint() throws -> Data? {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: checkpointURL.path) else { return nil }
        let size = try checkpointURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= Self.checkpointLimit + 1024 else { throw KelvinError.invalidInput }
        let sealed = try Data(contentsOf: checkpointURL)
        guard sealed.count == size else { throw KelvinError.invalidResponse }
        let plain = try checkpointCipher.open(sealed)
        guard plain.starts(with: Self.checkpointMagic), plain.count <= Self.checkpointLimit + Self.checkpointMagic.count else { throw KelvinError.invalidResponse }
        try Task.checkCancellation()
        return Data(plain.dropFirst(Self.checkpointMagic.count))
    }
    func saveCloudCheckpoint(_ payload: Data) throws {
        try Task.checkCancellation()
        guard !payload.isEmpty, payload.count <= Self.checkpointLimit else { throw KelvinError.budgetExceeded }
        let sealed = try checkpointCipher.seal(Self.checkpointMagic + payload)
        guard sealed.count <= Self.checkpointLimit + 1024 else { throw KelvinError.budgetExceeded }
        try Task.checkCancellation()
        #if os(iOS)
        try sealed.write(to: checkpointURL, options: [.atomic, .completeFileProtection])
        var url = checkpointURL; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        #else
        try sealed.write(to: checkpointURL, options: [.atomic])
        #endif
    }
    func restoreCloud(_ incoming: MemoryState, ifCurrent expected: MemoryState) throws {
        try Task.checkCancellation()
        guard cloudState() == expected else { throw KelvinError.denied }
        try restoreCloud(incoming)
    }
    /// Explicit same-device recovery copy. Does not contain Keychain Vault or document bytes.
    public func exportLocalRecovery(to destination: URL) throws {
        try database.exportRecovery(to: destination, expected: state)
    }
    /// Only a deliberately empty store may accept a recovery copy. Never replace live data.
    public func restoreLocalRecovery(from source: URL) throws {
        guard state == State() else { throw KelvinError.denied }
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 128 * 1024 * 1024 else { throw KelvinError.invalidInput }
        let bytes = try Data(contentsOf: source)
        guard bytes.count == size else { throw KelvinError.invalidInput }
        let recovered = try database.decodeRecovery(bytes)
        try commit(recovered)
    }
    private func commit(_ next: State) throws {
        try database.write(from:state,to:next); state = next
        privatePassLocations = nil
    }
    private func check(_ id: UUID) throws { guard state.workspaces.contains(where: {$0.id == id}) else { throw KelvinError.wrongWorkspace } }
    // Account cloud payload excludes private archived chats and all vault/file bytes.
    func cloudState() -> MemoryState { var copy = state; copy.conversations.removeAll { $0.localOnly == true }; return copy }
    func restoreCloud(_ incoming: MemoryState) throws {
        guard incoming.version == 1, !incoming.conversations.contains(where: { $0.localOnly == true }) else { throw KelvinError.invalidResponse }
        let privateChats = state.conversations.filter { $0.localOnly == true }
        var next = incoming
        for w in state.workspaces where (state.deletedMemory ?? []).contains(where: { $0.workspaceID == w.id }) && !next.workspaces.contains(where: { $0.id == w.id }) { next.workspaces.append(w) }
        for w in state.workspaces where privateChats.contains(where: { $0.workspaceID == w.id }) && !next.workspaces.contains(where: { $0.id == w.id }) { next.workspaces.append(w) }
        next.conversations += privateChats
        Self.applyDeletions(from: state, to: &next)
        try commit(next)
    }
    func appendAttachment(_ attachment: KelvinAttachment, conversation: UUID, workspace: UUID) throws {
        try check(workspace)
        guard let i = state.conversations.firstIndex(where: { $0.id == conversation && $0.workspaceID == workspace && $0.localOnly != true && $0.deletedAt == nil && $0.archived != true }) else { throw KelvinError.wrongWorkspace }
        guard ConversationPolicy.permits(state.conversations[i].messages.count, adding: 1) else { throw KelvinError.conversationLimit }
        let message = Message(role: .user, text: "", attachments: [attachment]); try database.append(to: state.conversations[i], position: i, startingAt: state.conversations[i].messages.count, messages: [message], create: false); state.conversations[i].messages.append(message)
    }
    // Append reviewed imports atomically; existing IDs (including tombstones) are never replaced.
    func importChatGPT(_ chats: [Conversation], workspace: UUID, protectedValues: [String]) throws -> Int {
        try check(workspace)
        var next = state
        var ids = Set(state.conversations.map(\.id))
        for chat in state.conversations { ids.formUnion(chat.messages.map(\.id)) }
        ids.formUnion(state.records.map(\.id)); ids.formUnion(state.workspaces.map(\.id))
        ids.formUnion((state.links ?? []).map(\.id)); ids.formUnion((state.deletedMemory ?? []).map(\.id))
        let knownChats = Set(state.conversations.map(\.id))
        var count = 0
        for chat in chats {
            try Task.checkCancellation()
            if knownChats.contains(chat.id) { continue }
            guard chat.workspaceID == workspace, chat.deletedAt == nil, chat.localOnly != true, chat.vaultOnly != true, chat.messages.count > 0, chat.messages.count <= ConversationPolicy.limit,
                  chat.title.utf8.count <= 800, ChatGPTExportImport.permits(chat.title, protectedValues: protectedValues), ids.insert(chat.id).inserted else { throw KelvinError.invalidInput }
            guard chat.messages.allSatisfy({ m in GlobalContextSelection.safeTurn(m) && m.text.utf8.count <= 200_000 && ChatGPTExportImport.permits(m.text, protectedValues: protectedValues) && ids.insert(m.id).inserted }) else { throw KelvinError.denied }
            next.conversations.append(chat); count += 1
        }
        // Refuse the entire import rather than leave a local account that cannot sync.
        var cloud = next; cloud.conversations.removeAll { $0.localOnly == true }
        guard cloud.conversations.count <= 10_000, try JSONEncoder().encode(cloud).count <= 24 * 1024 * 1024 - 64 * 1024 else { throw KelvinError.budgetExceeded }
        if count > 0 { try commit(next) }
        return count
    }
    public func workspaces() -> [Workspace] { state.workspaces }
    public func createWorkspace(_ name: String) throws -> Workspace { guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 120 else { throw KelvinError.invalidInput }; let w = Workspace(name: name); var n = state; n.workspaces.append(w); try commit(n); return w }
    public func renameWorkspace(_ id: UUID, name: String) throws {
        try check(id)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 120, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let index = state.workspaces.firstIndex(where: { $0.id == id }) else { throw KelvinError.invalidInput }
        var next = state; next.workspaces[index] = Workspace(id: id, name: name); try commit(next)
    }
    public func records(_ workspace: UUID) throws -> [MemoryRecord] { try check(workspace); return state.records.filter{$0.workspaceID == workspace} }
    public func add(_ record: MemoryRecord, workspace: UUID) throws { try check(workspace); guard record.workspaceID == workspace else { throw KelvinError.wrongWorkspace }; try Self.validate(record); guard !state.records.contains(where: {$0.id == record.id}), !(state.deletedMemory ?? []).contains(where: {$0.id == record.id}) else { throw KelvinError.invalidInput }; var n = state; n.records.append(record); try commit(n) }
    private static func validate(_ r: MemoryRecord) throws { guard !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, r.text.utf8.count <= 100_000, r.source.utf8.count <= 1000, r.revisions.allSatisfy({ $0.text.utf8.count <= 100_000 }), r.updatedAt >= r.createdAt, (0...1).contains(r.confidence) else { throw KelvinError.invalidInput } }
    public func edit(_ id: UUID, workspace: UUID, text: String, confirmed: Bool, share: Bool) throws {
        try check(workspace)
        guard let i = state.records.firstIndex(where: {$0.id == id && $0.workspaceID == workspace}) else { throw KelvinError.missingRecord }
        var n = state; let old = n.records[i]
        guard old.isCurrent else { throw KelvinError.denied }
        if old.text != text { n.records[i].revisions.append(.init(text: old.text, date: old.updatedAt)) }
        n.records[i].text = text; n.records[i].updatedAt = Date(); n.records[i].confirmed = confirmed; n.records[i].shareWithModels = confirmed && share
        try Self.validate(n.records[i]); try commit(n)
    }
    // Suggestions are non-shared, source-bound, and never mutate confirmed facts until review.
    func addMemorySuggestions(_ records: [MemoryRecord], workspace: UUID) throws {
        try check(workspace); guard records.count <= 3 else { throw KelvinError.invalidInput }
        var next = state
        for r in records {
            try Self.validate(r)
            guard r.workspaceID == workspace, r.source == "model-suggestion", !r.confirmed, !r.shareWithModels, r.isCurrent,
                  let source = r.sourceConversationIDs, source.count == 1, let message = r.sourceMessageID,
                  next.conversations.contains(where: { c in c.id == source[0] && c.workspaceID == workspace && c.deletedAt == nil && c.localOnly != true && c.vaultOnly != true && c.messages.contains(where: { $0.id == message && $0.role == .user && GlobalContextSelection.safeTurn($0) }) }),
                  !next.records.contains(where: { $0.id == r.id }) else { throw KelvinError.denied }
            if next.records.contains(where: { $0.workspaceID == workspace && $0.isCurrent && $0.text.compare(r.text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) { continue }
            if next.records.filter({ $0.workspaceID == workspace && !$0.confirmed }).count >= 100 { break }
            next.records.append(r)
        }
        if next != state { try commit(next) }
    }
    func approveMemorySuggestion(_ original: MemoryRecord, workspace: UUID, text: String, share: Bool) throws {
        try check(workspace)
        guard original.workspaceID == workspace, !original.confirmed, original.isCurrent, original.source == "model-suggestion", let index = state.records.firstIndex(of: original) else { throw KelvinError.invalidInput }
        var next = state
        let now = Date()
        guard let source = original.sourceConversationIDs?.first, let message = original.sourceMessageID,
              next.conversations.contains(where: { c in c.id == source && c.workspaceID == workspace && c.deletedAt == nil && c.localOnly != true && c.vaultOnly != true && c.messages.contains(where: { $0.id == message && $0.role == .user && GlobalContextSelection.safeTurn($0) }) }) else { throw KelvinError.denied }
        if let target = original.supersedesID {
            guard let old = next.records.firstIndex(where: { $0.id == target && $0.workspaceID == workspace && $0.isCurrent && $0.confirmed && $0.category == original.category && $0.updatedAt == original.replacementUpdatedAt }) else { throw KelvinError.invalidInput }
            next.records[old].supersededByID = original.id
            next.records[old].shareWithModels = false
            next.records[old].updatedAt = now
        }
        next.records[index].text = text; next.records[index].confirmed = true; next.records[index].shareWithModels = share; next.records[index].updatedAt = now
        next.records[index].suggestedRelatedIDs = nil; next.records[index].replacementUpdatedAt = nil
        try Self.validate(next.records[index])
        for target in original.suggestedRelatedIDs ?? [] {
            guard target != original.id, next.records.contains(where: { $0.id == target && $0.workspaceID == workspace && $0.confirmed && $0.isCurrent }) else { continue }
            let link = MemoryLink(workspaceID: workspace, from: original.id, to: target, relation: "related")
            try PersonalContextGraph.validate(link, records: next.records, workspace: workspace)
            if next.links == nil { next.links = [] }; next.links?.append(link)
        }
        try commit(next)
    }
    public func delete(_ id: UUID, workspace: UUID) throws { try check(workspace); var n = state; n.records.removeAll{$0.id == id && $0.workspaceID == workspace}; n.links?.removeAll { $0.workspaceID == workspace && ($0.from == id || $0.to == id) }; guard n.records.count != state.records.count else { throw KelvinError.missingRecord }; n.deletedMemory = (n.deletedMemory ?? []) + [MemoryDeletion(id: id, workspaceID: workspace)]; Self.applyDeletions(from: state, to: &n); try commit(n) }
    public func conversations(_ workspace: UUID) throws -> [Conversation] { try check(workspace); return state.conversations.filter{$0.workspaceID == workspace && $0.deletedAt == nil} }
    public func createConversation(workspace: UUID, title: String) throws -> Conversation { try check(workspace); guard !title.isEmpty, title.count <= 200 else { throw KelvinError.invalidInput }; let c = Conversation(workspaceID: workspace, title: title); try database.append(to: c, position: state.conversations.count, startingAt: 0, messages: [], create: true); state.conversations.append(c); return c }
    // Query only the catalog and selected transcript on the UI side. Search runs on the storage actor.
    public func catalog(_ workspace: UUID, query: String = "") throws -> [ConversationSummary] {
        try check(workspace)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return state.conversations.reversed().filter { c in
            c.workspaceID == workspace && c.deletedAt == nil && c.vaultOnly != true &&
            (q.isEmpty || c.title.localizedCaseInsensitiveContains(q) || c.messages.contains { $0.text.localizedCaseInsensitiveContains(q) })
        }.map(ConversationSummary.init).sorted { a,b in
            if a.pinned != b.pinned { return a.pinned }
            if a.lastActivity != b.lastActivity { return a.lastActivity > b.lastActivity }
            return a.id.uuidString > b.id.uuidString
        }
    }
    public func transcript(_ id: UUID, workspace: UUID) throws -> Conversation {
        try check(workspace)
        guard let c = state.conversations.first(where: { $0.id == id && $0.workspaceID == workspace && $0.deletedAt == nil && $0.vaultOnly != true }) else { throw KelvinError.missingRecord }
        return c
    }
    func privateTranscript(_ workspace: UUID) throws -> [Message] {
        try check(workspace)
        return state.conversations.filter { $0.workspaceID == workspace && $0.vaultOnly == true && $0.localOnly == true && $0.deletedAt == nil }.flatMap(\.messages)
    }
    // The active Pass UI has its own local-only catalog. Ordinary model context APIs
    // continue to exclude these threads, including legacy Vault journals.
    func passCatalog(_ workspace: UUID, query: String = "") throws -> [ConversationSummary] {
        try check(workspace)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rank = LocalVaultIntelligence.ranker(q)
        return state.conversations.filter { c in
            guard c.workspaceID == workspace, c.vaultOnly == true, c.localOnly == true, c.deletedAt == nil, !c.messages.isEmpty else { return false }
            if q.isEmpty || c.title.localizedCaseInsensitiveContains(q) || c.messages.contains(where: { $0.text.localizedCaseInsensitiveContains(q) }) { return true }
            if rank([c.title]) > 0 { return true }
            // Cross-language concept matching on the local title and individual turns,
            // without combining unrelated accounts in a single keyword bag.
            return c.messages.contains { turn in
                turn.role == .user && LocalVaultIntelligence.score(q, [c.title, String(turn.text.prefix(512))]) > 0
            }
        }.map(ConversationSummary.init).sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            if $0.lastActivity != $1.lastActivity { return $0.lastActivity > $1.lastActivity }
            return $0.id.uuidString > $1.id.uuidString
        }
    }
    func unifiedPass(_ workspace: UUID) throws -> PassUnifiedSnapshot {
        try check(workspace)
        return PassUnifiedIndex.build(state.conversations.filter {
            $0.workspaceID == workspace && $0.localOnly == true && $0.vaultOnly == true && $0.deletedAt == nil
        })
    }
    // Forget the explicitly remembered fact and remove its original exchange from
    // future AI context; keep the visible chronology and Vault records intact.
    func forgetPassFact(_ message: UUID, workspace: UUID) throws {
        try check(workspace)
        guard let i = state.conversations.firstIndex(where: {
            $0.workspaceID == workspace && $0.localOnly == true && $0.vaultOnly == true && $0.deletedAt == nil &&
            $0.messages.contains(where: { $0.id == message && $0.passRememberedFact != nil })
        }), let j = state.conversations[i].messages.firstIndex(where: { $0.id == message && $0.role == .assistant }) else { throw KelvinError.missingRecord }
        var next = state
        next.conversations[i].messages[j].passRememberedFact = nil
        next.conversations[i].messages[j].passContextApproved = nil
        if let parent = next.conversations[i].messages[j].replyToID,
           let user = next.conversations[i].messages.firstIndex(where: { $0.id == parent && $0.role == .user }) {
            next.conversations[i].messages[user].passContextApproved = nil
        }
        try commit(next)
    }
    func passTranscript(_ id: UUID, workspace: UUID) throws -> Conversation {
        try check(workspace)
        guard let c = state.conversations.first(where: { $0.id == id && $0.workspaceID == workspace && $0.vaultOnly == true && $0.localOnly == true && $0.deletedAt == nil }) else { throw KelvinError.missingRecord }
        return c
    }
    func updatePassConversation(_ id: UUID, workspace: UUID, title: String? = nil, pinned: Bool? = nil, archived: Bool? = nil) throws {
        _ = try passTranscript(id, workspace: workspace)
        guard let i = state.conversations.firstIndex(where: { $0.id == id }) else { throw KelvinError.missingRecord }
        var next = state
        if let title {
            let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.count <= 200, clean.utf8.count <= 800 else { throw KelvinError.invalidInput }
            next.conversations[i].title = clean
        }
        if let pinned { next.conversations[i].pinned = pinned }
        if let archived { next.conversations[i].archived = archived; if archived { next.conversations[i].pinned = false } }
        try commit(next)
    }
    func deletePassConversation(_ id: UUID, workspace: UUID) throws {
        _ = try passTranscript(id, workspace: workspace)
        var next = state
        // Local-only history has no cloud tombstone and no memory dependencies.
        next.conversations.removeAll { $0.id == id && $0.workspaceID == workspace && $0.vaultOnly == true && $0.localOnly == true }
        try commit(next)
    }
    public func updateConversation(_ id: UUID, workspace: UUID, title: String? = nil, pinned: Bool? = nil, archived: Bool? = nil) throws {
        try check(workspace)
        guard let i = state.conversations.firstIndex(where: { $0.id == id && $0.workspaceID == workspace && $0.deletedAt == nil && $0.vaultOnly != true }) else { throw KelvinError.missingRecord }
        var next = state
        if let title { let clean = title.trimmingCharacters(in: .whitespacesAndNewlines); guard !clean.isEmpty, clean.count <= 200, clean.utf8.count <= 800 else { throw KelvinError.invalidInput }; next.conversations[i].title = clean }
        if let pinned { next.conversations[i].pinned = pinned }
        if let archived { next.conversations[i].archived = archived }
        try commit(next)
    }
    public func continueConversation(_ id: UUID, workspace: UUID, through: UUID? = nil) throws -> Conversation {
        let old = try transcript(id, workspace: workspace)
        guard old.localOnly != true else { throw KelvinError.denied }
        let next = state; var new = Conversation(workspaceID: workspace, title: String(old.title.prefix(200))); new.continuedFrom = old.id
        if let through { guard old.messages.contains(where: { $0.id == through && $0.role == .assistant }) else { throw KelvinError.missingRecord }; new.continuedThrough = through }
        else { new.continuedThrough = old.messages.last(where: { $0.role == .assistant && $0.alternativeOfID == nil })?.id }
        try database.append(to: new, position: next.conversations.count, startingAt: 0, messages: [], create: true); state.conversations.append(new); return new
    }
    // Follow the chain at its frozen branch anchors; stop at deletion, workspace boundary or cycle.
    public func continuationSegments(_ id: UUID, workspace: UUID, limit: Int = 30) throws -> [RelatedContext] {
        let limit = max(0, min(limit, ConversationPolicy.limit))
        var remaining = limit, current = try transcript(id, workspace: workspace)
        var visited: Set<UUID> = [id]; var segments: [RelatedContext] = []
        while remaining > 0, let parent = current.continuedFrom, visited.insert(parent).inserted,
              let previous = state.conversations.first(where: { $0.id == parent && $0.workspaceID == workspace && $0.deletedAt == nil && $0.localOnly != true && $0.vaultOnly != true }) {
            let turns: [Message]
            if let point = current.continuedThrough {
                guard let index = previous.messages.firstIndex(where: { $0.id == point }) else { break }
                let chosen = previous.messages[index]
                if chosen.alternativeOfID != nil, let reply = chosen.replyToID, let original = previous.messages[..<index].firstIndex(where: { $0.id == reply && $0.role == .user }) {
                    turns = Array((Array(previous.messages[...original]) + [chosen]).suffix(remaining))
                } else { turns = Array(previous.messages[...index].suffix(remaining)) }
            } else { turns = Array(previous.messages.suffix(remaining)) }
            if !turns.isEmpty { segments.append(RelatedContext(conversationID: parent, messages: turns)); remaining -= turns.count }
            current = previous
        }
        return segments.reversed()
    }
    public func continuationHistory(_ id: UUID, workspace: UUID, limit: Int = 30) throws -> [Message] {
        try continuationSegments(id, workspace: workspace, limit: limit).flatMap(\.messages)
    }
    // Retrieve originals from the account's selected workspace, never from private/Vault-only chats.
    // The bounded shortlist is rebuilt from live storage; no stale derived index survives deletion.
    public func globalContext(workspace: UUID, current: UUID?, query: String, history: [Message], useMemory: Bool, useRelated: Bool, before: Date? = nil, language: String, byteBudget: Int = InfiniteContextBudget.defaultBytes, permits: @escaping @Sendable (String) -> Bool) throws -> ContextPlan {
        try check(workspace)
        var facts = useMemory ? GlobalContextSelection.memory(query: query, records: state.records, workspace: workspace, before: before, permits: permits) : []
        if useMemory {
            var seen = Set(facts.map(\.id))
            let seed = Array(facts.prefix(12))
            for fact in seed {
                for linked in PersonalContextGraph.neighbors(of: fact.id, workspace: workspace, records: state.records, links: state.links ?? []) where linked.isCurrent && linked.confirmed && linked.shareWithModels && (before.map { linked.updatedAt <= $0 } ?? true) && permits(linked.text) {
                    if seen.insert(linked.id).inserted { facts.insert(linked, at: min(facts.count, 12)) }
                }
            }
        }
        var excluded = Set<UUID>()
        var ancestor = current
        while let id = ancestor, excluded.insert(id).inserted {
            ancestor = state.conversations.first(where: { $0.id == id && $0.workspaceID == workspace && $0.deletedAt == nil })?.continuedFrom
        }
        struct Candidate { let related: RelatedContext; let score: Int; let date: Date }
        var candidates: [Candidate] = []
        let terms = GlobalContextSelection.terms(query)
        func better(_ a: Candidate, _ b: Candidate) -> Bool {
            if a.score != b.score { return a.score > b.score }
            if a.date != b.date { return a.date > b.date }
            return (a.related.messages.first?.id.uuidString ?? "") < (b.related.messages.first?.id.uuidString ?? "")
        }
        if useRelated {
            for chat in state.conversations where chat.workspaceID == workspace && chat.deletedAt == nil && chat.localOnly != true && chat.vaultOnly != true && !excluded.contains(chat.id) {
                try Task.checkCancellation()
                let titleScore = GlobalContextSelection.score(chat.title, terms: terms)
                let messages = GlobalContextSelection.safeHistory(chat.messages)
                var index = 0
                while index < messages.count {
                    if index % 32 == 0 { try Task.checkCancellation() }
                    let first = messages[index]; index += 1
                    // Alternative replies are not adjacent chronological exchanges.
                    if first.alternativeOfID != nil { continue }
                    var pair = [first]
                    if first.role == .user, index < messages.count, messages[index].role == .assistant, messages[index].alternativeOfID == nil {
                        pair.append(messages[index]); index += 1
                    }
                    guard pair.allSatisfy({ message in GlobalContextSelection.safeTurn(message) && message.text.utf8.count <= byteBudget && (before.map { message.date < $0 } ?? true) }) else { continue }
                    let relevance = pair.reduce(titleScore) { $0 + 2 * GlobalContextSelection.score($1.text, terms: terms) }
                    candidates.append(Candidate(related: RelatedContext(conversationID: chat.id, messages: pair), score: relevance, date: pair.last?.date ?? first.date))
                    if candidates.count >= 192 { candidates.sort(by: better); candidates.removeLast(candidates.count - 96) }
                }
            }
        }
        candidates.sort(by: better)
        let related = Array(candidates.lazy.map(\.related).filter { $0.messages.allSatisfy { permits($0.text) } }.prefix(80))
        try Task.checkCancellation()
        return try InfiniteContext.plan(input: query, history: history, memory: facts, related: related, language: language, byteBudget: byteBudget, permits: permits)
    }

    public func deleteConversation(_ id: UUID, workspace: UUID, forgetContext: Bool = false) throws {
        try check(workspace)
        guard let i = state.conversations.firstIndex(where: { $0.id == id && $0.workspaceID == workspace && $0.deletedAt == nil && $0.vaultOnly != true }) else { throw KelvinError.missingRecord }
        var next = state
        next.conversations[i] = Self.tombstone(next.conversations[i], forget: forgetContext)
        let deletions = next; Self.applyDeletions(from: deletions, to: &next)
        try commit(next)
    }
    private static func tombstone(_ original: Conversation, forget: Bool) -> Conversation {
        var c = original; c.title = ""; c.messages = []; c.pinned = nil; c.archived = nil; c.continuedFrom = nil; c.continuedThrough = nil; c.deletedAt = original.deletedAt ?? Date(); c.forgetContext = forget || original.forgetContext == true; return c
    }
    // Tombstones win during an explicit cloud conflict resolution in either direction.
    static func applyDeletions(from source: MemoryState, to target: inout MemoryState) {
        // Keep opaque deletion markers across devices, including during explicit conflict resolution.
        for w in source.workspaces where (source.deletedMemory ?? []).contains(where: { $0.workspaceID == w.id }) && !target.workspaces.contains(where: { $0.id == w.id }) { target.workspaces.append(w) }
        var deletedIDs = Set((target.deletedMemory ?? []).map(\.id))
        for marker in source.deletedMemory ?? [] where deletedIDs.insert(marker.id).inserted { target.deletedMemory = (target.deletedMemory ?? []) + [marker] }
        let all = source.conversations.filter { $0.deletedAt != nil } + target.conversations.filter { $0.deletedAt != nil }
        for c in all {
            guard target.workspaces.contains(where: { $0.id == c.workspaceID }) else { continue }
            if let i = target.conversations.firstIndex(where: { $0.id == c.id && $0.workspaceID == c.workspaceID }) {
                let existing = target.conversations[i]
                target.conversations[i] = tombstone(c, forget: existing.forgetContext == true || c.forgetContext == true)
            } else { target.conversations.append(tombstone(c, forget: c.forgetContext == true)) }
        }
        let removed = Set(target.conversations.filter { $0.deletedAt != nil }.map(\.id))
        let forgotten = Set(target.conversations.filter { $0.deletedAt != nil && $0.forgetContext == true }.map(\.id))
        for i in target.conversations.indices { if let parent = target.conversations[i].continuedFrom, removed.contains(parent) { target.conversations[i].continuedFrom = nil; target.conversations[i].continuedThrough = nil } }
        var drop = Set(target.records.filter { !$0.confirmed && $0.source == "model-suggestion" && !removed.isDisjoint(with: $0.sourceConversationIDs ?? []) }.map(\.id))
        for i in target.records.indices {
            guard let sources = target.records[i].sourceConversationIDs, !sources.isEmpty, !forgotten.isDisjoint(with: sources) else { continue }
            let remaining = sources.filter { !forgotten.contains($0) }
            if remaining.isEmpty { drop.insert(target.records[i].id) } else { target.records[i].sourceConversationIDs = remaining; target.records[i].sourceMessageID = nil }
        }
        for record in target.records where drop.contains(record.id) && deletedIDs.insert(record.id).inserted { target.deletedMemory = (target.deletedMemory ?? []) + [MemoryDeletion(id: record.id, workspaceID: record.workspaceID)] }
        drop.formUnion(deletedIDs)
        target.records.removeAll { drop.contains($0.id) }
        // Do not leave a proposal that would re-create a deleted knowledge record.
        let invalid = target.records.filter { !$0.confirmed && ($0.supersedesID.map { drop.contains($0) } ?? false) }
        for record in invalid where deletedIDs.insert(record.id).inserted { target.deletedMemory = (target.deletedMemory ?? []) + [MemoryDeletion(id: record.id, workspaceID: record.workspaceID)]; drop.insert(record.id) }
        target.records.removeAll { drop.contains($0.id) }
        target.links?.removeAll { drop.contains($0.from) || drop.contains($0.to) }
    }
    func mergeRemoteDeletions(_ incoming: MemoryState) throws { var next = state; Self.applyDeletions(from: incoming, to: &next); if next != state { try commit(next) } }
    private func privatePassLocation(_ id: UUID) throws -> Int? {
        if privatePassLocations == nil {
            var locations = [UUID: Int]()
            for (index, conversation) in state.conversations.enumerated() where conversation.localOnly == true && conversation.vaultOnly == true {
                try Task.checkCancellation()
                for message in conversation.messages {
                    // Ambiguous legacy identities may never be replayed.
                    locations[message.id] = locations[message.id] == nil ? index : -1
                }
            }
            privatePassLocations = locations
        }
        return privatePassLocations?[id]
    }

    // Retry can race presentation repair after a successful SQLite commit.
    // Only a matching linked chat turn in this workspace is eligible for replay.
    func committedPassAnswer(requestID: UUID, text: String, workspace: UUID) throws -> String? {
        try Task.checkCancellation()
        try check(workspace)
        guard let index = try privatePassLocation(requestID) else { return nil }
        guard state.conversations.indices.contains(index) else { throw KelvinError.invalidInput }
        let segment = state.conversations[index]
        guard segment.workspaceID == workspace, segment.deletedAt == nil,
              segment.vaultOnly == true, segment.localOnly == true,
              let position = segment.messages.firstIndex(where: { $0.id == requestID }),
              segment.messages.indices.contains(position + 1) else { throw KelvinError.denied }
        let user = segment.messages[position], answer = segment.messages[position + 1]
        guard user.role == .user, user.text.utf8.elementsEqual(text.utf8), GlobalContextSelection.safeTurn(user),
              answer.role == .assistant, answer.replyToID == requestID,
              answer.passOperation == nil, !answer.text.isEmpty else { throw KelvinError.denied }
        return answer.text
    }

    // Atomic transcript commit: no empty conversation or detached message on a failed write.
    func appendVaultExchange(user: Message, assistant: Message, conversation: UUID?, workspace: UUID, privateChat: Bool, separatePrivateThread: Bool = false, preferredTitle: String? = nil) throws -> UUID {
        try Task.checkCancellation()
        guard user.id != assistant.id else { throw KelvinError.invalidInput }
        if privateChat {
            guard try privatePassLocation(user.id) == nil, try privatePassLocation(assistant.id) == nil else { throw KelvinError.invalidInput }
        }
        try check(workspace)
        guard user.role == .user, assistant.role == .assistant, !user.text.isEmpty, !assistant.text.isEmpty,
              user.text.utf8.count <= 200_000, assistant.text.utf8.count <= 200_000,
              user.vaultCardIDs == nil, user.vaultDocumentIDs == nil, user.passOperation == nil, assistant.protectedAttachmentCount == nil,
              (assistant.passOperation == nil || privateChat),
              (user.passContextApproved == nil && assistant.passContextApproved == nil) ||
                (privateChat && user.passContextApproved == true && assistant.passContextApproved == true &&
                 GlobalContextSelection.safeTurn(user) && GlobalContextSelection.safeTurn(assistant)),
              (assistant.vaultDocumentIDs == nil || privateChat),
              (assistant.passTopicID == nil && assistant.passTopicTitle == nil && assistant.passRememberedFact == nil) || privateChat,
              (assistant.passTopicID == nil) == (assistant.passTopicTitle == nil),
              assistant.passTopicTitle.map({ !$0.isEmpty && $0.utf8.count <= 320 }) ?? true,
              assistant.passRememberedFact.map({ !$0.isEmpty && $0.utf8.count <= 2000 }) ?? true,
              (assistant.vaultDocumentIDs?.count ?? 0) <= 20,
              Set(assistant.vaultDocumentIDs ?? []).count == (assistant.vaultDocumentIDs?.count ?? 0),
              (user.protectedAttachmentCount.map { (1...12).contains($0) } ?? true),
              (assistant.vaultCardIDs?.count ?? 0) <= 20,
              Set(assistant.vaultCardIDs ?? []).count == (assistant.vaultCardIDs?.count ?? 0) else { throw KelvinError.invalidInput }
        var next = state
        let index: Int
        if privateChat, separatePrivateThread, let conversation {
            guard let existing = next.conversations.firstIndex(where: { $0.id == conversation && $0.workspaceID == workspace && $0.vaultOnly == true && $0.localOnly == true && $0.deletedAt == nil && $0.archived != true }) else { throw KelvinError.wrongWorkspace }
            index = existing
        } else if privateChat, !separatePrivateThread, let existing = next.conversations.lastIndex(where: { $0.workspaceID == workspace && $0.vaultOnly == true && $0.localOnly == true && $0.deletedAt == nil && $0.archived != true && ConversationPolicy.permits($0.messages.count) }) { index = existing }
        else if !privateChat, let conversation {
            guard let existing = next.conversations.firstIndex(where: { $0.id == conversation && $0.workspaceID == workspace && $0.localOnly != true && $0.vaultOnly != true && $0.deletedAt == nil && $0.archived != true }) else { throw KelvinError.wrongWorkspace }
            index = existing
        } else {
            var c = Conversation(workspaceID: workspace, title: privateChat && !separatePrivateThread ? "Vault" : KelvinDiscussionTitle.title(user: user, assistant: assistant, preferred: preferredTitle))
            if privateChat { c.localOnly = true; c.vaultOnly = true }
            next.conversations.append(c); index = next.conversations.count - 1
        }
        guard ConversationPolicy.permits(next.conversations[index].messages.count) else { throw KelvinError.conversationLimit }
        guard !next.conversations[index].messages.contains(where: { $0.id == user.id || $0.id == assistant.id }) else { throw KelvinError.invalidInput }
        let start = next.conversations[index].messages.count
        try database.append(to: next.conversations[index], position: index, startingAt: start, messages: [user, assistant], create: index == state.conversations.count)
        next.conversations[index].messages += [user, assistant]; let id = next.conversations[index].id
        state = next
        if privateChat {
            privatePassLocations?[user.id] = index
            privatePassLocations?[assistant.id] = index
        }
        return id
    }
    func appendAlternative(_ message: Message, conversation: UUID, workspace: UUID) throws {
        try check(workspace)
        guard let i = state.conversations.firstIndex(where: { $0.id == conversation && $0.workspaceID == workspace && $0.deletedAt == nil && $0.archived != true && $0.localOnly != true }), message.role == .assistant, let reply = message.replyToID, let alternative = message.alternativeOfID, state.conversations[i].messages.contains(where: { $0.id == reply && $0.role == .user }), state.conversations[i].messages.contains(where: { $0.id == alternative && $0.role == .assistant }), !state.conversations[i].messages.contains(where: { $0.id == message.id }), !message.text.isEmpty, message.text.utf8.count <= 200_000 else { throw KelvinError.invalidInput }
        guard ConversationPolicy.permits(state.conversations[i].messages.count, adding: 1) else { throw KelvinError.conversationLimit }
        try database.append(to: state.conversations[i], position: i, startingAt: state.conversations[i].messages.count, messages: [message], create: false)
        state.conversations[i].messages.append(message)
    }
    func updateAnswer(_ id: UUID, workspace: UUID, feedback: Int? = nil, checklistKey: String? = nil, checked: Bool = false, privateChat: Bool = false) throws {
        try Task.checkCancellation()
        try check(workspace)
        let location: Int?
        if privateChat { location = try privatePassLocation(id) }
        else {
            location = state.conversations.firstIndex {
                $0.workspaceID == workspace && $0.deletedAt == nil && $0.vaultOnly != true &&
                $0.messages.contains(where: { $0.id == id && $0.role == .assistant })
            }
        }
        guard let i = location, state.conversations.indices.contains(i),
              state.conversations[i].workspaceID == workspace, state.conversations[i].deletedAt == nil,
              let j = state.conversations[i].messages.firstIndex(where: { $0.id == id && $0.role == .assistant })
        else { throw KelvinError.missingRecord }
        var next = state
        if let feedback { guard (-1...1).contains(feedback) else { throw KelvinError.invalidInput }; next.conversations[i].messages[j].feedback = feedback }
        if let checklistKey {
            guard checklistKey.utf8.count <= 100, checklistKey.range(of: "^[0-9.]+$", options: .regularExpression) != nil else { throw KelvinError.invalidInput }
            var values = next.conversations[i].messages[j].checklistState ?? [:]; values[checklistKey] = checked
            guard values.count <= 512 else { throw KelvinError.invalidInput }; next.conversations[i].messages[j].checklistState = values
        }
        try database.replaceMessage(next.conversations[i].messages[j], conversation: next.conversations[i], position: j)
        state = next
    }
    public func appendExchange(user: Message, assistant: Message, conversation: UUID, workspace: UUID) throws {
        try check(workspace)
        guard user.role == .user, assistant.role == .assistant, !user.text.isEmpty, !assistant.text.isEmpty,
              user.text.utf8.count <= 200_000, assistant.text.utf8.count <= 200_000,
              let i = state.conversations.firstIndex(where: { $0.id == conversation && $0.workspaceID == workspace && $0.deletedAt == nil && $0.archived != true && $0.localOnly != true }),
              !state.conversations[i].messages.contains(where: { $0.id == user.id || $0.id == assistant.id }) else { throw KelvinError.invalidInput }
        guard ConversationPolicy.permits(state.conversations[i].messages.count) else { throw KelvinError.conversationLimit }
        try database.append(to: state.conversations[i], position: i, startingAt: state.conversations[i].messages.count, messages: [user, assistant], create: false); state.conversations[i].messages += [user, assistant]
    }
}

// A draft is local author input only. It is never a submitted job, a conversation
// message or a memory record. It is deliberately absent from MemoryState, the
// recovery archive, the model context and the cloud synchronization payload.
struct KelvinTaskDraft: Identifiable, Equatable, Sendable, Codable {
    let id: UUID
    let workspace: UUID
    let text: String
    let isPriority: Bool
    let updatedAt: Date
    let revision: UUID
}

extension MemoryStore {
    private struct ActivityDraftEnvelope: Codable {
        let format: String
        let workspace: UUID
        let drafts: [KelvinTaskDraft]
    }
    private static let draftFormat = "kelvin-activity-drafts-v1"
    private static let draftFileLimit = 10 * 1024 * 1024
    // The app is the only writer. Two scenes can temporarily have different
    // MemoryStore instances; hold the same lock across read, compare and write.
    // No suspension points or MainActor callbacks inside this critical section.
    private static let draftFileLock = NSLock()

    private var draftFolder: URL {
        checkpointURL.deletingPathExtension().appendingPathExtension("activity-drafts-v1")
    }

    private static func validDraftText(_ text: String) -> Bool {
        // A single grapheme can contain arbitrarily many combining marks.
        text.utf8.count <= 65536 && text.count <= 2000 &&
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func draftAttributes(_ url: URL) throws -> [FileAttributeKey: Any]? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func readDrafts(_ workspace: UUID) throws -> [KelvinTaskDraft] {
        try Task.checkCancellation()
        try check(workspace)
        guard let folder = try draftAttributes(draftFolder) else { return [] }
        guard folder[.type] as? FileAttributeType == .typeDirectory else { throw KelvinError.denied }
        let url = draftFolder.appendingPathComponent(workspace.uuidString)
        guard let attrs = try draftAttributes(url) else { return [] }
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.intValue,
              size > 0, size <= Self.draftFileLimit else { throw KelvinError.invalidResponse }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let sealed = try handle.read(upToCount: size + 1), sealed.count == size else {
            throw KelvinError.invalidResponse
        }
        let plaintext = try checkpointCipher.open(sealed)
        guard plaintext.count <= Self.draftFileLimit else { throw KelvinError.invalidResponse }
        let box = try JSONDecoder().decode(ActivityDraftEnvelope.self, from: plaintext)
        guard box.format == Self.draftFormat, box.workspace == workspace, box.drafts.count <= 100,
              Set(box.drafts.map(\.id)).count == box.drafts.count,
              box.drafts.allSatisfy({ $0.workspace == workspace && Self.validDraftText($0.text) &&
                  $0.updatedAt.timeIntervalSinceReferenceDate.isFinite }) else { throw KelvinError.invalidResponse }
        try Task.checkCancellation()
        return box.drafts
    }

    private func writeDrafts(_ drafts: [KelvinTaskDraft], workspace: UUID) throws {
        let box = ActivityDraftEnvelope(format: Self.draftFormat, workspace: workspace, drafts: drafts)
        let plaintext = try JSONEncoder().encode(box)
        guard plaintext.count <= Self.draftFileLimit else { throw KelvinError.budgetExceeded }
        let sealed = try checkpointCipher.seal(plaintext)
        guard !sealed.isEmpty, sealed.count <= Self.draftFileLimit else { throw KelvinError.budgetExceeded }
        guard try checkpointCipher.open(sealed) == plaintext else { throw KelvinError.invalidResponse }
        var folder = draftFolder
        if try draftAttributes(folder) == nil {
            // Never re-create a removed account directory after account deletion.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        guard let attrs = try draftAttributes(folder),
              attrs[.type] as? FileAttributeType == .typeDirectory else { throw KelvinError.denied }
        #if canImport(Darwin)
        // Exclude the parent before publishing any data, even when an atomic
        // replacement changes file attributes. Fail closed on an exclusion error.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        #endif
        let url = folder.appendingPathComponent(workspace.uuidString)
        try Task.checkCancellation()
        #if os(iOS)
        try sealed.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try sealed.write(to: url, options: [.atomic])
        #endif
    }

    func activityDrafts(workspace: UUID) throws -> [KelvinTaskDraft] {
        Self.draftFileLock.lock()
        defer { Self.draftFileLock.unlock() }
        return try readDrafts(workspace).sorted { lhs, rhs in
            if lhs.isPriority != rhs.isPriority { return lhs.isPriority }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    @discardableResult
    func saveActivityDraft(id: UUID, workspace: UUID, text: String, isPriority: Bool,
                           expectedRevision: UUID?) throws -> KelvinTaskDraft {
        guard Self.validDraftText(text) else { throw KelvinError.invalidInput }
        Self.draftFileLock.lock()
        defer { Self.draftFileLock.unlock() }
        var drafts = try readDrafts(workspace)
        let draft = KelvinTaskDraft(id: id, workspace: workspace, text: text,
                                    isPriority: isPriority, updatedAt: Date(), revision: UUID())
        if let index = drafts.firstIndex(where: { $0.id == id }) {
            guard expectedRevision == drafts[index].revision else { throw KelvinError.busy }
            drafts[index] = draft
        } else {
            guard expectedRevision == nil else { throw KelvinError.busy }
            guard drafts.count < 100 else { throw KelvinError.budgetExceeded }
            drafts.append(draft)
        }
        try writeDrafts(drafts, workspace: workspace)
        return draft
    }

    func deleteActivityDraft(id: UUID, workspace: UUID, expectedRevision: UUID) throws {
        Self.draftFileLock.lock()
        defer { Self.draftFileLock.unlock() }
        var drafts = try readDrafts(workspace)
        guard let index = drafts.firstIndex(where: { $0.id == id }),
              drafts[index].revision == expectedRevision else { throw KelvinError.busy }
        drafts.remove(at: index)
        try writeDrafts(drafts, workspace: workspace)
    }
}
