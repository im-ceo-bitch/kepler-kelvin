import SwiftUI
import UIKit
import Combine
import KelvinPassKit

struct KelvinPassHistorySnapshot {
    let catalog: [PassTopic]
    let selected: UUID?
    let messages: [Message]
    let index: KelvinTranscriptIndex
}

extension AppState {
    // Storage rolls to another bounded segment without introducing a new chat.
    var passChatAtLimit: Bool { false }
    var passChatTitle: String? { "Kelvin Pass" }
    func loadPassHistorySnapshot(_ store: MemoryStore, workspace w: UUID, preferred: UUID? = nil) async throws -> KelvinPassHistorySnapshot {
        let snapshot = try await store.unifiedPass(w)
        let index = try await KelvinBackground.run {
            KelvinTranscriptIndex(snapshot.messages, topics: snapshot.topicByMessage)
        }
        try Task.checkCancellation()
        return .init(catalog: snapshot.topics, selected: snapshot.appendSegment, messages: snapshot.messages, index: index)
    }
    func applyPassHistorySnapshot(_ snapshot: KelvinPassHistorySnapshot, workspace w: UUID) {
        let changedWorkspace = passCatalogWorkspace != w
        let catalogChanged = passConversations != snapshot.catalog
        let messagesChanged = vaultMessages != snapshot.messages
        guard changedWorkspace || catalogChanged || passConversation != snapshot.selected || messagesChanged else { return }
        if changedWorkspace { passTopicJump = nil; passNavigationRevision = UUID() }
        passCatalogWorkspace = w
        passIndex = snapshot.index
        if catalogChanged { passConversations = snapshot.catalog }
        if passConversation != snapshot.selected { passConversation = snapshot.selected }
        if messagesChanged { vaultMessages = snapshot.messages }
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
        guard vaultAuthorized, let w = workspace, w == passCatalogWorkspace,
              (try? requireInteractiveSession()) != nil else { return [] }
        let epoch = vaultAuthorizationEpoch, revision = passHistoryRevision
        let index = passIndex, messages = vaultMessages, catalog = passConversations
        // The menu searches the same generation as the transcript. A keystroke
        // must never open and decrypt a second copy of the entire history.
        guard let result = try? await KelvinBackground.run({
            try index.search(query, messages: messages, catalog: catalog)
        }), !Task.isCancelled, revision == passHistoryRevision, epoch == vaultAuthorizationEpoch,
            vaultAuthorized, workspace == w, (try? requireInteractiveSession()) != nil else { return [] }
        return result
    }
    func openPassChat(_ id: UUID) async -> Bool {
        guard !busy || readingDuringReply, vaultAuthorized, (try? requireInteractiveSession()) != nil,
              let topic = passConversations.first(where: { $0.id == id }),
              passIndex.messagesByID[topic.latestAnchor] != nil else { return false }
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
