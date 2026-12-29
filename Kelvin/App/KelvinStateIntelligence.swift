import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    func addAttachment(_ url: URL) async {
        guard !busy, let store, let w = workspace, initialRestoreComplete, !chatReadOnly, !reachedChatLimit else { return }
        guard let operation = beginOperation(.conversation) else { return }; defer { endOperation(operation) }
        do { let account = session.account.id; let item = try await KelvinBackground.run { try KelvinAttachments.importFile(url, account: account) }
            // The file is not referenced until the conversation write commits.
            var committed = false
            defer { if !committed { try? FileManager.default.removeItem(at: KelvinAttachments.path(item, account: account)) } }
            try Task.checkCancellation(); try requireInteractiveSession(); guard workspace == w else { throw KelvinError.wrongWorkspace }
            let id: UUID; if let conversation { id = conversation } else { let c = try await store.createConversation(workspace: w, title: String(item.name.prefix(80))); id = c.id; conversation = id }
            try await store.appendAttachment(item, conversation: id, workspace: w); committed = true; try await refresh(w)
        } catch { reportOperationError(error) }
    }
    func reply(_ text: String, model: String, useMemory: Bool, useRelatedHistory: Bool = false, retryOf: UUID? = nil, webSearch: Bool = false, onEvent: (@Sendable (PassResponseEvent) -> Void)? = nil, onContext: (@MainActor () -> Void)? = nil, onSaved: (@MainActor () -> Void)? = nil) async throws {
        guard !busy, let w = workspace, let store else { throw KelvinError.busy }
        guard !chatReadOnly else { throw KelvinError.denied }; guard ConversationPolicy.permits(messages.count, adding: retryOf == nil ? 2 : 1) else { throw KelvinError.conversationLimit }
        guard let operation = beginOperation(.intelligence) else { throw KelvinError.busy }; defer { endOperation(operation); scheduleCloudSync() }
        let secrets = try await vault.protectedValues()
        guard PassCloudPrivacy.permits(text, secrets: secrets) else { throw KelvinError.denied }
        let originalUser: Message?
        var originalHistory = messages
        if let retryOf {
            guard let index = messages.firstIndex(where: { $0.id == retryOf && $0.role == .assistant }), (messages[index].vaultCardIDs ?? []).isEmpty else { throw KelvinError.denied }
            let target = messages[index]
            let userIndex = target.replyToID.flatMap { id in messages.firstIndex(where: { $0.id == id && $0.role == .user }) } ?? messages[..<index].lastIndex(where: { $0.role == .user })
            guard let userIndex, GlobalContextSelection.safeHistory(messages).contains(messages[userIndex]), GlobalContextSelection.safeHistory(messages).contains(target), messages[userIndex].text == text, (messages[userIndex].protectedAttachmentCount ?? 0) == 0, (messages[userIndex].attachments ?? []).isEmpty else { throw KelvinError.denied }
            originalUser = messages[userIndex]; originalHistory = Array(messages[..<userIndex])
        } else { originalUser = nil }
        // Working dialogue is part of every normal chat request, including web retries.
        // Optional account-wide memory remains excluded from explicit web requests.
        let history = projectedVaultDialogue(inheritedHistory, secrets: secrets, workspace: w) + projectedVaultDialogue(originalHistory, secrets: secrets, workspace: w)
        if !history.isEmpty || (!webSearch && (useMemory || useRelatedHistory)) { onContext?() }
        let contextBytes = InfiniteContextBudget.bytes(verifiedContextTokens: PassSIWCAccount.shared.contextTokens(for: model))
        let permits: @Sendable (String) -> Bool = { value in
            PassCloudPrivacy.permits(value, secrets: secrets, maxBytes: contextBytes) && (try? TrustEngine.rejectSecrets([value], protectedValues: secrets)) != nil
        }
        var plan = try await store.globalContext(workspace: w, current: conversation, query: text, history: history, useMemory: useMemory && !webSearch, useRelated: useRelatedHistory && !webSearch, before: originalUser?.date, language: KelvinLanguage.code, byteBudget: contextBytes, permits: permits)
        // Only the model may decide whether account-wide candidates are useful. If it fails,
        // keep working dialogue, not the lexical shortlist as a fallback answer context.
        if !webSearch, !plan.memory.isEmpty || !plan.related.isEmpty {
            var selectedFacts: [MemoryRecord] = []; var selectedExchanges: [RelatedContext] = []
            let originalSafeIDs = Set(GlobalContextSelection.safeHistory(inheritedHistory + originalHistory).map(\.id))
            let rankingPlan = ContextPlan(prompt: "", memory: plan.memory, history: plan.history.filter { originalSafeIDs.contains($0.id) }, related: plan.related)
            if let ranking = try? MemoryIntelligence.rankRequest(query: text, plan: rankingPlan, byteBudget: min(24_576, contextBytes)), permits(ranking.prompt) {
                do {
                    let answer = try await directReply(ranking.prompt, model: model, workspace: w, requestID: UUID())
                    (selectedFacts, selectedExchanges) = try MemoryIntelligence.ranked(answer, request: ranking)
                } catch { try Task.checkCancellation() }
            }
            plan = try InfiniteContext.plan(input: text, history: history, memory: selectedFacts, related: selectedExchanges, language: KelvinLanguage.code, byteBudget: contextBytes, permits: permits)
        }
        let selected = plan.memory
        let included = plan.history
        let prompt = plan.prompt
        try TrustEngine.rejectSecrets([prompt], protectedValues: secrets)
        try Task.checkCancellation()
        let capture = PassResponseCapture()
        onEvent?(.thinking)
        let answer = try await directReply(prompt, model: model, workspace: w, requestID: UUID(), webSearch: webSearch, onEvent: { event in
            capture.receive(event)
            if case .text(let partial) = event, (try? TrustEngine.rejectSecrets([partial], protectedValues: secrets)) == nil { return }
            onEvent?(event)
        })
        let info = capture.snapshot()
        if webSearch && !info.searched && info.citations.isEmpty { throw KelvinError.invalidResponse }
        var result = Message(role: .assistant, text: answer)
        if let actual = info.model, actual.range(of: "^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$", options: .regularExpression) != nil, (try? TrustEngine.rejectSecrets([actual], protectedValues: secrets)) != nil { result.responseModel = actual }
        var sources = info.citations.compactMap { citation -> AnswerSource? in
            guard citation.title.utf8.count <= 1000, (try? TrustEngine.rejectSecrets([citation.title, citation.url], protectedValues: secrets)) != nil else { return nil }
            return AnswerSource(kind: "web", title: citation.title, url: citation.url)
        }
        // Context supplied to the model, not a claim that it cited every record.
        sources += selected.prefix(20).map { AnswerSource(kind: "memory", title: $0.category.rawValue, recordID: $0.id) }
        let includedIDs = Set(included.map(\.id))
        if let parent = conversation, originalHistory.contains(where: { includedIDs.contains($0.id) }) { sources.append(AnswerSource(kind: "chat", title: "Conversation context", recordID: parent)) }
        for segment in inheritedSegments where segment.messages.contains(where: { includedIDs.contains($0.id) }) { sources.append(AnswerSource(kind: "chat", title: "Conversation context", recordID: segment.conversationID)) }
        var relatedIDs = Set<UUID>()
        sources += plan.related.compactMap { group in relatedIDs.insert(group.conversationID).inserted ? AnswerSource(kind: "chat", title: "Conversation context", recordID: group.conversationID) : nil }
        result.answerSources = sources.isEmpty ? nil : Array(sources.prefix(64))
        try Task.checkCancellation(); guard workspace == w else { throw KelvinError.wrongWorkspace }
        if let originalUser {
            guard let id = conversation else { throw KelvinError.missingRecord }
            result.replyToID = originalUser.id; result.alternativeOfID = retryOf
            try await store.appendAlternative(result, conversation: id, workspace: w)
            do { try await refresh(w) } catch {
                status = "Conversation saved; refresh unavailable"
                scheduleCloudSync()
            }
        } else {
            let user = Message(role: .user, text: text); result.replyToID = user.id
            try await persistVaultExchange(user, result, workspace: w, privateChat: false)
            onSaved?()
            // A saved answer remains valid even if optional extraction fails. Never learn from assistant output.
            if !webSearch, useMemory, KelvinPreferences.read().suggestMemory == true, let chat = self.conversation {
                do {
                    try Task.checkCancellation()
                    let safeIDs = Set(GlobalContextSelection.safeHistory(inheritedHistory + originalHistory).map(\.id))
                    let extractionPlan = ContextPlan(prompt: "", memory: plan.memory, history: plan.history.filter { safeIDs.contains($0.id) }, related: plan.related)
                    if let extraction = try MemoryIntelligence.extractionRequest(user: user, plan: extractionPlan), permits(extraction.prompt) {
                        let reply = try await directReply(extraction.prompt, model: model, workspace: w, requestID: UUID())
                        let proposals = try MemoryIntelligence.proposals(reply, request: extraction, user: user, conversation: chat, workspace: w, permits: permits)
                        try Task.checkCancellation()
                        guard workspace == w, !sessionExpired else { return }
                        try await store.addMemorySuggestions(proposals, workspace: w)
                        if !proposals.isEmpty { try await refresh(w) }
                    }
                } catch { /* An optional memory operation must not invalidate a committed answer. */ }
            }
        }
    }
    // One lease owns inference AND the encrypted transcript commit. A sync
    // commit, navigation or account operation cannot enter between them.
    // Provider-only planning. Storage IDs never leave the device. The model receives
    // user-approved descriptions, never secret field values, bytes, usernames or OCR.
    private struct OnlineCandidates: Sendable {
        var topics: [PassTopic]
        var records: [PassOnlineReference]
        var recent: [PassOnlineContract.Turn]
        var relevant: [PassOnlineContract.Turn]
        var facts: [String]
        var browseKey: KelvinVaultBrowseKey? = nil
    }
    private func onlineCandidates(text: String, workspace w: UUID, secrets: [String], allowContext: Bool, since: Date?, epoch: UUID) async throws -> OnlineCandidates {
        guard allowContext, let since else { return .init(topics: [], records: [], recent: [], relevant: [], facts: []) }
        guard let store else { throw KelvinError.denied }
        try checkTransfer(epoch)
        let snapshot = try await store.unifiedPass(w)
        let browse = try await loadVaultBrowseSnapshot(workspace: w)
        let records = try await store.records(w)
        try checkTransfer(epoch)
        let result = try await KelvinBackground.run {
            try Self.rankCandidates(text, secrets: secrets, snapshot: snapshot, browse: browse, records: records, since: since)
        }
        try checkTransfer(epoch)
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        return result
    }

    // Run privacy filtering, language tokenization and ranking away from the UI.
    // Never persist a second copy of history, secret values or the composed prompt.
    nonisolated private static func rankCandidates(_ text: String, secrets: [String],
        snapshot: PassUnifiedSnapshot, browse: KelvinVaultBrowseSnapshot, records: [MemoryRecord], since: Date) throws -> OnlineCandidates {
        func safe(_ text: String, limit: Int = 700) -> Bool {
            PassCloudPrivacy.permits(text, secrets: secrets, maxBytes: limit) &&
            (try? TrustEngine.rejectSecrets([text], protectedValues: secrets)) != nil
        }
        let terms = GlobalContextSelection.terms(text)
        func score(_ value: String) -> Int { GlobalContextSelection.score(value, terms: terms) }
        let turns = try GlobalContextSelection.safeHistory(snapshot.messages).filter { message in
            try Task.checkCancellation()
            return message.date >= since && message.passContextApproved == true && safe(message.text, limit: 3000)
        }
        // A receipt may share its topic with other turns. Only authorize the
        // exact title attached to a currently approved assistant response.
        var approvedTitles: [UUID: String] = [:]
        for turn in turns where turn.role == .assistant {
            if let id = turn.passTopicID, let title = turn.passTopicTitle { approvedTitles[id] = title }
        }
        let scoredTopics: [(PassTopic, Int)] = try snapshot.topics.compactMap { topic -> (PassTopic, Int)? in
            try Task.checkCancellation()
            guard approvedTitles[topic.id] == topic.title, safe(topic.title, limit: 320) else { return nil }
            return (topic, score(topic.title))
        }
        let rankedTopics = scoredTopics.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.lastActivity > rhs.0.lastActivity
        }
        let topics = rankedTopics.prefix(22).map { $0.0 }
        var recentIDs: [UUID: Date] = [:]
        var receiptIDs = Set<UUID>()
        for message in snapshot.messages {
            try Task.checkCancellation()
            let ids = (message.vaultDocumentIDs ?? []) + (message.vaultCardIDs ?? [])
            // Legacy saves predate the persistent opt-out on the item itself.
            if message.passOperation == .savedCard || message.passOperation == .savedDocuments {
                receiptIDs.formUnion(ids)
            } else if message.date >= since {
                for id in ids { recentIDs[id] = message.date }
            }
        }
        var refs: [PassOnlineReference] = []
        for item in browse.items {
            try Task.checkCancellation()
            guard item.excludesOnlineContext != true, !receiptIDs.contains(item.id) else { continue }
            // Field values, labels, usernames, storage keys and IDs are not encoded.
            let description = ([item.title, item.serviceName ?? "", item.projectName ?? "", item.purpose ?? ""].filter { safe($0, limit: 400) }).joined(separator: " · ")
            if !description.isEmpty, safe(description) { refs.append(.init(id: item.id, kind: .card, description: item.kind.rawValue + ": " + description, date: recentIDs[item.id] ?? item.lastRevealedAt ?? .distantPast)) }
        }
        for item in browse.documents {
            try Task.checkCancellation()
            guard item.excludesOnlineContext != true, !receiptIDs.contains(item.id) else { continue }
            // A filename is metadata, never a user-authored chat description.
            let label = ([item.cardTitle, item.caption].compactMap { $0 }
                .filter { $0 != item.title && safe($0, limit: 400) }).joined(separator: " · ")
            if !label.isEmpty, safe(label) { refs.append(.init(id: item.id, kind: .document, description: item.resolvedCategory.rawValue + ": " + label, date: recentIDs[item.id] ?? item.createdAt)) }
        }
        let latest = Array(refs.filter { recentIDs[$0.id] != nil }.sorted { $0.date > $1.date }.prefix(4))
        let latestIDs = Set(latest.map(\.id))
        let scoredRecords: [(PassOnlineReference, Int)] = refs.filter { !latestIDs.contains($0.id) }.map { ($0, score($0.description)) }
        let rankedRecords = scoredRecords.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.date > rhs.0.date
        }
        refs = latest + rankedRecords.prefix(20 - latest.count).map { $0.0 }
        // The latest linked item is prioritized for pronouns such as “show it”.
        func turn(_ m: Message) -> PassOnlineContract.Turn { .init(role: m.role.rawValue, text: m.text) }
        let recent = Array(turns.suffix(12))
        let recentSet = Set(recent.map(\.id))
        let scoredTurns: [(Message, Int)] = try turns.compactMap { message -> (Message, Int)? in
            try Task.checkCancellation()
            guard !recentSet.contains(message.id) else { return nil }
            let rank = score(message.text)
            return rank > 0 ? (message, rank) : nil
        }
        let rankedTurns = scoredTurns.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.date > rhs.0.date
        }
        let related = rankedTurns.prefix(10).map { $0.0 }.sorted { $0.date < $1.date }
        // Explicit memories are committed on the same encrypted assistant row.
        // Also honor manually approved existing memory entries; never share private notes.
        let historical = snapshot.messages.compactMap { m -> (String, Date)? in
            guard m.role == .assistant, m.date >= since, m.passOperation == nil,
                  let fact = m.passRememberedFact, safe(fact, limit: 2000) else { return nil }
            return (fact, m.date)
        }
        let existing = records.filter { $0.isCurrent && $0.confirmed && $0.shareWithModels && safe($0.text, limit: 2000) }.map { ($0.text, $0.updatedAt) }
        var seen = Set<String>()
        let scoredFacts: [(String, Date, Int)] = (historical + existing).map { ($0.0, $0.1, score($0.0)) }
        let rankedFacts = scoredFacts.sorted { lhs, rhs in
            if lhs.2 != rhs.2 { return lhs.2 > rhs.2 }
            return lhs.1 > rhs.1
        }
        let facts = rankedFacts.filter { seen.insert($0.0).inserted }.prefix(16).map { $0.0 }
        try Task.checkCancellation()
        return .init(topics: topics, records: refs, recent: recent.map(turn), relevant: related.map(turn), facts: facts, browseKey: browse.key)
    }
    private func localConversationDate() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
    private func onlinePlan(text: String, model: String, workspace w: UUID, secrets: [String], mode: String, allowContext: Bool, since: Date?, epoch: UUID) async throws -> (PassOnlinePlan, PassOnlineTopic, [PassOnlineReference], OnlineCandidates) {
        let budget = InfiniteContextBudget.bytes(verifiedContextTokens: PassSIWCAccount.shared.contextTokens(for: model))
        let initial = try await onlineCandidates(text: text, workspace: w, secrets: secrets, allowContext: allowContext, since: since, epoch: epoch)
        let date = localConversationDate()
        let (c, prompt) = try await KelvinBackground.run {
            let limit = initial.relevant.count + max(0, initial.recent.count - 2)
                + max(0, initial.records.count - 1) + initial.facts.count + initial.topics.count
            return try KelvinPromptFit.fit(limit: limit) { drop in
                var c = initial
                var left = drop
                KelvinPromptFit.trim(&c.relevant, by: &left)
                KelvinPromptFit.trim(&c.recent, by: &left, keeping: 2, fromFront: true)
                KelvinPromptFit.trim(&c.records, by: &left, keeping: 1)
                KelvinPromptFit.trim(&c.facts, by: &left)
                KelvinPromptFit.trim(&c.topics, by: &left)
                // Resolve model indices against exactly the arrays that were encoded.
                let input = PassOnlineContract.Input(request: text, localDate: date, topics: c.topics.map(\.title),
                    availableRecords: c.records.map(\.description), recent: c.recent, relevant: c.relevant,
                    rememberedFacts: c.facts, mode: mode)
                return (c, try PassOnlineContract.prompt(input, planning: true, budget: budget))
            }
        }
        try checkTransfer(epoch)
        try checkPassConsent(since)
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        try TrustEngine.rejectSecrets([prompt], protectedValues: secrets)
        if let key = c.browseKey, key != vaultBrowseKey(workspace: w) { throw KelvinError.denied }
        let raw = try await directReply(prompt, model: model, workspace: w, requestID: UUID(), passEpoch: epoch, approvedHistorySince: since)
        try TrustEngine.rejectSecrets([raw], protectedValues: secrets)
        let plan = try PassOnlineContract.selected(raw, topicCount: c.topics.count, recordCount: c.records.count)
        let topic = try PassOnlineContract.topic(plan, topics: c.topics, newID: UUID())
        guard PassCloudPrivacy.permits(topic.title, secrets: secrets, maxBytes: 320),
              topic.recordTitle.map({ PassCloudPrivacy.permits($0, secrets: secrets, maxBytes: 320) }) ?? true else { throw KelvinError.denied }
        if let fact = plan.rememberedFact {
            guard mode == "chat", PassCloudPrivacy.permits(fact, secrets: secrets, maxBytes: 2000) else { throw KelvinError.denied }
        }
        return (plan, topic, plan.recordIndices.map { c.records[$0] }, c)
    }
    func inferPassAttachmentTopic(_ description: String, model: String, workspace w: UUID, stagedValues: [String] = [], allowContext: Bool, approvedHistorySince: Date? = nil) async throws -> PassOnlineTopic {
        guard !busy, workspace == w, let lease = beginOperation(.intelligence) else { throw KelvinError.busy }
        defer { endOperation(lease) }
        let epoch = vaultAuthorizationEpoch
        try checkTransfer(epoch)
        let secrets = try await vault.protectedValues() + stagedValues
        guard PassCloudPrivacy.permits(description, secrets: secrets) else { throw KelvinError.denied }
        let (_, topic, _, _) = try await onlinePlan(text: description, model: model, workspace: w, secrets: secrets, mode: "attachment", allowContext: allowContext, since: allowContext ? approvedHistorySince : nil, epoch: epoch)
        try checkTransfer(epoch); guard workspace == w else { throw KelvinError.denied }
        return topic
    }
    func vaultChatReply(_ text: String, model: String, workspace w: UUID, requestID: UUID, onEvent: (@Sendable (PassResponseEvent) -> Void)? = nil, quickPermit: KelvinQuickPermit? = nil, approvedHistorySince: Date? = nil) async throws -> String {
        guard !busy, workspace == w else { throw KelvinError.denied }
        guard let operation = beginOperation(.intelligence) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let epoch = vaultAuthorizationEpoch
        if let quickPermit { try quickPermit.check(self) } else { try checkTransfer(epoch) }
        let reader = quickPermit == nil && onEvent != nil
        if reader { replyReadEpoch = epoch }
        defer { if reader { replyReadEpoch = nil } }
        let secrets = try await vault.protectedValues()
        guard PassCloudPrivacy.permits(text, secrets: secrets) else { throw KelvinError.denied }
        guard let store else { throw KelvinError.denied }
        if let existing = try await store.committedPassAnswer(requestID: requestID, text: text, workspace: w) {
            if let quickPermit { try quickPermit.check(self) } else { try checkTransfer(epoch) }
            guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
            try TrustEngine.rejectSecrets([existing], protectedValues: secrets)
            if quickPermit == nil && passIndex.messagesByID[requestID] == nil {
                do { try await refreshPassHistory(store, workspace: w) }
                catch { cloudSelectionNeedsReload = true }
                try checkTransfer(epoch)
                guard workspace == w else { throw KelvinError.denied }
            }
            return existing
        }
        var prompt = text
        var topic: PassOnlineTopic?
        var fact: String?
        var selected: [PassOnlineReference] = []
        if approvedHistorySince != nil && quickPermit == nil {
            onEvent?(.thinking)
            let (plan, assignment, references, candidates) = try await onlinePlan(text: text, model: model, workspace: w, secrets: secrets, mode: "chat", allowContext: true, since: approvedHistorySince, epoch: epoch)
            topic = assignment; fact = PassOnlineContract.allowsExplicitMemory(text) ? plan.rememberedFact : nil; selected = references
            // Check the selected IDs against current authorized summaries before
            // grounding the answer. Provider output grants no access itself.
            try checkTransfer(epoch)
            try checkPassConsent(approvedHistorySince)
            guard workspace == w, candidates.browseKey == vaultBrowseKey(workspace: w) else { throw KelvinError.denied }
            if !selected.isEmpty {
                let live = try await loadVaultBrowseSnapshot(workspace: w, force: true)
                guard candidates.browseKey == live.key else { throw KelvinError.denied }
                selected = selected.filter { reference in
                    reference.kind == .card ? live.itemsByID[reference.id] != nil : live.documentsByID[reference.id] != nil
                }
            }
            let budget = InfiniteContextBudget.bytes(verifiedContextTokens: PassSIWCAccount.shared.contextTokens(for: model))
            let descriptions = selected.map(\.description)
            let remembered = fact
            let date = localConversationDate()
            prompt = try await KelvinBackground.run {
                let limit = candidates.relevant.count + candidates.recent.count + candidates.facts.count
                return try KelvinPromptFit.fit(limit: limit) { drop in
                    var left = drop
                    var recent = candidates.recent, related = candidates.relevant, facts = candidates.facts
                    KelvinPromptFit.trim(&related, by: &left)
                    KelvinPromptFit.trim(&recent, by: &left, fromFront: true)
                    KelvinPromptFit.trim(&facts, by: &left)
                    if let remembered { facts.insert(remembered, at: 0) }
                    let input = PassOnlineContract.Input(request: text, localDate: date, topics: [],
                        availableRecords: descriptions, recent: recent, relevant: related, rememberedFacts: facts,
                        mode: remembered == nil ? "chat" : "remember")
                    return try PassOnlineContract.prompt(input, planning: false, budget: budget)
                }
            }
            try checkTransfer(epoch)
            try checkPassConsent(approvedHistorySince)
            guard workspace == w, candidates.browseKey == vaultBrowseKey(workspace: w) else { throw KelvinError.denied }
        }
        try TrustEngine.rejectSecrets([prompt], protectedValues: secrets)
        if let quickPermit { try quickPermit.check(self) } else { try checkTransfer(epoch) }
        guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        let capture = PassResponseCapture()
        let answer = try await directReply(prompt, model: model, workspace: w, requestID: requestID, onEvent: { event in
            capture.receive(event)
            if case .text(let partial) = event, (try? TrustEngine.rejectSecrets([partial], protectedValues: secrets)) == nil { return }
            onEvent?(event)
        }, quickPermit: quickPermit, passEpoch: epoch, approvedHistorySince: quickPermit == nil ? approvedHistorySince : nil)
        try Task.checkCancellation()
        if let quickPermit { try quickPermit.check(self) } else { try checkTransfer(epoch) }
        guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        // The final committed view consumes this exact cached AST rather than
        // flashing raw Markdown when the streaming row disappears.
        try TrustEngine.rejectSecrets([answer], protectedValues: secrets)
        if onEvent != nil && quickPermit == nil {
            await KelvinMarkdownCache.shared.warm([answer])
            try Task.checkCancellation(); try checkTransfer(epoch)
            guard workspace == w else { throw KelvinError.denied }
        }
        try await appendPrivateChat(text, answer: answer, workspace: w, info: capture.snapshot(),
            requestID: requestID, epoch: epoch, quickPermit: quickPermit,
            contextApproved: approvedHistorySince != nil && quickPermit == nil,
            approvedHistorySince: quickPermit == nil ? approvedHistorySince : nil,
            topic: topic, rememberedFact: fact, references: selected)
        return answer
    }
    func checkPassConsent(_ since: Date?) throws {
        guard let since else { return }
        let key = "kelvin.pass.directConsent.v2." + session.account.id
        let current = UserDefaults.standard.double(forKey: key)
        guard current > 0, abs(current - since.timeIntervalSince1970) < 0.000001 else { throw KelvinError.denied }
    }
    func directReply(_ text: String, model: String, workspace w: UUID, requestID: UUID, webSearch: Bool = false, onEvent: (@Sendable (PassResponseEvent) -> Void)? = nil, quickPermit: KelvinQuickPermit? = nil, passEpoch: UUID? = nil, approvedHistorySince: Date? = nil) async throws -> String {
        let metadataKey = approvedHistorySince == nil ? nil : vaultBrowseKey(workspace: w)
        @MainActor func checkScope() throws {
            try Task.checkCancellation()
            guard workspace == w, !passOfflineMode else { throw KelvinError.denied }
            if let quickPermit { try quickPermit.check(self) }
            else if let passEpoch { try checkTransfer(passEpoch) }
            else { try requireInteractiveSession() }
            try checkPassConsent(approvedHistorySince)
        }
        guard workspace == w, PassChatGPTStatus.validModel(model), text.utf8.count <= InfiniteContextBudget.transportBytes else { throw KelvinError.denied }
        try checkScope()
        try TrustEngine.rejectSecrets([text], protectedValues: try await vault.protectedValues())
        try checkScope()
        let account = PassSIWCAccount.shared
        do {
            // Do not perform a hidden, billable probe or repeat OAuth from a chat send.
            guard account.status().confirmedModel == model else {
                throw account.recoveryFailure ?? PassChatGPTError(code: "MODEL_UNAVAILABLE")
            }
            let latestSecrets = try await vault.protectedValues()
            try TrustEngine.rejectSecrets([text], protectedValues: latestSecrets)
            try checkScope()
            let result = try await account.ask(model: model, prompt: text, operation: requestID, webSearch: webSearch, onEvent: onEvent, quickPermit: quickPermit, authorizePrompt: {
                try checkScope()
                if let metadataKey {
                    let current = self.vaultBrowseKey(workspace: w)
                    guard metadataKey.itemsRevision == current.itemsRevision,
                          metadataKey.documentsRevision == current.documentsRevision else { throw KelvinError.denied }
                }
            })
            try Task.checkCancellation(); guard workspace == w, result.operation == requestID.uuidString.lowercased(), result.confirmedModel == model, let reply = result.reply, !reply.isEmpty else { throw KelvinError.invalidResponse }
            try TrustEngine.rejectSecrets([reply], protectedValues: try await vault.protectedValues())
            try checkScope()
            return reply
        } catch let error as PassChatGPTError { throw KelvinDirectSIWCFailure(error: error) }
    }
    // Legacy ordinary-chat history is filtered without ever resolving Vault records.
    private func projectedVaultDialogue(_ history: [Message], secrets: [String], workspace w: UUID) -> [Message] {
        guard workspace == w else { return [] }
        return VaultDialogueContext.project(history, receipt: { _ in nil }, permits: { PassCloudPrivacy.permits($0, secrets: secrets, maxBytes: InfiniteContextBudget.defaultBytes) })
    }
}

// Only whole array elements are removed in a fixed order. Each removal shrinks
// the encoded JSON, so the first fitting subset is exactly the linear policy's.
enum KelvinPromptFit {
    static func fit<T>(limit: Int, render: (Int) throws -> T) throws -> T {
        try Task.checkCancellation()
        do { return try render(0) }
        catch KelvinError.budgetExceeded { }
        var lower = 1, upper = limit
        var best: T?
        while lower <= upper {
            try Task.checkCancellation()
            let mid = lower + (upper - lower) / 2
            do {
                best = try render(mid)
                upper = mid - 1
            } catch KelvinError.budgetExceeded {
                lower = mid + 1
            }
        }
        guard let best else { throw KelvinError.budgetExceeded }
        return best
    }

    static func trim<T>(_ values: inout [T], by left: inout Int, keeping minimum: Int = 0, fromFront: Bool = false) {
        let count = min(left, max(0, values.count - minimum))
        guard count > 0 else { return }
        if fromFront { values.removeFirst(count) } else { values.removeLast(count) }
        left -= count
    }
}
