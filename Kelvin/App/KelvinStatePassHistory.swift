import SwiftUI
import UIKit
import Combine
import KelvinPassKit

struct KelvinPassHistorySnapshot {
    let catalog: [ConversationSummary]
    let selected: UUID?
    let messages: [Message]
}

// Main-actor isolation is inherited from AppState.
extension AppState {
    var passChatAtLimit: Bool { !ConversationPolicy.permits(vaultMessages.count) }
    var passChatTitle: String? { passConversations.first { $0.id == passConversation }?.title }
    func loadPassHistorySnapshot(_ store: MemoryStore, workspace w: UUID, preferred: UUID? = nil) async throws -> KelvinPassHistorySnapshot {
        let catalog = try await store.passCatalog(w)
        let changedWorkspace = passCatalogWorkspace != w
        let selected = preferred ?? (changedWorkspace ? catalog.filter { !$0.archived && $0.title != "Vault" }.max(by: { $0.lastActivity < $1.lastActivity })?.id : passConversation)
        let valid = selected.flatMap { id in catalog.contains(where: { $0.id == id && !$0.archived }) ? id : nil }
        let messages: [Message]
        if let valid { messages = try await store.passTranscript(valid, workspace: w).messages } else { messages = [] }
        return KelvinPassHistorySnapshot(catalog: catalog, selected: valid, messages: messages)
    }
    func applyPassHistorySnapshot(_ snapshot: KelvinPassHistorySnapshot, workspace w: UUID) {
        let changedWorkspace = passCatalogWorkspace != w
        let changedCatalog = passConversations != snapshot.catalog
        let changedSelection = passConversation != snapshot.selected
        let changedMessages = vaultMessages != snapshot.messages
        guard changedWorkspace || changedCatalog || changedSelection || changedMessages else { return }
        passCatalogWorkspace = w
        if changedCatalog { passConversations = snapshot.catalog }
        if changedSelection { passConversation = snapshot.selected }
        if changedMessages { vaultMessages = snapshot.messages }
        passHistoryRevision = UUID()
    }
    func refreshPassHistory(_ store: MemoryStore, workspace w: UUID, preferred: UUID? = nil) async throws {
        let epoch = vaultAuthorizationEpoch
        let snapshot = try await loadPassHistorySnapshot(store, workspace: w, preferred: preferred)
        try requireVaultSession()
        guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.wrongWorkspace }
        applyPassHistorySnapshot(snapshot, workspace: w)
    }
    func findPassChats(_ query: String) async -> [ConversationSummary] {
        guard vaultAuthorized, !sessionExpired, UIApplication.shared.isProtectedDataAvailable, let store, let w = workspace else { return [] }
        let epoch = vaultAuthorizationEpoch
        let result = (try? await store.passCatalog(w, query: query)) ?? []
        return !Task.isCancelled && epoch == vaultAuthorizationEpoch && vaultAuthorized && !sessionExpired && UIApplication.shared.isProtectedDataAvailable && workspace == w && KelvinSessionStore.read() == session ? result : []
    }
    func openPassChat(_ id: UUID) async -> Bool {
        guard !busy, let store, let w = workspace else { return false }
        guard let operation = beginOperation(.pass) else { return false }; defer { endOperation(operation) }
        do {
            try await authorizeVaultAccess(); try requireVaultSession()
            let thread = try await store.passTranscript(id, workspace: w)
            if thread.archived == true { try await store.updatePassConversation(id, workspace: w, archived: false) }
            guard workspace == w, vaultAuthorized, !sessionExpired else { throw KelvinError.denied }
            try await refreshPassHistory(store, workspace: w, preferred: id); passNavigationRevision = UUID()
            return passConversation == id
        } catch { reportOperationError(error); return false }
    }
    func newPassChat() {
        guard !busy else { return }
        passConversation = nil; vaultMessages = []; passNavigationRevision = UUID()
    }
    func editPassChat(_ id: UUID, title: String? = nil, pinned: Bool? = nil, archived: Bool? = nil) async {
        guard !busy, let store, let w = workspace else { return }
        guard let operation = beginOperation(.pass) else { return }; defer { endOperation(operation) }
        do {
            try await authorizeVaultAccess(); try requireVaultSession()
            if let title { try TrustEngine.rejectSecrets([title], protectedValues: try await vault.protectedValues()) }
            guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
            try await store.updatePassConversation(id, workspace: w, title: title, pinned: pinned, archived: archived)
            if archived == true, passConversation == id { passConversation = nil; vaultMessages = []; passNavigationRevision = UUID() }
            try await refreshPassHistory(store, workspace: w)
        } catch { reportOperationError(error) }
    }
    func deletePassChat(_ id: UUID) async {
        guard !busy, let store, let w = workspace else { return }
        guard let operation = beginOperation(.pass) else { return }; defer { endOperation(operation) }
        do {
            try await authorizeVaultAccess(); try requireVaultSession()
            guard workspace == w, vaultAuthorized else { throw KelvinError.denied }
            try await store.deletePassConversation(id, workspace: w)
            if passConversation == id { passConversation = nil; vaultMessages = []; passNavigationRevision = UUID() }
            KelvinMarkdownCache.shared.clear(); try await refreshPassHistory(store, workspace: w)
        } catch { reportOperationError(error) }
    }
    func findPassCards(_ query: String) async -> [VaultItemSummary] {
        guard vaultAuthorized, !sessionExpired, let w = workspace, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        do { try requireInteractiveSession(); guard vaultAuthorized else { return [] }; return LocalVaultSearch.cards(try await readAuthorizedVaultItems(workspace: w), query: query) } catch { return [] }
    }
}
