import SwiftUI
import UIKit
import Combine
import KelvinPassKit

// Main-actor isolation is inherited from AppState.
extension AppState {
    func previewChatGPTExport(_ url: URL, in context: UUID) async throws -> ChatGPTImportPlan {
        let epoch = vaultAuthorizationEpoch
        try checkTransfer(epoch)
        guard !busy, initialRestoreComplete, !sessionExpired, !cloudConflict, workspaces.contains(where: { $0.id == context }) else { throw KelvinError.denied }
        guard let operation = beginOperation(.memory) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let secrets = try await vault.protectedValues()
        try checkTransfer(epoch)
        let plan = try await KelvinBackground.run {
            let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size <= ChatGPTExportImport.maximumBytes else { throw KelvinError.budgetExceeded }
            let data = try KelvinBoundedFile.read(url, expected: size, limit: ChatGPTExportImport.maximumBytes)
            guard data.count == size else { throw KelvinError.invalidInput }
            return try ChatGPTExportImport.parse(data, workspace: context, protectedValues: secrets)
        }
        try checkTransfer(epoch)
        return plan
    }
    func commitChatGPTImport(_ chats: [Conversation], in context: UUID) async throws -> Int {
        let epoch = vaultAuthorizationEpoch
        try checkTransfer(epoch)
        guard !busy, initialRestoreComplete, !sessionExpired, !cloudConflict, let store, workspaces.contains(where: { $0.id == context }) else { throw KelvinError.denied }
        guard let operation = beginOperation(.memory) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let secrets = try await vault.protectedValues()
        try checkTransfer(epoch)
        guard !chats.isEmpty, chats.allSatisfy({ $0.workspaceID == context }) else { throw KelvinError.wrongWorkspace }
        let count = try await store.importChatGPT(chats, workspace: context, protectedValues: secrets)
        try checkTransfer(epoch)
        if workspace == context { try await refresh(context) }
        else { memoryRevision = UUID(); scheduleCloudSync() }
        try checkTransfer(epoch)
        return count
    }
    // Explicit, bounded model pass over imported text. No implicit full-account upload.
    func analyzeImportedChats(_ ids: [UUID], in context: UUID) async throws -> Int {
        let epoch = vaultAuthorizationEpoch
        try checkTransfer(epoch)
        guard !busy, initialRestoreComplete, !sessionExpired, !cloudConflict, workspace == context, let store,
              KelvinPreferences.read().useMemory, let model = PassSIWCAccount.shared.status().confirmedModel else { throw KelvinError.denied }
        guard let operation = beginOperation(.memory) else { throw KelvinError.busy }; defer { endOperation(operation); scheduleCloudSync() }
        let secrets = try await vault.protectedValues()
        try checkTransfer(epoch)
        let permits: @Sendable (String) -> Bool = { value in
            PassCloudPrivacy.permits(value, secrets: secrets, maxBytes: InfiniteContextBudget.defaultBytes) && ChatGPTExportImport.permits(value, protectedValues: secrets)
        }
        var candidates: [(UUID, Message)] = []
        for id in ids {
            try checkTransfer(epoch)
            guard let chat = try? await store.transcript(id, workspace: context), chat.localOnly != true else { continue }
            for message in GlobalContextSelection.safeHistory(chat.messages) where message.role == .user && message.text.utf8.count <= 2500 && permits(message.text) {
                candidates.append((id, message))
            }
        }
        candidates.sort { $0.1.date > $1.1.date }
        var completed = 0
        for (id, user) in candidates.prefix(6) {
            try checkTransfer(epoch)
            let existing = try await store.records(context)
            if existing.contains(where: { $0.sourceMessageID == user.id }) { continue }
            let facts = GlobalContextSelection.memory(query: user.text, records: existing, workspace: context, permits: permits)
            let plan = ContextPlan(prompt: "", memory: facts, history: [], related: [])
            guard let request = try MemoryIntelligence.extractionRequest(user: user, plan: plan), permits(request.prompt) else { continue }
            try checkTransfer(epoch)
            guard workspace == context, KelvinPreferences.read().useMemory else { throw KelvinError.denied }
            let answer = try await directReply(request.prompt, model: model, workspace: context, requestID: UUID(), passEpoch: epoch)
            try checkTransfer(epoch)
            guard workspace == context, KelvinPreferences.read().useMemory else { throw KelvinError.denied }
            let suggestions = try MemoryIntelligence.proposals(answer, request: request, user: user, conversation: id, workspace: context, permits: permits)
            try await store.addMemorySuggestions(suggestions, workspace: context)
            try checkTransfer(epoch)
            completed += 1
            memoryRevision = UUID()
        }
        return completed
    }
    func memoryRecords(in context: UUID) async throws -> [MemoryRecord] {
        let epoch = vaultAuthorizationEpoch
        try checkTransfer(epoch)
        guard initialRestoreComplete, !sessionExpired, let store, workspaces.contains(where: { $0.id == context }) else { throw KelvinError.denied }
        let records = try await store.records(context)
        try checkTransfer(epoch)
        guard records.allSatisfy({ $0.workspaceID == context }) else { throw KelvinError.wrongWorkspace }
        return records
    }
    func memoryEvidence(_ record: MemoryRecord, in context: UUID) async -> String? {
        let epoch = vaultAuthorizationEpoch
        guard (try? checkTransfer(epoch)) != nil, workspaces.contains(where: { $0.id == context }) else { return nil }
        guard initialRestoreComplete, !sessionExpired, record.workspaceID == context, let store,
              let source = record.sourceConversationIDs?.first, let message = record.sourceMessageID,
              let chat = try? await store.transcript(source, workspace: context),
              (try? checkTransfer(epoch)) != nil, chat.workspaceID == context,
              let turn = chat.messages.first(where: { $0.id == message && $0.role == .user && GlobalContextSelection.safeTurn($0) }) else { return nil }
        return turn.text
    }
    func saveMemory(in context: UUID, original: MemoryRecord?, category: MemoryCategory, text: String, share: Bool) async throws {
        let epoch = vaultAuthorizationEpoch
        try checkTransfer(epoch)
        guard !busy, initialRestoreComplete, !sessionExpired, !cloudConflict, let store, workspaces.contains(where: { $0.id == context }) else { throw KelvinError.denied }
        guard let operation = beginOperation(.memory) else { throw KelvinError.busy }; defer { endOperation(operation) }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try TrustEngine.rejectSecrets([clean], protectedValues: try await vault.protectedValues())
        try checkTransfer(epoch)
        guard !sessionExpired, initialRestoreComplete else { throw KelvinError.denied }
        if let original {
            guard original.workspaceID == context, try await store.records(context).first(where: { $0.id == original.id }) == original else { throw KelvinError.invalidInput }
            try checkTransfer(epoch)
            if original.source == "model-suggestion" && !original.confirmed {
                try await store.approveMemorySuggestion(original, workspace: context, text: clean, share: share)
            } else {
                try await store.edit(original.id, workspace: context, text: clean, confirmed: true, share: share)
            }
        } else {
            try await store.add(MemoryRecord(workspaceID: context, category: category, text: clean, shareWithModels: share), workspace: context)
        }
        try checkTransfer(epoch)
        if workspace == context { try await refresh(context) }
        else { memoryRevision = UUID(); scheduleCloudSync() }
        try checkTransfer(epoch)
    }
    func deleteMemory(_ original: MemoryRecord, in context: UUID) async throws {
        let epoch = vaultAuthorizationEpoch
        try checkTransfer(epoch)
        guard !busy, initialRestoreComplete, !sessionExpired, !cloudConflict, let store, original.workspaceID == context else { throw KelvinError.denied }
        guard let operation = beginOperation(.memory) else { throw KelvinError.busy }; defer { endOperation(operation) }
        guard try await store.records(context).first(where: { $0.id == original.id }) == original else { throw KelvinError.invalidInput }
        try checkTransfer(epoch)
        guard workspaces.contains(where: { $0.id == context }) else { throw KelvinError.denied }
        try await store.delete(original.id, workspace: context)
        try checkTransfer(epoch)
        if workspace == context { try await refresh(context) }
        else { memoryRevision = UUID(); scheduleCloudSync() }
        try checkTransfer(epoch)
    }
}
