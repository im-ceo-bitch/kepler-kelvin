import SwiftUI
import Observation
import UIKit
import Combine
import KelvinPassKit

// Transcript rows often reference the same card. Keep only display metadata
// for this authorized revision. A value never grants permission to copy or reveal.
@MainActor final class KelvinVaultSummaryLoad {
    struct Scope: Equatable, Sendable {
        let workspace: UUID
        let epoch: UUID
        let itemsRevision: Int
        let snapshotRevision: UUID?
    }
    private var scope: Scope?
    private var generation = UUID()
    private var tasks = [UUID: Task<VaultItemSummary, Error>]()
    private var summaries = [UUID: VaultItemSummary]()
    private var order = [UUID]()

    func reset() {
        generation = UUID()
        scope = nil
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        summaries.removeAll()
        order.removeAll()
    }

    func resolve(_ id: UUID, scope target: Scope,
                 read: @escaping @MainActor (VaultItemSummary?) async throws -> VaultItemSummary) async throws -> VaultItemSummary {
        try Task.checkCancellation()
        if scope != target { reset(); scope = target }
        let request = generation
        let task: Task<VaultItemSummary, Error>
        if let pending = tasks[id] {
            task = pending
        } else {
            let cached = summaries[id]
            task = Task { @MainActor [weak self] in
                defer {
                    if self?.generation == request { self?.tasks[id] = nil }
                }
                try Task.checkCancellation()
                let item = try await read(cached)
                try Task.checkCancellation()
                guard let self, generation == request else { throw CancellationError() }
                guard item.id == id, item.workspaceID == target.workspace,
                      Set(item.fields.map(\.id)).count == item.fields.count else { throw KelvinError.denied }
                // An active browse snapshot already provides a complete index.
                if target.snapshotRevision == nil {
                    if summaries[id] != nil { order.removeAll { $0 == id } }
                    order.append(id)
                    summaries[id] = item
                    if order.count > 64 { summaries.removeValue(forKey: order.removeFirst()) }
                }
                return item
            }
            tasks[id] = task
        }
        // A disappearing row cannot cancel the read needed by another row.
        let summary = try await task.value
        try Task.checkCancellation()
        guard generation == request else { throw CancellationError() }
        return summary
    }
}

// A vault may contain imported or synced documents. Their timestamps do
// not imply this person has opened them. Keep only successful local accesses
// for this unlock, and never write search, names or history to preferences.
@MainActor @Observable final class KelvinVaultRecency {
    private var epoch: UUID?
    private var history: [UUID: [UUID]] = [:]

    func record(_ id: UUID, workspace: UUID, epoch: UUID) {
        if self.epoch != epoch { reset(); self.epoch = epoch }
        var ids = history[workspace] ?? []
        guard ids.first != id else { return }
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
        if ids.count > 50 { ids.removeLast() }
        history[workspace] = ids
    }

    func recent(in key: KelvinVaultBrowseKey, available: Set<UUID>) -> [UUID] {
        guard key.epoch == epoch else { return [] }
        return history[key.workspace]?.filter { available.contains($0) } ?? []
    }

    func forget(_ ids: Set<UUID>, workspace: UUID, epoch: UUID) {
        guard self.epoch == epoch else { return }
        history[workspace]?.removeAll { ids.contains($0) }
    }

    func reset() { history.removeAll(); epoch = nil }
}

// The browse cache is scoped to one AppState/account and one authorization epoch.
// Revision changes invalidate in-flight reads; ordinary tab changes do not.
struct KelvinVaultBrowseSnapshot: Sendable {
    let key: KelvinVaultBrowseKey
    let revision = UUID()
    let items: [VaultItemSummary]
    let itemsByID: [UUID: VaultItemSummary]
    // Build only on the first search, on the caller's background worker.
    // A cancelled build must never publish a partial index. All copies of this
    // immutable snapshot share the same lock and completed table.
    private final class SearchWords: @unchecked Sendable {
        private let lock = NSLock()
        private var words: [UUID: Set<String>]?

        func discardIfIdle() {
            // Do not stall the main thread on an ongoing build. Existing readers
            // keep their own value until their current query completes.
            guard lock.try() else { return }
            let previous = words
            words = nil
            lock.unlock()
            guard let previous else { return }
            Task.detached(priority: .utility) { withExtendedLifetime(previous) {} }
        }

        func load(_ snapshot: KelvinVaultBrowseSnapshot) throws -> [UUID: Set<String>] {
            try Task.checkCancellation()
            lock.lock()
            defer { lock.unlock() }
            try Task.checkCancellation()
            if let words { return words }
            var table = [UUID: Set<String>]()
            table.reserveCapacity(snapshot.ids.count)
            for item in snapshot.items {
                try Task.checkCancellation()
                let fields = [item.title, item.username, item.serviceName ?? "", item.projectName ?? "",
                              item.purpose ?? "", KelvinVaultBrowseSnapshot.kindLabel(item.kind)] + item.fields.map(\.label)
                table[item.id] = Set(LocalVaultIntelligence.words(fields.joined(separator: " ")))
            }
            for file in snapshot.documents {
                try Task.checkCancellation()
                let fields = [file.title, file.cardTitle ?? "", file.caption ?? "", file.resolvedCategory.rawValue]
                table[file.id] = Set(LocalVaultIntelligence.words(fields.joined(separator: " ")))
            }
            try Task.checkCancellation()
            words = table
            return table
        }
    }
    private let searchWords = SearchWords()
    func wordsByID() throws -> [UUID: Set<String>] { try searchWords.load(self) }
    func discardSearchWords() { searchWords.discardIfIdle() }
    let documents: [VaultDocumentSummary]
    let documentsByID: [UUID: VaultDocumentSummary]
    let ids: Set<UUID>
    let itemCounts: [VaultItem.Kind: Int]
    let fileCounts: [KelvinFileIdentity.Kind: Int]
    let fileIdentities: [UUID: KelvinFileIdentity]
    let passDocumentIDs: Set<UUID>

    static func kindLabel(_ kind: VaultItem.Kind) -> String {
        switch kind {
        case .password: return "Passwords"
        case .secureNote: return "Secure notes"
        case .apiKey: return "API keys"
        }
    }

    // Built on the existing background loader. Counters, names of file formats
    // and identifiers share the lifetime of the authorized browse snapshot.
    init(key: KelvinVaultBrowseKey, items: [VaultItemSummary], documents: [VaultDocumentSummary],
         isPass: (VaultDocumentSummary) -> Bool = { _ in false }) throws {
        self.key = key
        self.items = items
        self.documents = documents
        var all = Set<UUID>()
        all.reserveCapacity(items.count + documents.count)
        var records = [UUID: VaultItemSummary]()
        records.reserveCapacity(items.count)
        var counts = [VaultItem.Kind: Int]()
        for item in items {
            try Task.checkCancellation()
            guard item.workspaceID == key.workspace, all.insert(item.id).inserted else { throw KelvinError.invalidInput }
            records[item.id] = item
            counts[item.kind, default: 0] += 1
        }
        var passes = Set<UUID>()
        var formats = [UUID: KelvinFileIdentity]()
        var lookup = [UUID: VaultDocumentSummary]()
        var types = [KelvinFileIdentity.Kind: Int]()
        formats.reserveCapacity(documents.count)
        lookup.reserveCapacity(documents.count)
        for file in documents {
            try Task.checkCancellation()
            guard all.insert(file.id).inserted else { throw KelvinError.invalidInput }
            if isPass(file) { passes.insert(file.id) }
            lookup[file.id] = file
            let identity = KelvinFileIdentity(name: file.title, mediaType: file.mediaType)
            formats[file.id] = identity
            types[identity.kind, default: 0] += 1
        }
        ids = all
        itemsByID = records
        itemCounts = counts
        fileCounts = types
        passDocumentIDs = passes
        fileIdentities = formats
        documentsByID = lookup
    }
}

struct KelvinVaultBrowseFlight {
    let key: KelvinVaultBrowseKey
    let id: UUID
    let task: Task<KelvinVaultBrowseSnapshot, Error>
}

// Main-actor isolation is inherited from AppState.
extension AppState {
    func vaultRoute(_ query: String, model: String, privateChat: Bool = false) async throws -> VaultChatRoute {
        guard !busy, workspace != nil else { throw KelvinError.busy }
        return VaultChatRoute(action: LocalVaultIntelligence.route(query))
    }

    func persistVaultExchange(_ user: Message, _ assistant: Message, workspace w: UUID, privateChat: Bool, preferredTitle: String? = nil, quickPermit: KelvinQuickPermit? = nil) async throws {
        try requireVaultSession()
        guard workspace == w, let store else { throw KelvinError.wrongWorkspace }
        let epoch = vaultAuthorizationEpoch
        let hadPendingRepair = cloudSelectionNeedsReload
        var linked = assistant; linked.replyToID = user.id
        if privateChat, linked.passTopicID == nil {
            // Explicit UI/Quick Access writes can still persist when no provider is
            // available. They are receipts, not an offline AI answer.
            let title = preferredTitle ?? "Private entries"
            let bounded = String(title.prefix(72))
            let known = passConversations.first { $0.title.compare(bounded, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            linked.passTopicID = known?.id ?? user.id
            linked.passTopicTitle = known?.title ?? bounded
        }
        if let quickPermit { try quickPermit.check(self) }
        else if privateChat { try checkTransfer(epoch) }
        let id = try await store.appendVaultExchange(user: user, assistant: linked, conversation: privateChat ? nil : conversation, workspace: w, privateChat: privateChat, separatePrivateThread: false, preferredTitle: preferredTitle)
        // The write has committed. Never report an operation failure/retry a write
        // because a later presentation read was cancelled or failed.
        cloudSelectionNeedsReload = true
        if !privateChat { scheduleCloudSync() }
        guard !retired, !sessionExpired, UIApplication.shared.isProtectedDataAvailable,
              KelvinSessionStore.read() == session, workspace == w, epoch == vaultAuthorizationEpoch else { return }
        if privateChat { passConversation = id } else { conversation = id }
        do {
            if privateChat { try await refreshPassHistory(store, workspace: w) } else { try await refresh(w) }
            cloudSelectionNeedsReload = hadPendingRepair
        } catch {
            // No unguarded transcript read or synthetic append after lock/cancellation.
            // The owned local-only selection repair reads authoritative persisted state.
            if !Task.isCancelled, !retired, !sessionExpired, epoch == vaultAuthorizationEpoch {
                status = "Conversation saved; refresh unavailable"
            }
        }
    }
    func saveVaultCard(workspace w: UUID, metadata: VaultCardMetadata, fields: [VaultSecretField], description: String, privateChat: Bool = false, quickPermit: KelvinQuickPermit? = nil, requestID: UUID = UUID(), topic: PassOnlineTopic? = nil) async throws -> VaultItemSummary {
        guard privateChat || (!chatReadOnly && !reachedChatLimit) else { throw KelvinError.conversationLimit }
        guard !busy, workspace == w else { throw KelvinError.busy }
        guard let operation = beginOperation(.vault) else { throw KelvinError.busy }; defer { endOperation(operation) }
        guard let kind = metadata.kind.flatMap(VaultItem.Kind.init(rawValue:)) else { throw KelvinError.invalidResponse }
        var item = try VaultItem(workspace: w, title: metadata.title, service: metadata.service, project: metadata.project, fields: fields, classifiedKind: kind)
        item.purpose = metadata.purpose
        item.excludesOnlineContext = true
        let epoch = vaultAuthorizationEpoch
        let known = try await vault.protectedValues() + item.protectedValues
        let message = description.isEmpty ? KelvinLanguage.text("Protected attachment") : description
        let reply = KelvinLanguage.format("Saved in Vault: %@.", metadata.title)
        try TrustEngine.rejectSecrets([metadata.title, metadata.service, metadata.project, metadata.purpose ?? "", message, reply] + [topic?.title, topic?.recordTitle].compactMap { $0 } + fields.map(\.label), protectedValues: known)
        _ = try VaultCloudSnapshot(items: [item], deleted: []).validated()
        if let quickPermit { try quickPermit.check(self) } else { try await authorizeVaultAccess() }; try Task.checkCancellation()
        guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        if quickPermit == nil { try checkTransfer(epoch) }
        try vault.addItem(item)
        var receipt = Message(role: .assistant, text: reply, vaultCardIDs: [item.id])
        receipt.passOperation = .savedCard
        receipt.passTopicID = topic?.id; receipt.passTopicTitle = topic?.title
        do { try await persistVaultExchange(Message(id: requestID, role: .user, text: message, protectedAttachmentCount: fields.count), receipt, workspace: w, privateChat: true, preferredTitle: metadata.title, quickPermit: quickPermit) }
        catch { try? vault.discardUncommittedItem(item.id, workspace: w); vaultCloudGeneration += 1; throw error }
        scheduleVaultSync(); return item.summary
    }
    // SwiftUI can observe the scope without touching Keychain during layout.
    func vaultSummaryScope(workspace w: UUID) -> KelvinVaultSummaryLoad.Scope? {
        guard workspace == w, vaultAuthorized, !retired, !sessionExpired,
              UIApplication.shared.isProtectedDataAvailable else { return nil }
        let current = visibleVaultBrowseSnapshot(workspace: w)
        return .init(workspace: w, epoch: vaultAuthorizationEpoch, itemsRevision: vaultCloudGeneration,
                     snapshotRevision: current?.key.itemsRevision == vaultCloudGeneration ? current?.revision : nil)
    }

    func vaultCardSummary(_ id: UUID, workspace w: UUID, forCopy: Bool = false) async throws -> VaultItemSummary {
        try Task.checkCancellation()
        guard let scope = vaultSummaryScope(workspace: w), UIApplication.shared.applicationState == .active else {
            throw KelvinError.denied
        }
        let localVault = vault, expected = session
        let read: @MainActor (VaultItemSummary?) async throws -> VaultItemSummary = { [weak self] cached in
            guard let self, self.vaultSummaryScope(workspace: w) == scope,
                  UIApplication.shared.applicationState == .active else { throw KelvinError.denied }
            var metadata = cached
            if !forCopy, scope.snapshotRevision != nil {
                guard let indexed = self.vaultBrowseSnapshot?.itemsByID[id] else { throw KelvinError.noCredential }
                metadata = indexed
            } else if !forCopy, let flight = self.vaultBrowseFlight, flight.key == self.vaultBrowseKey(workspace: w) {
                // A completed snapshot changes the row's scope and restarts its
                // task. If the unrelated document load fails, still try this card.
                if let snapshot = try? await flight.task.value {
                    guard let indexed = snapshot.itemsByID[id] else { throw KelvinError.noCredential }
                    metadata = indexed
                }
            }
            try Task.checkCancellation()
            guard self.vaultSummaryScope(workspace: w) == scope,
                  UIApplication.shared.applicationState == .active else { throw KelvinError.denied }
            let candidate = metadata
            return try await KelvinBackground.run {
                guard KelvinSessionStore.read() == expected else { throw KelvinError.denied }
                if let candidate { return candidate }
                try Task.checkCancellation()
                let item = try localVault.summary(id, workspace: w)
                guard KelvinSessionStore.read() == expected else { throw KelvinError.denied }
                return item
            }
        }
        let result: VaultItemSummary
        if forCopy {
            // Recheck the actual record, including deletion, for every pasteboard write.
            result = try await read(nil)
        } else {
            result = try await vaultSummaryLoad.resolve(id, scope: scope, read: read)
        }
        try Task.checkCancellation()
        guard vaultSummaryScope(workspace: w) == scope, UIApplication.shared.applicationState == .active,
              result.id == id, result.workspaceID == w else { throw KelvinError.denied }
        return result
    }
    func revealVaultField(_ item: UUID, field: UUID, workspace w: UUID) async throws -> String {
        // The app entry gate authenticates the active session; no repeat prompt for a card.
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        guard workspace == w, vaultAuthorized, UIApplication.shared.applicationState == .active else { throw KelvinError.denied }
        let epoch = vaultAuthorizationEpoch, revision = vaultCloudGeneration, localVault = vault
        let value = try await KelvinBackground.run { try localVault.revealField(item, field: field, workspace: w) }
        try checkTransfer(epoch)
        guard workspace == w, vaultCloudGeneration == revision else { throw KelvinError.denied }
        return value
    }
    func searchVaultCards(_ query: String, workspace w: UUID, model: String?, privateChat: Bool = false, persist: Bool = true) async throws -> [VaultItemSummary] {
        guard !busy, workspace == w else { throw KelvinError.denied }
        guard let operation = beginOperation(.vault) else { throw KelvinError.busy }; defer { endOperation(operation) }
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        let searchKey = vaultBrowseKey(workspace: w)
        let items = try await listVaultItems(workspace: w)
        let result = try await KelvinBackground.run { LocalVaultSearch.cards(items, query: query) }
        try Task.checkCancellation()
        try checkTransfer(searchKey.epoch)
        guard workspace == w, vaultBrowseKey(workspace: w) == searchKey else { throw KelvinError.denied }
        if persist {
            let reply = result.isEmpty ? KelvinLanguage.text("No matching records.") : KelvinLanguage.format("Matching records: %lld. Choose the relevant card.", Int64(result.count))
            let cardIDs: [UUID]? = result.isEmpty ? nil : result.map { $0.id }
            let user = Message(role: .user, text: query)
            let assistant = Message(role: .assistant, text: reply, vaultCardIDs: cardIDs)
            try await persistVaultExchange(user, assistant, workspace: w, privateChat: true)
        }
        return result
    }
    func correctVaultCard(_ query: String, model: String, privateChat: Bool = false) async throws {
        guard !busy, let w = workspace else { throw KelvinError.busy }
        guard let operation = beginOperation(.vault) else { throw KelvinError.busy }; defer { endOperation(operation) }
        // Do not infer a destructive metadata edit from ambiguous language. The explicit
        // Vault editor presents the actual record and requires a Save action.
        try await authorizeVaultAccess()
        try await persistVaultExchange(Message(role: .user, text: query), Message(role: .assistant, text: KelvinLanguage.text("Open the relevant Vault card and choose Edit.")), workspace: w, privateChat: true)
    }
    func editVaultMetadata(_ item: UUID, workspace w: UUID, title: String, service: String, project: String, purpose: String) async throws {
        guard !busy, workspace == w else { throw KelvinError.denied }
        guard let operation = beginOperation(.vault) else { throw KelvinError.busy }; defer { endOperation(operation) }
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        let epoch = vaultAuthorizationEpoch
        try TrustEngine.rejectSecrets([title, service, project, purpose], protectedValues: try await vault.protectedValues())
        try checkTransfer(epoch); guard workspace == w else { throw KelvinError.denied }
        _ = try vault.updateMetadata(item, workspace: w, title: title, service: service, project: project, purpose: purpose)
        scheduleVaultSync()
    }
    func classifyVaultCard(description: String, hint: String, labels: [String], stagedValues: [String], workspace w: UUID, model: String?, privateChat: Bool = false) async throws -> VaultCardMetadata {
        guard !busy, workspace == w, !labels.isEmpty else { throw KelvinError.denied }
        let secrets = try await vault.protectedValues() + stagedValues
        let name = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let service = KelvinDiscussionTitle.service(name) ?? KelvinDiscussionTitle.service(hint)
        var result = VaultCardMetadata()
        result.kind = labels.allSatisfy { $0 == "Password" } ? VaultItem.Kind.password.rawValue : VaultItem.Kind.apiKey.rawValue
        result.fieldLabels = labels
        result.purpose = KelvinLanguage.text("Private entry")
        result.service = service ?? ""
        result.title = (!name.isEmpty && name.utf8.count <= 160 && (try? TrustEngine.rejectSecrets([name], protectedValues: secrets)) != nil) ? name : KelvinLanguage.text("Protected entry")
        if let service {
            let descriptor = KelvinDiscussionTitle.accountDescriptor(name, service: service)
            let label = descriptor.isEmpty ? KelvinLanguage.text(result.kind == VaultItem.Kind.password.rawValue ? "Password" : "Access keys") : descriptor
            let candidate = service + " — " + label
            if (try? TrustEngine.rejectSecrets([candidate], protectedValues: secrets)) != nil { result.title = candidate }
        }
        try VaultAIContract.validate(result, slotCount: labels.count)
        return result
    }

    // Invoked only by the protected composer when ChatGPT is connected and the
    // user deliberately sends a non-empty description. The secret data is used
    // exclusively for local rejection checks and is never serialized.
    func classifyProtectedDescriptionOnline(_ description: String, labels: [String], stagedValues: [String], workspace w: UUID, model: String) async throws -> VaultCardMetadata {
        guard !busy, workspace == w, !passChatAtLimit, (1...12).contains(labels.count), labels.count == stagedValues.count else { throw KelvinError.denied }
        guard let operation = beginOperation(.intelligence) else { throw KelvinError.busy }
        defer { endOperation(operation) }
        try authorizeProtectedDescriptionScope(w)
        let epoch = vaultAuthorizationEpoch
        let secrets = try await vault.protectedValues() + stagedValues
        guard PassCloudPrivacy.permits(description, secrets: secrets) else { throw KelvinError.denied }
        try TrustEngine.rejectSecrets([description], protectedValues: secrets)
        let prompt = try ProtectedDescriptionInference.prompt(description, language: KelvinLanguage.code)
        try TrustEngine.rejectSecrets([prompt], protectedValues: secrets)
        try checkTransfer(epoch)
        let answer = try await directReply(prompt, model: model, workspace: w, requestID: UUID(), passEpoch: epoch)
        try checkTransfer(epoch)
        try authorizeProtectedDescriptionScope(w)
        let result = try ProtectedDescriptionInference.metadata(answer, localLabels: labels)
        try TrustEngine.rejectSecrets([answer, result.title, result.service, result.project, result.purpose ?? ""] + labels, protectedValues: secrets)
        return result
    }

    private func authorizeProtectedDescriptionScope(_ w: UUID) throws {
        try requireInteractiveSession()
        guard workspace == w, vaultAuthorized, !passOfflineMode else { throw KelvinError.denied }
    }

    func appendVaultClarification(_ description: String, question: String, count: Int, stagedValues: [String], workspace w: UUID, privateChat: Bool = false) async throws {
        guard privateChat || (!chatReadOnly && !reachedChatLimit) else { throw KelvinError.conversationLimit }
        guard !busy, workspace == w else { throw KelvinError.busy }; guard let operation = beginOperation(.vault) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let secrets = try await vault.protectedValues() + stagedValues
        let text = description.isEmpty ? KelvinLanguage.text("Protected attachment") : description
        try TrustEngine.rejectSecrets([text, question], protectedValues: secrets)
        try await persistVaultExchange(Message(role: .user, text: text, protectedAttachmentCount: count), Message(role: .assistant, text: question), workspace: w, privateChat: true)
    }
    // Called only by vaultChatReply while its inference/commit lease is held.
    func appendPrivateChat(_ text: String, answer: String, workspace w: UUID, info: PassResponseInfo?, requestID: UUID, epoch: UUID, quickPermit: KelvinQuickPermit?, contextApproved: Bool, approvedHistorySince: Date?, topic: PassOnlineTopic? = nil, rememberedFact: String? = nil, references: [PassOnlineReference] = []) async throws {
        guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        var user = Message(id: requestID, role: .user, text: text); var assistant = Message(role: .assistant, text: answer)
        if contextApproved && references.isEmpty { user.passContextApproved = true; assistant.passContextApproved = true }
        assistant.passTopicID = topic?.id; assistant.passTopicTitle = topic?.title
        assistant.passRememberedFact = rememberedFact
        let cards = references.filter { $0.kind == .card }.map(\.id)
        let docs = references.filter { $0.kind == .document }.map(\.id)
        assistant.vaultCardIDs = cards.isEmpty ? nil : cards
        assistant.vaultDocumentIDs = docs.isEmpty ? nil : docs
        assistant.replyToID = user.id
        let secrets = try await vault.protectedValues()
        if let model = info?.model, model.range(of: "^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$", options: .regularExpression) != nil, (try? TrustEngine.rejectSecrets([model], protectedValues: secrets)) != nil { assistant.responseModel = model }
        let sources = (info?.citations ?? []).compactMap { source -> AnswerSource? in
            guard source.title.utf8.count <= 1000, (try? TrustEngine.rejectSecrets([source.title, source.url], protectedValues: secrets)) != nil else { return nil }
            return AnswerSource(kind: "web", title: source.title, url: source.url)
        }
        assistant.answerSources = sources.isEmpty ? nil : Array(sources.prefix(64))
        try TrustEngine.rejectSecrets([text, answer] + [topic?.title, rememberedFact].compactMap { $0 }, protectedValues: secrets)
        if let quickPermit { try quickPermit.check(self) } else { try checkTransfer(epoch) }
        guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        guard contextApproved == (approvedHistorySince != nil) else { throw KelvinError.denied }
        try checkPassConsent(approvedHistorySince)
        try await persistVaultExchange(user, assistant, workspace: w, privateChat: true, quickPermit: quickPermit)
    }
    func vaultBrowseKey(workspace w: UUID) -> KelvinVaultBrowseKey {
        .init(workspace: w, epoch: vaultAuthorizationEpoch, itemsRevision: vaultCloudGeneration,
              documentsRevision: vaultDocumentGeneration, recencyRevision: vaultRecencyGeneration)
    }
    func cancelVaultBrowseFlight() {
        vaultBrowseFlight?.task.cancel()
        vaultBrowseFlight = nil
    }
    func invalidateVaultBrowseSnapshot() {
        cancelVaultBrowseFlight()
        vaultSummaryLoad.reset()
        if vaultBrowseSnapshot != nil { vaultBrowseSnapshot = nil }
    }
    // This is only a presentation lookup, never an authorization for reading a secret.
    func visibleVaultBrowseSnapshot(workspace w: UUID) -> KelvinVaultBrowseSnapshot? {
        guard workspace == w, vaultAuthorized, !sessionExpired, !retired, UIApplication.shared.isProtectedDataAvailable,
              let snapshot = vaultBrowseSnapshot, snapshot.key.matchesScope(vaultBrowseKey(workspace: w)) else { return nil }
        return snapshot
    }
    func loadVaultBrowseSnapshot(workspace w: UUID, force: Bool = false) async throws -> KelvinVaultBrowseSnapshot {
        try requireInteractiveSession()
        guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
        let key = vaultBrowseKey(workspace: w)
        let task: Task<KelvinVaultBrowseSnapshot, Error>
        if let flight = vaultBrowseFlight, flight.key == key {
            task = flight.task
        } else if !force, let snapshot = vaultBrowseSnapshot, snapshot.key == key {
            return snapshot
        } else {
            cancelVaultBrowseFlight()
            let id = UUID(), localVault = vault
            task = Task { @MainActor [weak self] in
                defer { if self?.vaultBrowseFlight?.id == id { self?.vaultBrowseFlight = nil } }
                let result = try await KelvinBackground.run {
                    let items = try localVault.listItems(workspace: w)
                    try Task.checkCancellation()
                    let documents = try localVault.listDocuments(workspace: w)
                    try Task.checkCancellation()
                    guard Set(items.map(\.id)).count == items.count,
                          items.allSatisfy({ $0.workspaceID == w && Set($0.fields.map(\.id)).count == $0.fields.count }),
                          Set(documents.map(\.id)).count == documents.count else { throw KelvinError.invalidInput }
                    return try KelvinVaultBrowseSnapshot(key: key, items: items, documents: documents) { file in
                        KelvinVaultProjection.claims(name: file.title, mediaType: file.mediaType)
                    }
                }
                guard let self else { throw CancellationError() }
                try self.checkTransfer(key.epoch)
                guard self.workspace == w, self.vaultBrowseKey(workspace: w) == key,
                      self.vaultBrowseFlight?.id == id else { throw CancellationError() }
                // Both lists commit together, never an older or partial snapshot.
                self.vaultBrowseSnapshot = result
                return result
            }
            vaultBrowseFlight = .init(key: key, id: id, task: task)
        }
        let result = try await task.value
        try checkTransfer(key.epoch)
        guard workspace == w, vaultBrowseKey(workspace: w) == key else { throw CancellationError() }
        return result
    }
    func listVaultItems(workspace w:UUID) async throws -> [VaultItemSummary] {
        try await authorizeVaultAccess()
        return try await readAuthorizedVaultItems(workspace: w)
    }
    func readAuthorizedVaultItems(workspace w: UUID) async throws -> [VaultItemSummary] {
        try requireInteractiveSession()
        guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
        let key = vaultBrowseKey(workspace: w), localVault = vault
        if let snapshot = vaultBrowseSnapshot, snapshot.key == key { return snapshot.items }
        let items: [VaultItemSummary]
        if let flight = vaultBrowseFlight, flight.key == key { items = (try await flight.task.value).items }
        else { items = try await KelvinBackground.run { try localVault.listItems(workspace: w) } }
        try checkTransfer(key.epoch); guard workspace == w, vaultBrowseKey(workspace: w) == key else { throw CancellationError() }; return items
    }
    func addVaultItem(workspace w:UUID, kind:VaultItem.Kind,title:String,username:String,secret:String) async throws {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; guard !busy else { throw KelvinError.denied }; try vault.addItem(VaultItem(workspace:w,kind:kind,title:title,username:username,secret:secret)); scheduleVaultSync()
    }
    func revealVaultItem(_ id:UUID,workspace w:UUID) async throws -> String {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; let epoch = vaultAuthorizationEpoch, revision = vaultCloudGeneration, localVault = vault
        let value = try await KelvinBackground.run { try localVault.revealItem(id, workspace: w) }
        try checkTransfer(epoch)
        guard workspace == w, vaultCloudGeneration == revision else { throw KelvinError.denied }
        vaultRecencyGeneration += 1
        vaultRecent.record(id, workspace: w, epoch: epoch)
        return value
    }
    func removeVaultItem(_ id:UUID,workspace w:UUID) async throws {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; guard !busy else { throw KelvinError.denied }; do { try vault.removeItem(id,workspace:w) } catch { vaultCloudGeneration += 1; throw error }; scheduleVaultSync()
    }
}
