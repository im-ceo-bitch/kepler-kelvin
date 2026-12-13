import Foundation

// Portable regressions for the local command path and compact-chat record references.
@main struct PassExperienceChecks {
    static func main() throws {
        let w = UUID()
        let google = try VaultItem(workspace: w, kind: .password, title: "Google", username: "demo@example.invalid", secret: "fixture-secret-101").summary
        let apple = try VaultItem(workspace: w, kind: .password, title: "Apple", username: "", secret: "fixture-secret-102").summary
        let key = try VaultItem(workspace: w, kind: .apiKey, title: "Google", username: "", secret: "fixture-secret-103").summary
        let requests = ["Найди мне пароль от Google аккаунта", "Покажи пароль от Гугла", "Можешь найти пароль от моего Google аккаунта?", "Find my Google account password", "Найди пароль от gmail"]
        for query in requests {
            precondition(LocalVaultIntelligence.route(query) == .search, query)
            precondition(LocalVaultSearch.cards([apple, key, google], query: query).map(\.id) == [google.id], query)
        }
        precondition(LocalVaultSearch.cards([google], query: "найди пароль от Apple").isEmpty)
        precondition(LocalVaultSearch.cards([google], query: "fixture-secret-101").isEmpty)
        let c = PassLocalDialogue.credential("Сохрани пароль от Google: fixture-Secret:2026")!
        precondition(c.title == "от Google" && c.value == "fixture-Secret:2026" && c.kind == "password")
        precondition(PassLocalDialogue.credential("Сохрани пароль от Google") == nil)
        let n = PassLocalDialogue.titledNote("Сохрани заметку Встреча: В 14:00")!
        precondition(n.title == "Встреча" && n.body == "В 14:00")
        precondition(PassLocalDialogue.noteBody("Сохрани заметку: Позвонить завтра") == "Позвонить завтра")
        precondition(PassLocalDialogue.noteBody("Сохрани вот это") == nil)
        precondition(LocalVaultIntelligence.route("сохрани список покупок") == .note)
        precondition(LocalVaultIntelligence.route("Hello") == .chat)
        var document = try VaultDocument(workspace: w, title: "kelvin.zip", mediaType: "application/zip", bytes: Data([80,75,3,4]), caption: "Обновление приложения Kelvin")
        document.category = .organized(document.mediaType, name: document.title, description: document.caption ?? "")
        precondition(document.summary.resolvedCategory == .archives)
        precondition(LocalVaultSearch.documents([document.summary], query: "найди обновление Kelvin") == [document.summary])
        precondition(LocalVaultSearch.documents([document.summary], query: "найди архив Kelvin") == [document.summary])
        precondition(VaultDocumentCategory.organized("image/jpeg", name: "IMG.jpg", description: "мой паспорт") == .identity)
        precondition(VaultDocumentCategory.organized("image/jpeg", name: "IMG.jpg", description: "скриншот") == .photos)
        precondition(VaultDocumentCategory.organized("application/pdf", name: "x.pdf", description: "договор") == .work)
        let decoded = try JSONDecoder().decode(VaultDocument.self, from: JSONEncoder().encode(document))
        precondition(decoded.category == .archives && decoded.bytes == document.bytes)
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as! [String: Any]
        legacy.removeValue(forKey: "category")
        let legacyDecoded = try JSONDecoder().decode(VaultDocument.self, from: JSONSerialization.data(withJSONObject: legacy))
        precondition(legacyDecoded.category == nil && legacyDecoded.summary.resolvedCategory == .archives)
        let user = Message(role: .user, text: "Сохрани обновление")
        var saved = Message(role: .assistant, text: "saved")
        saved.replyToID = user.id; saved.vaultDocumentIDs = [document.id]; saved.passOperation = .savedDocuments
        var confirmation = Message(role: .assistant, text: "verified"); confirmation.passOperation = .followUp
        let verify = PassLocalDialogue.followUp("Ты сохранил?")!
        let show = PassLocalDialogue.followUp("Покажи его")!
        precondition(verify == .verifySave && show == .latestRecord)
        precondition(PassLocalDialogue.reference(in: [user, saved], for: verify)?.id == saved.id)
        precondition(PassLocalDialogue.reference(in: [user, saved, confirmation], for: show)?.id == saved.id)
        let serialized = try JSONEncoder().encode(saved)
        let restored = try JSONDecoder().decode(Message.self, from: serialized)
        precondition(restored.passOperation == .savedDocuments && restored.vaultDocumentIDs == [document.id])
        var notFound = Message(role: .assistant, text: "not found"); notFound.passOperation = .search
        precondition(PassLocalDialogue.reference(in: [saved, notFound], for: show) == nil)
        precondition(PassLocalDialogue.reference(in: [saved, notFound], for: verify) == nil)
        var clarify = Message(role: .assistant, text: "attach a file"); clarify.passOperation = .localReply
        precondition(PassLocalDialogue.reference(in: [saved, clarify], for: verify) == nil)
        precondition(PassLocalDialogue.reference(in: [saved, Message(role: .assistant, text: "general reply")], for: show) == nil)
        var match = Message(role: .assistant, text: "found", vaultCardIDs: [google.id]); match.passOperation = .search
        precondition(PassLocalDialogue.reference(in: [saved, match], for: show)?.vaultCardIDs == [google.id])
        precondition(PassLocalDialogue.reference(in: [saved, match], for: verify) == nil)
        precondition(GlobalContextSelection.safeHistory([user, saved]).isEmpty)
        precondition(!GlobalContextSelection.safeTurn(confirmation))
        precondition(!GlobalContextSelection.safeTurn(notFound))
        precondition(VaultDialogueContext.project([user, saved], receipt: { _ in fatalError("Vault metadata must not be sent") }, permits: { _ in true }).isEmpty)
        print("Pass Experience: command routing, Google search, secret boundary, categories, file compatibility, receipts, follow-ups and model isolation passed")
    }
}
