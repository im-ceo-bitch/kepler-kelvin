import SwiftUI
import UIKit
import Combine
import KelvinPassKit

struct KelvinPassHistorySnapshot {
    let catalog: [PassTopic]
    let selected: UUID?
    let messages: [Message]
}

extension AppState {
    // Storage rolls to another bounded segment without introducing a new chat.
    var passChatAtLimit: Bool { false }
    var passChatTitle: String? { "Kelvin Pass" }
    func loadPassHistorySnapshot(_ store: MemoryStore, workspace w: UUID, preferred: UUID? = nil) async throws -> KelvinPassHistorySnapshot {
        let snapshot = try await store.unifiedPass(w)
        return .init(catalog: snapshot.topics, selected: snapshot.appendSegment, messages: snapshot.messages)
    }
    func applyPassHistorySnapshot(_ snapshot: KelvinPassHistorySnapshot, workspace w: UUID) {
        let changedWorkspace = passCatalogWorkspace != w
        guard changedWorkspace || passConversations != snapshot.catalog || passConversation != snapshot.selected || vaultMessages != snapshot.messages else { return }
        if changedWorkspace { passTopicJump = nil; passNavigationRevision = UUID() }
        passCatalogWorkspace = w
        if passConversations != snapshot.catalog { passConversations = snapshot.catalog }
        if passConversation != snapshot.selected { passConversation = snapshot.selected }
        if vaultMessages != snapshot.messages { vaultMessages = snapshot.messages }
        passHistoryRevision = UUID()
    }
    func refreshPassHistory(_ store: MemoryStore, workspace w: UUID, preferred: UUID? = nil) async throws {
        let epoch = vaultAuthorizationEpoch
        let snapshot = try await loadPassHistorySnapshot(store, workspace: w)
        try requireVaultSession()
        guard workspace == w, epoch == vaultAuthorizationEpoch else { throw KelvinError.wrongWorkspace }
        applyPassHistorySnapshot(snapshot, workspace: w)
    }
    func findPassChats(_ query: String) async -> [PassTopic] {
        guard vaultAuthorized, !sessionExpired, UIApplication.shared.isProtectedDataAvailable, let store, let w = workspace else { return [] }
        let epoch = vaultAuthorizationEpoch
        guard let snapshot = try? await store.unifiedPass(w) else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchingIDs = Set(snapshot.messages.compactMap { m -> UUID? in
            guard m.text.localizedCaseInsensitiveContains(q) else { return nil }
            return snapshot.topicByMessage[m.id]
        })
        let result = snapshot.topics.filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) || matchingIDs.contains($0.id) || GlobalContextSelection.score($0.title, terms: GlobalContextSelection.terms(q)) > 0 }
        return !Task.isCancelled && epoch == vaultAuthorizationEpoch && vaultAuthorized && !sessionExpired && UIApplication.shared.isProtectedDataAvailable && workspace == w && KelvinSessionStore.read() == session ? result : []
    }
    func openPassChat(_ id: UUID) async -> Bool {
        guard !busy, vaultAuthorized, (try? requireInteractiveSession()) != nil,
              let topic = passConversations.first(where: { $0.id == id }),
              vaultMessages.contains(where: { $0.id == topic.latestAnchor }) else { return false }
        passTopicJump = topic.latestAnchor
        passNavigationRevision = UUID()
        return true
    }
    func forgetPassFact(_ id: UUID) async {
        guard vaultAuthorized, !busy, let w = workspace, let store, let operation = beginOperation(.pass) else { return }
        defer { endOperation(operation) }
        do {
            let epoch = vaultAuthorizationEpoch
            try checkTransfer(epoch)
            try await store.forgetPassFact(id, workspace: w)
            try checkTransfer(epoch)
            guard workspace == w else { throw KelvinError.denied }
            try await refreshPassHistory(store, workspace: w)
        } catch { reportOperationError(error) }
    }
    func jumpToPassLatest() {
        passTopicJump = nil; passNavigationRevision = UUID()
    }
    func findPassCards(_ query: String) async -> [VaultItemSummary] {
        guard vaultAuthorized, !sessionExpired, let w = workspace, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        do { try requireInteractiveSession(); guard vaultAuthorized else { return [] }; return LocalVaultSearch.cards(try await readAuthorizedVaultItems(workspace: w), query: query) } catch { return [] }
    }
}
