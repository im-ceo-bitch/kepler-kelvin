import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// The browse cache is scoped to one AppState/account and one authorization epoch.
// Revision changes invalidate in-flight reads; ordinary tab changes do not.
struct KelvinVaultBrowseSnapshot: Sendable {
    let key: KelvinVaultBrowseKey
    let revision = UUID()
    let items: [VaultItemSummary]
    let documents: [VaultDocumentSummary]
    let documentsByID: [UUID: VaultDocumentSummary]
    let ids: Set<UUID>
    let itemCounts: [VaultItem.Kind: Int]
    let recentCount: Int
    let fileCounts: [KelvinFileIdentity.Kind: Int]
    let fileIdentities: [UUID: KelvinFileIdentity]

    // Built on the existing background loader. Counters, names of file formats
    // and identifiers share the lifetime of the authorized browse snapshot.
    init(key: KelvinVaultBrowseKey, items: [VaultItemSummary], documents: [VaultDocumentSummary]) throws {
        self.key = key
        self.items = items
        self.documents = documents
        var all = Set<UUID>()
        var counts = [VaultItem.Kind: Int]()
        var recent = documents.count
        for item in items {
            try Task.checkCancellation()
            all.insert(item.id)
            counts[item.kind, default: 0] += 1
            if item.lastRevealedAt != nil { recent += 1 }
        }
        var formats = [UUID: KelvinFileIdentity]()
        var lookup = [UUID: VaultDocumentSummary]()
        var types = [KelvinFileIdentity.Kind: Int]()
        formats.reserveCapacity(documents.count)
        lookup.reserveCapacity(documents.count)
        for file in documents {
            try Task.checkCancellation()
            all.insert(file.id)
            lookup[file.id] = file
            let identity = KelvinFileIdentity(name: file.title, mediaType: file.mediaType)
            formats[file.id] = identity
            types[identity.kind, default: 0] += 1
        }
        ids = all
        itemCounts = counts
        recentCount = recent
        fileCounts = types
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

    func persistVaultExchange(_ user: Message, _ assistant: Message, workspace w: UUID, privateChat: Bool, preferredTitle: String? = nil) async throws {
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
        let known = try await vault.protectedValues() + item.protectedValues
        let message = description.isEmpty ? KelvinLanguage.text("Protected attachment") : description
        let reply = KelvinLanguage.format("Saved in Vault: %@.", metadata.title)
        try TrustEngine.rejectSecrets([metadata.title, metadata.service, metadata.project, metadata.purpose ?? "", message, reply] + [topic?.title, topic?.recordTitle].compactMap { $0 } + fields.map(\.label), protectedValues: known)
        _ = try VaultCloudSnapshot(items: [item], deleted: []).validated()
        if let quickPermit { try quickPermit.check(self) } else { try await authorizeVaultAccess() }; try Task.checkCancellation()
        guard workspace == w else { throw KelvinError.denied }
        try vault.addItem(item)
        var receipt = Message(role: .assistant, text: reply, vaultCardIDs: [item.id])
        receipt.passOperation = .savedCard
        receipt.passTopicID = topic?.id; receipt.passTopicTitle = topic?.title
        do { try await persistVaultExchange(Message(id: requestID, role: .user, text: message, protectedAttachmentCount: fields.count), receipt, workspace: w, privateChat: true, preferredTitle: metadata.title) }
        catch { try? vault.discardUncommittedItem(item.id, workspace: w); vaultCloudGeneration += 1; throw error }
        scheduleVaultSync(); return item.summary
    }
    func vaultCardSummary(_ id: UUID, workspace w: UUID) -> VaultItemSummary? {
        guard workspace == w, vaultAuthorized, (try? requireInteractiveSession()) != nil else { return nil }
        return try? vault.summary(id, workspace: w)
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
        let answer = try await directReply(prompt, model: model, workspace: w, requestID: UUID())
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
    func appendPrivateChat(_ text: String, answer: String, workspace w: UUID, info: PassResponseInfo?, requestID: UUID, epoch: UUID, quickPermit: KelvinQuickPermit?, contextApproved: Bool = false, topic: PassOnlineTopic? = nil, rememberedFact: String? = nil, references: [PassOnlineReference] = []) async throws {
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
        try await persistVaultExchange(user, assistant, workspace: w, privateChat: true)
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
                    return try KelvinVaultBrowseSnapshot(key: key, items: items, documents: documents)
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
        defer { vaultRecencyGeneration += 1 }
        let value = try await KelvinBackground.run { try localVault.revealItem(id, workspace: w) }
        try checkTransfer(epoch)
        guard workspace == w, vaultCloudGeneration == revision else { throw KelvinError.denied }
        return value
    }
    func removeVaultItem(_ id:UUID,workspace w:UUID) async throws {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; guard !busy else { throw KelvinError.denied }; do { try vault.removeItem(id,workspace:w) } catch { vaultCloudGeneration += 1; throw error }; scheduleVaultSync()
    }
}
