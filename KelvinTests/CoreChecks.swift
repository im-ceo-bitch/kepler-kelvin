import Foundation
@main struct CoreChecks {
    static func main() throws {
        let w = Workspace(name: "Personal"), other = Workspace(name: "Other")
        let yes = MemoryRecord(workspaceID: w.id, category: .preferences, text: "Swift native UI", shareWithModels: true)
        let no = MemoryRecord(workspaceID: w.id, category: .preferences, text: "Swift private")
        let foreign = MemoryRecord(workspaceID: other.id, category: .projects, text: "Swift project", shareWithModels: true)
        let pending = MemoryRecord(workspaceID: w.id, category: .preferences, text: "Swift draft", confirmed: false, shareWithModels: true)
        precondition(ContextEngine.select(query: "Swift", workspace: w.id, records: [yes,no,foreign,pending]) == [yes])
        precondition(ContextEngine.select(query: "Swift", workspace: w.id, records: [yes], byteBudget: 1).isEmpty)
        precondition(ContextEngine.select(query: "Other", workspace: w.id, records: [yes]).isEmpty)
        let text = try ChatContext.prompt(input: "Swift?", history: [Message(role: .user, text: "Hello")], memory: [yes], language: "en")
        precondition(text.contains("Swift native UI") && text.contains("Hello") && text.contains("kelvin-card"))
        do { _ = try ChatContext.prompt(input: String(repeating: "a", count: 2501), history: [], memory: [], language: "en"); fatalError("oversize accepted") } catch KelvinError.invalidInput {}
        do { try TrustEngine.rejectSecrets(["prefix secret suffix"], protectedValues: ["secret"]); fatalError("secret accepted") } catch KelvinError.denied {}
        // The active conversation retains safe, verified Vault receipts, while the raw
        // history remains ineligible for cross-chat memory and contains no secret values.
        let record = UUID(), missing = UUID(), secret = "DEMO-SECRET-8721"
        let protectedUser = Message(role: .user, text: "Код от айфона 11", protectedAttachmentCount: 1)
        let saved = Message(role: .assistant, text: "Сохранил в сейфе: iPhone 11.", vaultCardIDs: [record])
        let safe: (String) -> Bool = { !$0.contains(secret) && !$0.contains(record.uuidString) }
        let projection = VaultDialogueContext.project([protectedUser, saved], receipt: { $0 == record ? "Verified existing record in Vault | iPhone 11 | Passcode" : nil }, permits: safe)
        precondition(projection.count == 2 && projection.map(\.id) == [protectedUser.id, saved.id])
        precondition(projection.allSatisfy(GlobalContextSelection.safeTurn))
        precondition(!GlobalContextSelection.safeTurn(protectedUser) && !GlobalContextSelection.safeTurn(saved))
        let followup = try InfiniteContext.plan(input: "Сохранил?", history: projection, memory: [], related: [], language: "ru", permits: safe)
        precondition(followup.prompt.contains("Verified existing record in Vault") && followup.prompt.contains("iPhone 11") && followup.prompt.contains("Сохранил?"))
        precondition(!followup.prompt.contains(secret) && !followup.prompt.contains(record.uuidString))
        let deleted = VaultDialogueContext.project([Message(role: .assistant, text: "Сохранил", vaultCardIDs: [missing])], receipt: { _ in nil }, permits: safe)
        precondition(deleted[0].text.contains("current existence not confirmed") && !deleted[0].text.contains("Verified existing"))
        let unsafe = VaultDialogueContext.project([Message(role: .user, text: secret, protectedAttachmentCount: 1), saved], receipt: { _ in secret }, permits: safe)
        precondition(unsafe.allSatisfy { !$0.text.contains(secret) })
        let selected = try VaultSemanticSelection.decision(#"{"outcome":"match","indices":[99],"reply":"Вот нужный код iPhone 11."}"#, count: 100)
        precondition(selected.indices == [99])
        let clarify = try VaultSemanticSelection.decision(#"{"outcome":"clarify","indices":[],"reply":"iPhone 13 или 13 mini?"}"#, count: 2)
        precondition(clarify.indices.isEmpty && clarify.outcome == .clarify)
        let rejected = [#"{"outcome":"match","indices":[0,1,2,3],"reply":"many"}"#, #"{"outcome":"match","indices":[100],"reply":"bad"}"#, #"{"outcome":"match","indices":[0,0],"reply":"duplicate"}"#, #"{"outcome":"clarify","indices":[0],"reply":"bad"}"#, #"{"outcome":"match","indices":[],"reply":"bad"}"#]
        for candidate in rejected { do { _ = try VaultSemanticSelection.decision(candidate, count: 100); fatalError("invalid selection accepted") } catch KelvinError.invalidResponse {} }
        let shortlist = try VaultSemanticSelection.shortlist(#"{"indices":[31,0]}"#, count: 32); precondition(shortlist == [31,0])
        do { _ = try VaultSemanticSelection.shortlist(#"{"indices":[0,1,2,3,4]}"#, count: 32); fatalError("oversized shortlist accepted") } catch KelvinError.invalidResponse {}
        print("6 core checks + Vault receipt and bounded semantic-selection regressions passed")
    }
}
