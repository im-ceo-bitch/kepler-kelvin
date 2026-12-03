import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif
public protocol DataCipher: Sendable { func seal(_ data: Data) throws -> Data; func open(_ data: Data) throws -> Data }
public actor MemoryStore {
    private typealias State = MemoryState
    private var state: State
    private let database: EncryptedMemoryDatabase
    public init(file: URL, cipher: any DataCipher) throws {
        let (database, state) = try EncryptedMemoryDatabase.open(file:file,cipher:cipher)
        self.database = database; self.state = state
    }
    private func commit(_ next: State) throws {
        try database.write(from:state,to:next); state = next
    }
    private func check(_ id: UUID) throws { guard state.workspaces.contains(where: {$0.id == id}) else { throw KelvinError.wrongWorkspace } }
    public func learningLedger(workspace:UUID) throws -> LearningLedger {
        try check(workspace); return (state.learningLedgers ?? []).first{$0.workspaceID == workspace} ?? LearningLedger(workspaceID:workspace)
    }
    public func evolutionReport(workspace:UUID) async throws -> EvolutionReport {
        let ledger = try learningLedger(workspace:workspace)
        let tasks = try localTasks(workspace:workspace)
        let remote = try remoteRuns(workspace:workspace)
        let worker = Task.detached(priority:.utility) { EvolutionEngine.report(ledger:ledger,tasks:tasks,remoteRuns:remote) }
        return await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{worker.cancel()})
    }
    private func putLearningLedger(_ ledger:LearningLedger, in next: inout State) throws {
        try ledger.validate(); var rows = next.learningLedgers ?? []
        if let index = rows.firstIndex(where:{$0.workspaceID == ledger.workspaceID}) { rows[index] = ledger } else { rows.append(ledger) }
        next.learningLedgers = rows
    }
    private func permitsSkill(_ skill:LocalSkill, workspace:UUID) throws -> Bool {
        let ledger = try learningLedger(workspace:workspace)
        guard ledger.permits(skill) else { return false }
        if case .learning(_,_,let id?) = skill, let revision = ledger.revisions.first(where:{$0.id == id}) {
            return !EvolutionEngine.routeBlocked(revision:revision,tasks:try localTasks(workspace:workspace),workspace:workspace)
        }
        return true
    }
    public func learnedTask(name:String,input:String,workspace:UUID,id:UUID = UUID()) throws -> LocalTask {
        let ledger = try learningLedger(workspace:workspace)
        guard let active = ledger.revisions.first(where:{$0.plan.name == name && $0.status == .active}) else { throw KelvinError.missingRecord }
        guard !EvolutionEngine.routeBlocked(revision:active,tasks:try localTasks(workspace:workspace),workspace:workspace) else { throw KelvinError.denied }
        return try LocalTask(workspace:workspace,skill:.learning(plan:active.plan,input:input,revision:active.id),id:id)
    }
    public func routedTask(phrase:String,input:String,workspace:UUID,id:UUID = UUID()) throws -> LocalTask {
        let revision = try learningLedger(workspace:workspace).routeIntent(phrase)
        guard !EvolutionEngine.routeBlocked(revision:revision,tasks:try localTasks(workspace:workspace),workspace:workspace) else { throw KelvinError.denied }
        return try LocalTask(workspace:workspace,skill:.learning(plan:revision.plan,input:input,revision:revision.id),id:id)
    }
    public func changeLearnedRevision(_ id:UUID,workspace:UUID,activate:Bool) throws {
        var ledger = try learningLedger(workspace:workspace)
        if activate {
            guard let revision = ledger.revisions.first(where:{$0.id == id}) else { throw KelvinError.missingRecord }
            let tasks = try localTasks(workspace:workspace)
            if revision.status == .candidate {
                guard revision.evidence.allSatisfy({ evidence in tasks.contains(where:{$0.id == evidence && $0.phase == .succeeded && $0.resultReview != .incorrect}) }) else { throw KelvinError.denied }
            }
            guard !EvolutionEngine.routeBlocked(revision:revision,tasks:tasks,workspace:workspace) else { throw KelvinError.denied }
            try ledger.activate(id)
        } else { try ledger.revoke(id) }
        var n = state
        // Invalidate stale tasks atomically. A running worker cannot commit after this CAS.
        for i in (n.localTasks ?? []).indices {
            guard let task = n.localTasks?[i], task.workspaceID == workspace, !ledger.permits(task.skill), [.awaitingApproval,.queued,.running,.paused,.interrupted,.failed].contains(task.phase) else { continue }
            try n.localTasks?[i].cancel()
            if let cancelled = n.localTasks?[i] { ledger.recordAttempt(previous:task,next:cancelled) }
        }
        try putLearningLedger(ledger,in:&n)
        try commit(n)
    }
    public func localTasks(workspace: UUID) throws -> [LocalTask] { try check(workspace); return (state.localTasks ?? []).filter { $0.workspaceID == workspace } }
    private func validateLearningTaskCapacity(_ task:LocalTask) throws {
        guard case .learning = task.skill else { return }
        let count = (state.localTasks ?? []).filter { item in
            guard item.workspaceID == task.workspaceID, case .learning = item.skill else { return false }; return true
        }.count
        guard count < 500 else { throw KelvinError.budgetExceeded }
    }
    public func createLocalTask(_ task: LocalTask, workspace: UUID) throws {
        try check(workspace); guard task.workspaceID == workspace, task.phase == .awaitingApproval, task.attempt == 0, task.result == nil, task.githubObservation == nil, task.resultReview == nil, task.reviewedAt == nil, try permitsSkill(task.skill,workspace:workspace), !(state.localTasks ?? []).contains(where: {$0.id == task.id}) else { throw KelvinError.denied }
        try validateLearningTaskCapacity(task)
        var n = state; n.localTasks = (n.localTasks ?? []) + [task]; try commit(n)
    }
    public func updateLocalTask(previous: LocalTask, next: LocalTask) throws {
        try check(previous.workspaceID); guard let i = state.localTasks?.firstIndex(of:previous), next.id == previous.id, next.workspaceID == previous.workspaceID, next.skill == previous.skill, next.createdAt == previous.createdAt else { throw KelvinError.denied }
        guard previous.resultReview == next.resultReview, previous.reviewedAt == next.reviewedAt else { throw KelvinError.denied }
        if case .githubStatus = next.skill, next.phase == .succeeded {
            guard previous.phase == .running, previous.attempt == next.attempt, let evidence = next.githubObservation,
                  next.result == evidence.summary else { throw KelvinError.denied }
            try evidence.validate(for:next.skill)
        } else { guard previous.githubObservation == next.githubObservation else { throw KelvinError.denied } }
        var n = state
        var ledger = try learningLedger(workspace:next.workspaceID)
        if case .learning = next.skill {
            let legal: Bool
            switch (previous.phase,next.phase) {
            case (.awaitingApproval,.queued),(.paused,.queued),(.interrupted,.queued),(.failed,.queued),(.queued,.paused),(.running,.paused),(.running,.succeeded),(.running,.failed),(.awaitingApproval,.cancelled),(.queued,.cancelled),(.running,.cancelled),(.paused,.cancelled),(.interrupted,.cancelled),(.failed,.cancelled): legal = previous.attempt == next.attempt
            case (.queued,.running): legal = previous.attempt < 3 && next.attempt == previous.attempt + 1
            default: legal = false
            }
            guard legal else { throw KelvinError.denied }
            if [.queued,.running,.succeeded,.failed].contains(next.phase) { guard try permitsSkill(next.skill,workspace:next.workspaceID) else { throw KelvinError.denied } }
            if next.phase == .succeeded || next.phase == .failed {
                guard previous.phase == .running, previous.attempt == next.attempt else { throw KelvinError.denied }
                try ledger.observe(next,journal:state.localTasks ?? [])
            }
        }
        ledger.recordAttempt(previous:previous,next:next)
        if ledger != (try learningLedger(workspace:next.workspaceID)) { try putLearningLedger(ledger,in:&n) }
        n.localTasks?[i] = next; try commit(n)
    }
    public func reviewLocalResult(_ previous:LocalTask, workspace:UUID, value:LocalTask.ResultReview?) throws {
        try check(workspace)
        guard previous.workspaceID == workspace, let i = state.localTasks?.firstIndex(of:previous) else { throw KelvinError.denied }
        var next = previous; try next.reviewResult(value)
        var n = state; n.localTasks?[i] = next
        if value == .incorrect {
            var ledger = try learningLedger(workspace:workspace)
            let workspaceTasks = (n.localTasks ?? []).filter{$0.workspaceID == workspace}
            let blocked = Set(ledger.revisions.filter{EvolutionEngine.routeBlocked(revision:$0,tasks:workspaceTasks,workspace:workspace)}.map(\.id))
            for index in (n.localTasks ?? []).indices {
                guard let pending = n.localTasks?[index], pending.workspaceID == workspace,
                    case .learning(_,_,let revision?) = pending.skill, blocked.contains(revision),
                    [.awaitingApproval,.queued,.running,.paused,.interrupted,.failed].contains(pending.phase) else { continue }
                try n.localTasks?[index].cancel()
                if let cancelled = n.localTasks?[index] { ledger.recordAttempt(previous:pending,next:cancelled) }
            }
            try putLearningLedger(ledger,in:&n)
        }
        try commit(n)
    }
    public func removeLocalTask(_ id:UUID, workspace:UUID) throws {
        try check(workspace); guard let task = state.localTasks?.first(where:{$0.id == id && $0.workspaceID == workspace}), [.succeeded,.failed,.cancelled,.interrupted,.paused].contains(task.phase) else { throw KelvinError.denied }
        var n = state; n.localTasks?.removeAll{$0.id == id && $0.workspaceID == workspace}
        // Deletion is allowed for privacy, but must not silently re-enable a known rejected route.
        if task.resultReview == .incorrect, case .learning(let plan,_,let revisionID) = task.skill {
            var ledger = try learningLedger(workspace:workspace)
            let affected = Set(ledger.revisions.filter{$0.id == revisionID || (revisionID == nil && $0.plan == plan)}.map(\.id))
            ledger.intents = ledger.learnedIntents.filter{!affected.contains($0.revisionID)}
            try putLearningLedger(ledger,in:&n)
        }
        try commit(n)
    }
    public func recoverLocalTasks() throws {
        var n = state
        for i in (n.localTasks ?? []).indices {
            guard let previous = n.localTasks?[i] else { continue }
            n.localTasks?[i].recover()
            if let next = n.localTasks?[i], previous.phase == .running, next.phase == .interrupted {
                var ledger = (n.learningLedgers ?? []).first{$0.workspaceID == next.workspaceID} ?? LearningLedger(workspaceID:next.workspaceID)
                ledger.recordAttempt(previous:previous,next:next); try putLearningLedger(ledger,in:&n)
            }
        }
        if n != state { try commit(n) }
    }
    public func remoteRuns(workspace: UUID) throws -> [RemoteRun] { try check(workspace); return (state.remoteRuns ?? []).filter { $0.workspaceID == workspace } }
    public func createRemoteRun(_ run: RemoteRun, workspace: UUID) throws {
        try check(workspace); guard run.workspaceID == workspace, run.phase == .prepared, run.outcomeReview == nil, run.reviewedAt == nil, !(state.remoteRuns ?? []).contains(where: {$0.id == run.id}) else { throw KelvinError.denied }
        var n = state; n.remoteRuns = (n.remoteRuns ?? []) + [run]; try commit(n)
    }
    /// Compare-and-swap prevents a stale socket callback from overwriting a concurrent stop.
    public func updateRemoteRun(previous: RemoteRun, next: RemoteRun) throws {
        try check(previous.workspaceID)
        guard let i = state.remoteRuns?.firstIndex(of:previous), previous.id == next.id, previous.workspaceID == next.workspaceID, previous.origin == next.origin, previous.prompt == next.prompt, previous.createdAt == next.createdAt else { throw KelvinError.denied }
        guard previous.outcomeReview == next.outcomeReview, previous.reviewedAt == next.reviewedAt else { throw KelvinError.denied }
        var n = state; n.remoteRuns?[i] = next; try commit(n)
    }
    public func reviewRemoteOutcome(_ previous:RemoteRun, workspace:UUID, value:RemoteRun.OutcomeReview?) throws {
        try check(workspace)
        guard previous.workspaceID == workspace, let i = state.remoteRuns?.firstIndex(of:previous) else { throw KelvinError.denied }
        var next = previous; try next.reviewOutcome(value)
        var n = state; n.remoteRuns?[i] = next; try commit(n)
    }
    public func recoverRemoteRuns() throws {
        var n = state; for i in (n.remoteRuns ?? []).indices { n.remoteRuns?[i].connectionLost(); n.remoteRuns?[i].failBeforeSubmission() }; if n != state { try commit(n) }
    }
    public func workspaces() -> [Workspace] { state.workspaces }
    public func createWorkspace(_ name: String) throws -> Workspace { guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 120 else { throw KelvinError.invalidInput }; let w = Workspace(name: name); var n = state; n.workspaces.append(w); try commit(n); return w }
    public func records(_ workspace: UUID) throws -> [MemoryRecord] { try check(workspace); return state.records.filter{$0.workspaceID == workspace} }
    public func add(_ record: MemoryRecord, workspace: UUID) throws { try check(workspace); guard record.workspaceID == workspace else { throw KelvinError.wrongWorkspace }; try Self.validate(record); guard !state.records.contains(where: {$0.id == record.id}) else { throw KelvinError.invalidInput }; var n = state; n.records.append(record); try commit(n) }
    private static func validate(_ r: MemoryRecord) throws { guard !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, r.text.utf8.count <= 100_000, r.source.utf8.count <= 1000, r.revisions.allSatisfy({ $0.text.utf8.count <= 100_000 }), r.updatedAt >= r.createdAt, (0...1).contains(r.confidence) else { throw KelvinError.invalidInput } }
    public func edit(_ id: UUID, workspace: UUID, text: String, confirmed: Bool, share: Bool, expectedUpdatedAt: Date? = nil) throws {
        try check(workspace)
        guard let i = state.records.firstIndex(where: {$0.id == id && $0.workspaceID == workspace}) else { throw KelvinError.missingRecord }
        let original = state.records[i]
        if let expectedUpdatedAt, original.updatedAt != expectedUpdatedAt { throw KelvinError.denied }
        var n = state
        if !original.confirmed, confirmed, let key = original.learningKey {
            let previous = n.records.filter { $0.workspaceID == workspace && $0.confirmed && $0.learningKey == key }
            guard previous.count <= 1, previous.first?.id == original.learningBaseID,
                  previous.first?.updatedAt == original.learningBaseUpdatedAt else { throw KelvinError.denied }
            if let old = previous.first, let j = n.records.firstIndex(where: {$0.id == old.id}) {
                n.records[j].revisions.append(.init(text: old.text, date: old.updatedAt))
                n.records[j].text = text; n.records[j].updatedAt = Date()
                n.records[j].learningEvent = original.learningEvent
                n.records[j].shareWithModels = share
                try Self.validate(n.records[j])
                n.records.removeAll {$0.id == id}
                n.links?.removeAll {$0.workspaceID == workspace && ($0.from == id || $0.to == id)}
            } else {
                n.records[i].text = text; n.records[i].updatedAt = Date(); n.records[i].confirmed = true; n.records[i].shareWithModels = share
                try Self.validate(n.records[i])
            }
        } else {
            n.records[i].revisions.append(.init(text: original.text, date: original.updatedAt))
            n.records[i].text = text; n.records[i].updatedAt = Date(); n.records[i].confirmed = confirmed; n.records[i].shareWithModels = confirmed && share
            try Self.validate(n.records[i])
        }
        try commit(n)
    }
    public func delete(_ id: UUID, workspace: UUID) throws { try check(workspace); var n = state; n.records.removeAll{$0.id == id && $0.workspaceID == workspace}; n.links?.removeAll { $0.workspaceID == workspace && ($0.from == id || $0.to == id) }; guard n.records.count != state.records.count else { throw KelvinError.missingRecord }; try commit(n) }
    public func conversations(_ workspace: UUID) throws -> [Conversation] { try check(workspace); return state.conversations.filter{$0.workspaceID == workspace} }
    public func createConversation(workspace: UUID, title: String) throws -> Conversation { try check(workspace); guard !title.isEmpty, title.count <= 200 else { throw KelvinError.invalidInput }; let c = Conversation(workspaceID: workspace, title: title); var n = state; n.conversations.append(c); try commit(n); return c }
    public func markConversationLocal(_ id: UUID, workspace: UUID) throws {
        try check(workspace)
        guard let i = state.conversations.firstIndex(where: { $0.id == id && $0.workspaceID == workspace }) else { throw KelvinError.missingRecord }
        guard state.conversations[i].localOnly != true else { return }
        var n = state; n.conversations[i].localOnly = true; try commit(n)
    }
    public func updateConversation(_ id: UUID, workspace: UUID, title: String? = nil, pinned: Bool? = nil, archived: Bool? = nil) throws {
        try check(workspace)
        guard let i = state.conversations.firstIndex(where: { $0.id == id && $0.workspaceID == workspace }) else { throw KelvinError.missingRecord }
        var n = state
        if let title { let clean = title.trimmingCharacters(in: .whitespacesAndNewlines); guard !clean.isEmpty, clean.count <= 200 else { throw KelvinError.invalidInput }; n.conversations[i].title = clean }
        if let pinned { n.conversations[i].pinned = pinned }
        if let archived { n.conversations[i].archived = archived }
        try commit(n)
    }
    public func deleteConversation(_ id: UUID, workspace: UUID) throws {
        try check(workspace)
        guard state.conversations.contains(where: { $0.id == id && $0.workspaceID == workspace }) else { throw KelvinError.missingRecord }
        guard !(state.requests ?? []).contains(where: { $0.conversationID == id && $0.workspaceID == workspace && $0.phase == .running }) else { throw KelvinError.busy }
        var n = state; n.conversations.removeAll { $0.id == id && $0.workspaceID == workspace }; n.requests?.removeAll { $0.conversationID == id && $0.workspaceID == workspace }; try commit(n)
    }
    public func branchConversation(_ id: UUID, through messageID: UUID, workspace: UUID) throws -> Conversation {
        try check(workspace)
        guard let source = state.conversations.first(where: { $0.id == id && $0.workspaceID == workspace }), let end = source.messages.firstIndex(where: { $0.id == messageID }) else { throw KelvinError.missingRecord }
        var c = Conversation(workspaceID: workspace, title: String((source.title + " · Branch").prefix(200)))
        c.localOnly = source.localOnly
        c.messages = source.messages[...end].map { Message(role: $0.role, text: $0.text, voiceTone: $0.voiceTone) }
        var n = state; n.conversations.append(c); try commit(n); return c
    }
    public func append(_ message: Message, conversation: UUID, workspace: UUID) throws { try check(workspace); guard let i = state.conversations.firstIndex(where: {$0.id == conversation && $0.workspaceID == workspace}) else { throw KelvinError.missingRecord }; guard !state.conversations[i].messages.contains(where: {$0.id == message.id}), !message.text.isEmpty, message.text.utf8.count <= 200_000 else { throw KelvinError.invalidInput }; var n = state; n.conversations[i].messages.append(message); try commit(n) }
    public func snapshot(_ workspace: UUID) throws -> WorkspaceSnapshot { try check(workspace); return WorkspaceSnapshot(conversations:try conversations(workspace),records:try records(workspace),links:try links(workspace),requests:(state.requests ?? []).filter { $0.workspaceID == workspace }) }
    public func recoverInterruptedRequests() throws {
        var n = state, changed = false
        for i in (n.requests ?? []).indices where n.requests?[i].phase == .running { n.requests?[i].phase = .interrupted; n.requests?[i].updatedAt = Date(); changed = true }
        if changed { try commit(n) }
    }
    public func beginRequest(_ message:Message, conversation:UUID, workspace:UUID, learningEnabled: Bool = false, protectedValues: [String] = []) throws -> ConversationRequest {
        try check(workspace); guard let index = state.conversations.firstIndex(where: { $0.id == conversation && $0.workspaceID == workspace }), message.role == .user, !message.text.isEmpty, message.text.utf8.count <= 24_000 else { throw KelvinError.invalidInput }
        guard !(state.requests ?? []).contains(where: { $0.workspaceID == workspace && $0.conversationID == conversation && $0.phase == .running }), !state.conversations[index].messages.contains(where: { $0.id == message.id }) else { throw KelvinError.busy }
        var n = state; n.conversations[index].messages.append(message)
        if learningEnabled {
            n.records = UnderstandingIntegration.learn(message, workspace: workspace, records: n.records, protectedValues: protectedValues)
        }
        let r = ConversationRequest(workspaceID:workspace,conversationID:conversation,messageID:message.id)
        n.requests = (n.requests ?? []).filter { $0.conversationID != conversation || $0.workspaceID != workspace } + [r]
        try commit(n); return r
    }
    public func resumeRequest(conversation:UUID, workspace:UUID) throws -> ConversationRequest {
        try check(workspace)
        guard let i = state.requests?.firstIndex(where: { $0.conversationID == conversation && $0.workspaceID == workspace }), let r = state.requests?[i], [.interrupted,.failed,.cancelled].contains(r.phase), state.conversations.first(where: { $0.id == conversation && $0.workspaceID == workspace })?.messages.last?.id == r.messageID else { throw KelvinError.invalidInput }
        var n = state; n.requests?[i].phase = .running; n.requests?[i].attemptID = UUID(); n.requests?[i].updatedAt = Date(); try commit(n); return n.requests![i]
    }
    public func finishRequest(_ request:ConversationRequest, response:Message, proposedTask:LocalTask? = nil, applyIntentEdit:Bool = false, protectedValues:[String] = []) throws {
        try check(request.workspaceID)
        guard let i = state.requests?.firstIndex(where: { $0.id == request.id && $0.attemptID == request.attemptID && $0.workspaceID == request.workspaceID && $0.conversationID == request.conversationID && $0.phase == .running }), let c = state.conversations.firstIndex(where: { $0.id == request.conversationID && $0.workspaceID == request.workspaceID }), state.conversations[c].messages.last?.id == request.messageID, response.role == .assistant, !response.text.isEmpty, response.text.utf8.count <= 200_000 else { throw KelvinError.invalidInput }
        var n = state; n.conversations[c].messages.append(response); n.requests?[i].phase = .completed; n.requests?[i].updatedAt = Date()
        if applyIntentEdit {
            guard proposedTask == nil, let message = state.conversations[c].messages.last, message.role == .user else { throw KelvinError.denied }
            try TrustEngine.rejectSecrets([message.text],protectedValues:protectedValues)
            var ledger = try learningLedger(workspace:request.workspaceID)
            switch try LearningCommand.parse(message.text) {
            case .bind(let name,let phrase):
                guard let revision = ledger.revisions.first(where:{$0.plan.name == name && $0.status == .active}) else { throw KelvinError.missingRecord }
                try TrustEngine.rejectSecrets([name,phrase],protectedValues:protectedValues)
                try ledger.bindIntent(phrase,revision:revision.id)
            case .unbind(let phrase): try ledger.unbindIntent(phrase)
            default: throw KelvinError.denied
            }
            try putLearningLedger(ledger,in:&n)
        }
        if let task = proposedTask { guard task.id == request.id, task.workspaceID == request.workspaceID, task.phase == .awaitingApproval, task.attempt == 0, task.result == nil, task.githubObservation == nil, task.resultReview == nil, task.reviewedAt == nil, try permitsSkill(task.skill,workspace:request.workspaceID), !(n.localTasks ?? []).contains(where: {$0.id == task.id}) else { throw KelvinError.denied }; try validateLearningTaskCapacity(task); n.localTasks = (n.localTasks ?? []) + [task] }
        try commit(n)
    }
    /// Bind semantic work to a real, still-current completed conversation request. No external text can enter memory.
    public func completedSemanticSource(_ request:ConversationRequest) throws -> Message {
        try check(request.workspaceID)
        guard (state.requests ?? []).contains(where:{$0.id == request.id && $0.attemptID == request.attemptID && $0.workspaceID == request.workspaceID && $0.conversationID == request.conversationID && $0.messageID == request.messageID && $0.phase == .completed}),
              let conversation = state.conversations.first(where:{$0.id == request.conversationID && $0.workspaceID == request.workspaceID}),
              let message = conversation.messages.first(where:{$0.id == request.messageID && $0.role == .user}) else { throw KelvinError.denied }
        return message
    }
    public func applySemanticLearning(_ output:String, request:ConversationRequest, protectedValues:[String]) throws -> Bool {
        try Task.checkCancellation()
        let message = try completedSemanticSource(request)
        let next = try SemanticLearning.apply(output,to:message,workspace:request.workspaceID,records:state.records,protectedValues:protectedValues)
        guard next != state.records else { return false }
        var n = state; n.records = next; try commit(n); return true
    }
    public func failRequest(_ request:ConversationRequest, cancelled:Bool) throws {
        try check(request.workspaceID); guard let i = state.requests?.firstIndex(where: { $0.id == request.id && $0.attemptID == request.attemptID && $0.workspaceID == request.workspaceID && $0.conversationID == request.conversationID && $0.phase == .running }) else { throw KelvinError.invalidInput }
        var n = state; n.requests?[i].phase = cancelled ? .cancelled : .failed; n.requests?[i].updatedAt = Date(); try commit(n)
    }
    public func links(_ workspace: UUID) throws -> [MemoryLink] { try check(workspace); return (state.links ?? []).filter { $0.workspaceID == workspace } }
    public func link(_ link: MemoryLink, workspace: UUID) throws { try check(workspace); try PersonalContextGraph.validate(link, records: state.records, workspace: workspace); guard !(state.links ?? []).contains(where: { $0.id == link.id || ($0.workspaceID == workspace && $0.from == link.from && $0.to == link.to && $0.relation == link.relation) }) else { throw KelvinError.invalidInput }; var n = state; n.links = (n.links ?? []) + [link]; try commit(n) }
    public func unlink(_ id: UUID, workspace: UUID) throws { try check(workspace); var n = state; let old = n.links ?? []; n.links = old.filter { $0.id != id || $0.workspaceID != workspace }; guard old.count != n.links?.count else { throw KelvinError.missingRecord }; try commit(n) }
    public func export(workspace: UUID) throws -> Data { try check(workspace); let w = state.workspaces.first{$0.id == workspace}!; return try JSONEncoder().encode(PortableMemory(archive: MemoryArchive(version: 1, workspace: w, records: records(workspace), conversations: conversations(workspace), links: links(workspace)))) }
    private func addingArchive(_ a: MemoryArchive, to next: State) throws -> State { guard a.version == 1 else { throw KelvinError.unsupportedVersion }; guard !next.workspaces.contains(where: {$0.id == a.workspace.id}), !a.workspace.name.isEmpty, a.workspace.name.count <= 120, a.records.allSatisfy({$0.workspaceID == a.workspace.id}), a.conversations.allSatisfy({$0.workspaceID == a.workspace.id}), Set(a.records.map(\.id)).count == a.records.count, Set(a.conversations.map(\.id)).count == a.conversations.count, Set(a.records.map(\.id)).isDisjoint(with: next.records.map(\.id)), Set(a.conversations.map(\.id)).isDisjoint(with: next.conversations.map(\.id)) else { throw KelvinError.invalidInput }; for r in a.records { try Self.validate(r) }; guard a.conversations.allSatisfy({!$0.title.isEmpty && $0.title.count <= 200 && Set($0.messages.map(\.id)).count == $0.messages.count && $0.messages.allSatisfy{!$0.text.isEmpty && $0.text.utf8.count <= 200_000}}) else {throw KelvinError.invalidInput}; let importedLinks = a.links ?? []; guard Set(importedLinks.map(\.id)).count == importedLinks.count, Set(importedLinks.map(\.id)).isDisjoint(with: (next.links ?? []).map(\.id)) else { throw KelvinError.invalidInput }; for link in importedLinks { try PersonalContextGraph.validate(link, records: a.records, workspace: a.workspace.id) }; var n = next; n.links = (n.links ?? []) + importedLinks; n.workspaces.append(a.workspace); n.records += a.records.map { var r = $0; r.shareWithModels = false; return r }; n.conversations += a.conversations; return n }
    public func importArchive(_ data: Data) throws -> Workspace {
        let a = try PortableMemory.decode(data)
        try commit(addingArchive(a, to: state)); return a.workspace
    }
    /// Actor-isolated snapshot; no interleaved workspace modifications during export.
    public func exportPersonalMemory() throws -> Data {
        guard !state.workspaces.isEmpty, state.workspaces.count <= 128 else { throw KelvinError.invalidInput }
        let archives = try state.workspaces.map { w in
            MemoryArchive(version: 1, workspace: w, records: try records(w.id), conversations: try conversations(w.id), links: try links(w.id))
        }
        var drafts: [PersonalMemoryBundle.SkillDrafts] = []
        for w in state.workspaces {
            let ledger = try learningLedger(workspace: w.id)
            let available = ledger.recoveryDrafts + ledger.revisions.filter { $0.status == .active || $0.status == .candidate }.map(\.plan)
            var seen = Set<String>()
            let plans = available.filter { seen.insert($0.name + ":" + $0.description).inserted }
            try PersonalMemoryBundle.validatePlans(plans)
            if !plans.isEmpty { drafts.append(.init(workspaceID: w.id, plans: plans)) }
        }
        let data = try JSONEncoder().encode(PersonalMemoryBundle(archives: archives, skillDrafts: drafts))
        guard data.count <= PersonalMemoryBundle.maximumBytes else { throw KelvinError.invalidInput }
        return data
    }
    /// Validate every workspace and protected value before a single database commit.
    /// Never restores runtime execution approvals or overwrites local workspaces.
    public func importPersonalMemory(_ data: Data, protectedValues: [String]) throws -> [Workspace] {
        let bundle = try PersonalMemoryBundle.read(data)
        try TrustEngine.rejectSecrets(bundle.protectedTexts, protectedValues: protectedValues)
        var next = state
        for archive in bundle.archives {
            try Task.checkCancellation(); next = try addingArchive(archive, to: next)
        }
        // Imported conversations must not silently become cloud context.
        let imported = Set(bundle.archives.map { $0.workspace.id })
        for i in next.conversations.indices where imported.contains(next.conversations[i].workspaceID) { next.conversations[i].localOnly = true }
        for draft in bundle.skillDrafts ?? [] {
            var ledger = LearningLedger(workspaceID: draft.workspaceID)
            ledger.recoveredPlans = draft.plans
            try putLearningLedger(ledger, in: &next)
        }
        try Task.checkCancellation(); try commit(next)
        return bundle.archives.map(\.workspace)
    }
}
public enum ContextEngine {
    /// Local semantic scoring is optional: absent language/model support falls back to lexical retrieval.
    public typealias SemanticScorer = (String, String) -> Double?
    private static func appleSemantic(_ query: String, _ text: String) -> Double? {
        #if canImport(NaturalLanguage)
        let recognizer = NLLanguageRecognizer(); recognizer.processString(query)
        guard let language = recognizer.dominantLanguage, let embedding = NLEmbedding.sentenceEmbedding(for: language) else { return nil }
        let sample = String(text.prefix(1000)); guard embedding.vector(for: query) != nil, embedding.vector(for: sample) != nil else { return nil }
        let distance = embedding.distance(between: query, and: sample)
        return distance.isFinite ? max(0, min(1, 1 - distance)) : nil
        #else
        return nil
        #endif
    }
    public static func select(query: String, workspace: UUID, records: [MemoryRecord], byteBudget: Int = 4000, semantic: SemanticScorer? = nil) -> [MemoryRecord] {
        let words = Set(query.lowercased().split(whereSeparator: {!$0.isLetter && !$0.isNumber}).map(String.init)); guard !words.isEmpty else {return []}
        let pending = records.filter { $0.workspaceID == workspace && !$0.confirmed }
        let unresolved = Set(records.filter { record in
            record.workspaceID == workspace && record.confirmed && pending.contains { $0.learningBaseID == record.id && $0.learningBaseUpdatedAt == record.updatedAt }
        }.map(\.id))
        let eligible = records.filter { $0.workspaceID == workspace && $0.confirmed && $0.shareWithModels && !unresolved.contains($0.id) && UnderstandingIntegration.modelText($0).utf8.count + 16 <= byteBudget }
        var ranked: [(MemoryRecord, Double)] = []
        // Semantic candidates are bounded to keep older iPhones responsive; lexical search still covers every eligible record.
        let semanticIDs = Set(eligible.sorted { $0.updatedAt > $1.updatedAt }.prefix(64).map(\.id))
        let scorer = semantic ?? appleSemantic
        for r in eligible {
            let tokens = Set(r.text.lowercased().split(whereSeparator: {!$0.isLetter && !$0.isNumber}).map(String.init))
            let lexical = Double(words.intersection(tokens).count)
            let related = semanticIDs.contains(r.id) ? scorer(String(query.prefix(512)), r.text) : nil
            let similarity = related.flatMap { $0.isFinite && (0...1).contains($0) && $0 >= 0.55 ? $0 : nil } ?? 0
            let score = lexical + similarity + UnderstandingIntegration.personalizationWeight(r)
            if score > 0 { ranked.append((r, score)) }
        }
        ranked.sort { lhs, rhs in
            if lhs.1 == rhs.1 { return lhs.0.updatedAt > rhs.0.updatedAt }
            return lhs.1 > rhs.1
        }
        var result: [MemoryRecord] = []; var remaining = max(0, byteBudget); for (r, _) in ranked where UnderstandingIntegration.modelText(r).utf8.count + 16 <= remaining { result.append(r); remaining -= UnderstandingIntegration.modelText(r).utf8.count + 16 }; return result
    }
}

public extension ContextEngine {
    /// Retain the newest user message and complete earlier user/assistant pairs only.
    static func history(_ messages: [Message], byteBudget: Int = 24_000) throws -> [Message] {
        guard let last = messages.last, last.role == .user, !last.text.isEmpty, last.text.utf8.count <= byteBudget else { throw KelvinError.budgetExceeded }
        var result = [last], remaining = byteBudget - last.text.utf8.count, index = messages.count - 1
        while index >= 2 {
            let assistant = messages[index-1], user = messages[index-2]
            if assistant.role == .user { index -= 1; continue }
            if user.role != .user { break }
            let size = assistant.text.utf8.count + user.text.utf8.count
            guard size <= remaining else { break }
            result.insert(contentsOf: [user, assistant], at: 0); remaining -= size; index -= 2
        }
        return result
    }
}
