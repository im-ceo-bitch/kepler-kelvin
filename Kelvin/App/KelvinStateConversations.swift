import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    var inheritedHistory: [Message] { inheritedSegments.flatMap(\.messages) }
    func setChats(_ store: MemoryStore, workspace w: UUID, preferred: UUID?) async throws {
        let epoch = vaultAuthorizationEpoch
        let catalog = try await store.catalog(w)
        let selected = preferred.flatMap { id in catalog.contains(where: { $0.id == id }) ? id : nil }
        let transcript: Conversation?
        let inherited: [RelatedContext]
        if let selected { transcript = try await store.transcript(selected, workspace: w); inherited = try await store.continuationSegments(selected, workspace: w, limit: ConversationPolicy.limit) }
        else { transcript = nil; inherited = [] }
        // Stage every database read before exposing a new workspace to the UI.
        // Failed reads, cancelled tasks and account/lock changes publish no partial graph.
        let pass = try await loadPassHistorySnapshot(store, workspace: w)
        try requireVaultSession()
        guard epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
        workspace = w; conversations = catalog; current = transcript; inheritedSegments = inherited; conversation = selected; historyRevision = UUID()
        applyPassHistorySnapshot(pass, workspace: w)
    }
    func findChats(_ query: String) async -> [ConversationSummary] {
        guard !sessionExpired, let store, let w = workspace else { return [] }
        let result = (try? await store.catalog(w, query: query)) ?? []
        guard !Task.isCancelled, !sessionExpired, workspace == w, KelvinSessionStore.read() == session else { return [] }
        return result
    }
    func openChat(_ id: UUID) async {
        guard !busy, let w = workspace, let store else { return }
        guard let operation = beginOperation(.conversation) else { return }; defer { endOperation(operation) }
        do {
            if let legacy = conversations.first(where: { $0.id == id }), legacy.archived && !legacy.localOnly && !cloudConflict && !sessionExpired {
                try await store.updateConversation(id, workspace: w, archived: false)
                scheduleCloudSync()
            }
            try await setChats(store, workspace: w, preferred: id)
        } catch { reportOperationError(error) }
    }
    var reachedChatLimit: Bool { !ConversationPolicy.permits(messages.count) }
    var chatReadOnly: Bool { current?.localOnly == true || current?.archived == true }
    func continueChat(through: UUID? = nil) async {
        guard !busy, !sessionExpired, !cloudConflict, let w = workspace, let store, let id = conversation else { return }
        guard let operation = beginOperation(.conversation) else { return }; defer { endOperation(operation) }
        do { let new = try await store.continueConversation(id, workspace: w, through: through); conversation = new.id; try await refresh(w) } catch { reportOperationError(error) }
    }
    func editChat(_ id: UUID, title: String? = nil, pinned: Bool? = nil) async {
        guard !busy, !sessionExpired, !cloudConflict, let w = workspace, let store else { return }
        guard let operation = beginOperation(.conversation) else { return }; defer { endOperation(operation) }
        do {
            if let title { try TrustEngine.rejectSecrets([title], protectedValues: try await vault.protectedValues()) }
            try await store.updateConversation(id, workspace: w, title: title, pinned: pinned)
            try await refresh(w)
        } catch { reportOperationError(error) }
    }
    func shareChat(_ id: UUID) async throws -> String {
        guard !busy, let w = workspace, let store else { throw KelvinError.denied }
        guard let operation = beginOperation(.conversation) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let c = try await store.transcript(id, workspace: w)
        guard c.localOnly != true else { throw KelvinError.denied }
        let secrets = try await vault.protectedValues()
        // Export text only. Do not export protected turns, attachment metadata or card references.
        let safe = GlobalContextSelection.safeHistory(c.messages).filter { PassCloudPrivacy.permits($0.text, secrets: secrets) }
        return safe.map { ($0.role == .user ? "User: " : "Kelvin: ") + $0.text }.joined(separator: "\n\n")
    }
    func select(_ id: UUID) async {
        guard !busy, !sessionExpired, let store else { return }
        guard let operation = beginOperation(.conversation) else { return }; defer { endOperation(operation) }
        do { let records = try await store.records(id); let preferred = try await store.catalog(id).first(where: { !$0.archived })?.id; try await setChats(store, workspace: id, preferred: preferred); memories = records } catch { reportOperationError(error) }
    }
    func refresh(_ id: UUID) async throws {
        guard let store else { throw KelvinError.denied }; let records = try await store.records(id)
        guard workspace == id else { throw KelvinError.wrongWorkspace }; try await setChats(store, workspace: id, preferred: conversation); memories = records; memoryRevision = UUID(); scheduleCloudSync()
    }
    func addWorkspace(_ name: String) async {
        do { try await saveVaultWorkspace(name) }
        catch { reportOperationError(error) }
    }
    func saveVaultWorkspace(_ name: String, rename id: UUID? = nil) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 120, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !busy, initialRestoreComplete, !cloudConflict, let store,
              id == nil || workspaces.contains(where: { $0.id == id }),
              !workspaces.contains(where: { $0.id != id && $0.name.compare(name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame })
        else { throw KelvinError.invalidInput }
        try requireInteractiveSession()
        guard vaultAuthorized, let operation = beginOperation(.conversation) else { throw KelvinError.denied }
        defer { endOperation(operation) }
        let epoch = vaultAuthorizationEpoch
        try TrustEngine.rejectSecrets([name], protectedValues: try await vault.protectedValues())
        try checkTransfer(epoch)
        if let id { try await store.renameWorkspace(id, name: name) }
        else { _ = try await store.createWorkspace(name) }
        workspaces = await store.workspaces(); memoryRevision = UUID(); scheduleCloudSync()
    }
    func newChat() { if !busy { conversation = nil; current = nil; inheritedSegments = []; chatResetGeneration = UUID() } }
    func deleteChat(_ id: UUID, forgetContext: Bool = false) async {
        guard !busy, !sessionExpired, !cloudConflict, let w = workspace, let store else { return }
        guard let operation = beginOperation(.conversation) else { return }; defer { endOperation(operation) }
        do { try await store.deleteConversation(id, workspace: w, forgetContext: forgetContext); KelvinMarkdownCache.shared.clear(); if conversation == id { conversation = nil }; try await refresh(w) } catch { reportOperationError(error) }
    }
    // Settings can read a context without selecting it or changing the current chat.
    var messages: [Message] { current?.messages ?? [] }
    func answerTextForExport(_ message: Message, plainText: String) async throws -> String {
        guard message.role == .assistant, !plainText.isEmpty, let w = workspace else { throw KelvinError.denied }
        let epoch = vaultAuthorizationEpoch
        let privateAnswer = passIndex.messagesByID[message.id] != nil
        @MainActor func validateOrigin() throws {
            guard workspace == w else { throw KelvinError.denied }
            let original: Message?
            if privateAnswer {
                try checkTransfer(epoch)
                guard passCatalogWorkspace == w, let offset = passIndex.messagesByID[message.id],
                      vaultMessages.indices.contains(offset) else { throw KelvinError.denied }
                original = vaultMessages[offset]
            } else {
                try requireInteractiveSession()
                original = messages.first { $0.id == message.id }
            }
            guard let original, original.id == message.id, original.role == .assistant,
                  original.text == message.text, original.passOperation == nil else { throw KelvinError.denied }
        }
        try validateOrigin()
        let values = try await vault.protectedValues()
        try validateOrigin()
        let revision = KelvinMarkdownCache.shared.revision()
        try await KelvinBackground.run {
            let rendered = KelvinMarkdownCache.shared.document(message.text, expected: revision).plainText
            try Task.checkCancellation()
            // A selection or code block alone must not bypass full-answer checks.
            try TrustEngine.rejectSecrets([message.text, rendered, plainText], protectedValues: values)
        }
        try validateOrigin()
        return plainText
    }
    func setAnswerState(_ id: UUID, feedback: Int? = nil, checklistKey: String? = nil, checked: Bool = false) async {
        guard !busy, !sessionExpired, let w = workspace, let store else { return }
        let privateAnswer = passIndex.messagesByID[id] != nil
        if privateAnswer {
            guard passCatalogWorkspace == w, let offset = passIndex.messagesByID[id],
                  vaultMessages.indices.contains(offset), vaultMessages[offset].id == id,
                  vaultMessages[offset].role == .assistant else { return }
        } else {
            guard !cloudConflict, messages.contains(where: { $0.id == id && $0.role == .assistant }) else { return }
        }
        guard let operation = beginOperation(.conversation) else { return }; defer { endOperation(operation) }
        let epoch = vaultAuthorizationEpoch
        do {
            if privateAnswer { try checkTransfer(epoch) } else { try requireInteractiveSession() }
            try await store.updateAnswer(id, workspace: w, feedback: feedback, checklistKey: checklistKey, checked: checked, privateChat: privateAnswer)
        } catch {
            if !Task.isCancelled, workspace == w, epoch == vaultAuthorizationEpoch { reportOperationError(error) }
            return
        }
        // The value is committed. A cancelled presentation refresh can only
        // schedule a reload, never report that the change itself failed.
        do {
            guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.denied }
            if privateAnswer { try checkTransfer(epoch); try await refreshPassHistory(store, workspace: w) }
            else { try await refresh(w) }
        } catch { cloudSelectionNeedsReload = true }
    }
    func retryInput(for answer: Message) -> String? {
        guard !chatReadOnly, answer.role == .assistant, GlobalContextSelection.safeHistory(messages).contains(answer), let index = messages.firstIndex(where: { $0.id == answer.id }) else { return nil }
        let user = answer.replyToID.flatMap { id in messages.first(where: { $0.id == id && $0.role == .user }) } ?? messages[..<index].last(where: { $0.role == .user })
        guard let user, !user.text.isEmpty, (user.protectedAttachmentCount ?? 0) == 0, (user.attachments ?? []).isEmpty else { return nil }
        return user.text
    }
}
