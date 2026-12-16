import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    func vaultRoute(_ query: String, model: String, privateChat: Bool = false) async throws -> VaultChatRoute {
        guard !busy, workspace != nil else { throw KelvinError.busy }
        return VaultChatRoute(action: LocalVaultIntelligence.route(query))
    }

    func persistVaultExchange(_ user: Message, _ assistant: Message, workspace w: UUID, privateChat: Bool, preferredTitle: String? = nil) async throws {
        guard workspace == w, let store else { throw KelvinError.wrongWorkspace }
        var linked = assistant; linked.replyToID = user.id
        let id = try await store.appendVaultExchange(user: user, assistant: linked, conversation: privateChat ? passConversation : conversation, workspace: w, privateChat: privateChat, separatePrivateThread: privateChat, preferredTitle: preferredTitle)
        if privateChat, workspace == w { passConversation = id }
        // A committed exchange must never be retried just because a view refresh fails.
        if !privateChat, workspace == w { conversation = id }
        do {
            if privateChat { try await refreshPassHistory(store, workspace: w) } else { try await refresh(w) }
        } catch {
            if privateChat, workspace == w { vaultMessages = (try? await store.passTranscript(id, workspace: w).messages) ?? (vaultMessages + [user, linked]) }
            status = "Conversation saved; refresh unavailable"; if !privateChat { scheduleCloudSync() }
        }
    }
    func saveVaultCard(workspace w: UUID, metadata: VaultCardMetadata, fields: [VaultSecretField], description: String, privateChat: Bool = false, quickPermit: KelvinQuickPermit? = nil) async throws -> VaultItemSummary {
        guard privateChat || (!chatReadOnly && !reachedChatLimit) else { throw KelvinError.conversationLimit }
        guard !busy, workspace == w else { throw KelvinError.busy }
        guard let operation = beginOperation(.vault) else { throw KelvinError.busy }; defer { endOperation(operation) }
        guard let kind = metadata.kind.flatMap(VaultItem.Kind.init(rawValue:)) else { throw KelvinError.invalidResponse }
        var item = try VaultItem(workspace: w, title: metadata.title, service: metadata.service, project: metadata.project, fields: fields, classifiedKind: kind)
        item.purpose = metadata.purpose
        let known = try await vault.protectedValues() + item.protectedValues
        let message = description.isEmpty ? KelvinLanguage.text("Protected attachment") : description
        let category = KelvinLanguage.text(kind == .password ? "Passwords" : kind == .apiKey ? "Access keys" : "Secure notes")
        let reply = privateChat ? KelvinLanguage.format("Saved on this device in %@.", category) : KelvinLanguage.format("Saved in Vault: %@.", metadata.title)
        try TrustEngine.rejectSecrets([metadata.title, metadata.service, metadata.project, metadata.purpose ?? "", message, reply] + fields.map(\.label), protectedValues: known)
        _ = try VaultCloudSnapshot(items: [item], deleted: []).validated()
        if let quickPermit { try quickPermit.check(self) } else { try await authorizeVaultAccess() }; try Task.checkCancellation()
        guard workspace == w, !vaultCloudBusy else { throw KelvinError.denied }
        try vault.addItem(item)
        var receipt = Message(role: .assistant, text: reply, vaultCardIDs: [item.id])
        receipt.passOperation = .savedCard
        do { try await persistVaultExchange(Message(role: .user, text: message, protectedAttachmentCount: fields.count), receipt, workspace: w, privateChat: true, preferredTitle: metadata.title) }
        catch { try? vault.discardUncommittedItem(item.id, workspace: w); throw error }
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
        return try vault.revealField(item, field: field, workspace: w)
    }
    func searchVaultCards(_ query: String, workspace w: UUID, model: String?, privateChat: Bool = false, persist: Bool = true) async throws -> [VaultItemSummary] {
        guard !busy, workspace == w else { throw KelvinError.denied }
        guard let operation = beginOperation(.vault) else { throw KelvinError.busy }; defer { endOperation(operation) }
        try await authorizeVaultAccess(); try requireVaultSession(); try Task.checkCancellation()
        guard workspace == w else { throw KelvinError.wrongWorkspace }
        let items = try vault.listItems(workspace: w)
        let result: [VaultItemSummary] = LocalVaultSearch.cards(items, query: query)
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
        guard !busy, !vaultCloudBusy, workspace == w else { throw KelvinError.denied }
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

    func appendVaultClarification(_ description: String, question: String, count: Int, stagedValues: [String], workspace w: UUID, privateChat: Bool = false) async throws {
        guard privateChat || (!chatReadOnly && !reachedChatLimit) else { throw KelvinError.conversationLimit }
        guard !busy, workspace == w else { throw KelvinError.busy }; guard let operation = beginOperation(.vault) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let secrets = try await vault.protectedValues() + stagedValues
        let text = description.isEmpty ? KelvinLanguage.text("Protected attachment") : description
        try TrustEngine.rejectSecrets([text, question], protectedValues: secrets)
        try await persistVaultExchange(Message(role: .user, text: text, protectedAttachmentCount: count), Message(role: .assistant, text: question), workspace: w, privateChat: true)
    }
    func appendPrivateChat(_ text: String, answer: String, workspace w: UUID, info: PassResponseInfo? = nil) async throws {
        guard !busy, workspace == w else { throw KelvinError.busy }; guard let operation = beginOperation(.vault) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let user = Message(role: .user, text: text); var assistant = Message(role: .assistant, text: answer)
        assistant.replyToID = user.id
        let secrets = try await vault.protectedValues()
        if let model = info?.model, model.range(of: "^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$", options: .regularExpression) != nil, (try? TrustEngine.rejectSecrets([model], protectedValues: secrets)) != nil { assistant.responseModel = model }
        let sources = (info?.citations ?? []).compactMap { source -> AnswerSource? in
            guard source.title.utf8.count <= 1000, (try? TrustEngine.rejectSecrets([source.title, source.url], protectedValues: secrets)) != nil else { return nil }
            return AnswerSource(kind: "web", title: source.title, url: source.url)
        }
        assistant.answerSources = sources.isEmpty ? nil : sources
        try await persistVaultExchange(user, assistant, workspace: w, privateChat: true)
    }
    func listVaultItems(workspace w:UUID) async throws -> [VaultItemSummary] {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }
        let epoch = vaultAuthorizationEpoch, localVault = vault
        let items = try await KelvinBackground.run { try localVault.listItems(workspace: w) }
        try checkTransfer(epoch); guard workspace == w else { throw KelvinError.wrongWorkspace }; return items
    }
    func addVaultItem(workspace w:UUID, kind:VaultItem.Kind,title:String,username:String,secret:String) async throws {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; guard !busy else { throw KelvinError.denied }; try vault.addItem(VaultItem(workspace:w,kind:kind,title:title,username:username,secret:secret)); scheduleVaultSync()
    }
    func revealVaultItem(_ id:UUID,workspace w:UUID) async throws -> String {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; return try vault.revealItem(id,workspace:w)
    }
    func removeVaultItem(_ id:UUID,workspace w:UUID) async throws {
        try await authorizeVaultAccess(); guard workspace == w else { throw KelvinError.wrongWorkspace }; guard !busy else { throw KelvinError.denied }; try vault.removeItem(id,workspace:w); scheduleVaultSync()
    }
}
