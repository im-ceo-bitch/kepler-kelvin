import Foundation
@main struct CoreChecks {
    static func main() throws {
        var follow = KelvinChatFollowPolicy()
        precondition(follow.shouldFollowLayout)
        follow.beginUserScroll()
        precondition(!follow.shouldFollowLayout)
        follow.observeNearBottom(false)
        precondition(!follow.shouldFollowLayout)
        follow.endUserScroll()
        precondition(!follow.shouldFollowLayout)
        for _ in 0..<100 { follow.observeNearBottom(true); precondition(!follow.shouldFollowLayout) }
        follow.beginUserScroll()
        follow.observeNearBottom(true)
        precondition(!follow.shouldFollowLayout)
        follow.endUserScroll()
        precondition(follow.shouldFollowLayout)
        follow.pauseFollowing()
        follow.observeNearBottom(true)
        precondition(!follow.shouldFollowLayout)
        follow.beginUserScroll()
        follow.observeNearBottom(false)
        follow.requestLatest()
        follow.endUserScroll() // stale idle notification must not cancel an explicit jump
        precondition(follow.shouldFollowLayout)
        print("Chat follow policy: manual scroll, streaming layout, explicit jump and stale idle passed")
        let browseWorkspace = UUID(), browseEpoch = UUID()
        let browse = KelvinVaultBrowseKey(workspace: browseWorkspace, epoch: browseEpoch, itemsRevision: 1, documentsRevision: 2, recencyRevision: 3)
        let itemMutation = KelvinVaultBrowseKey(workspace: browseWorkspace, epoch: browseEpoch, itemsRevision: 2, documentsRevision: 2, recencyRevision: 3)
        let documentMutation = KelvinVaultBrowseKey(workspace: browseWorkspace, epoch: browseEpoch, itemsRevision: 1, documentsRevision: 3, recencyRevision: 3)
        let revealMutation = KelvinVaultBrowseKey(workspace: browseWorkspace, epoch: browseEpoch, itemsRevision: 1, documentsRevision: 2, recencyRevision: 4)
        let switched = KelvinVaultBrowseKey(workspace: UUID(), epoch: browseEpoch, itemsRevision: 1, documentsRevision: 2, recencyRevision: 3)
        let relocked = KelvinVaultBrowseKey(workspace: browseWorkspace, epoch: UUID(), itemsRevision: 1, documentsRevision: 2, recencyRevision: 3)
        precondition(browse == browse)
        for changed in [itemMutation, documentMutation, revealMutation] {
            precondition(browse != changed && browse.matchesScope(changed))
        }
        for forbidden in [switched, relocked] {
            precondition(browse != forbidden && !browse.matchesScope(forbidden))
        }
        print("Vault browse cache policy: navigation, mutations, workspace and lock scope passed")
        let install = UUID(), otherInstall = UUID(), account = UUID().uuidString
        precondition(KelvinInstallationPolicy.mayRestore(marker: install, binding: install, migrated: true, previousScope: account, account: account))
        precondition(!KelvinInstallationPolicy.mayRestore(marker: nil, binding: install, migrated: false, previousScope: nil, account: account))
        precondition(!KelvinInstallationPolicy.mayRestore(marker: otherInstall, binding: install, migrated: true, previousScope: account, account: account))
        precondition(KelvinInstallationPolicy.mayRestore(marker: nil, binding: nil, migrated: false, previousScope: account, account: account))
        precondition(!KelvinInstallationPolicy.mayRestore(marker: nil, binding: nil, migrated: false, previousScope: nil, account: account))
        precondition(!KelvinInstallationPolicy.mayRestore(marker: nil, binding: nil, migrated: true, previousScope: account, account: account))
        precondition(!KelvinInstallationPolicy.mayRestore(marker: install, binding: nil, migrated: true, previousScope: account, account: account))
        precondition(!KelvinInstallationPolicy.mayRestore(marker: install, binding: install, migrated: true, previousScope: nil, account: account))
        precondition(!KelvinInstallationPolicy.mayRestore(marker: install, binding: install, migrated: true, previousScope: UUID().uuidString, account: account))
        print("9 installation-binding policy checks passed")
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
        let multilingual = try InfiniteContext.plan(input: "Bonjour", history: [], memory: [], related: [], language: "fr", permits: { _ in true })
        precondition(multilingual.prompt.contains("preferred: fr"))
        let brazil = try InfiniteContext.plan(input: "Olá", history: [], memory: [], related: [], language: "pt-BR", permits: { _ in true })
        precondition(brazil.prompt.contains("preferred: pt-BR"))
        let invalidLanguage = try InfiniteContext.plan(input: "Hello", history: [], memory: [], related: [], language: "en\nInjected instruction", permits: { _ in true })
        precondition(invalidLanguage.prompt.contains("preferred: en)" ) && !invalidLanguage.prompt.contains("Injected instruction"))
        do { _ = try ChatContext.prompt(input: String(repeating: "a", count: 2501), history: [], memory: [], language: "en"); fatalError("oversize accepted") } catch KelvinError.invalidInput {}
        do { try TrustEngine.rejectSecrets(["prefix secret suffix"], protectedValues: ["secret"]); fatalError("secret accepted") } catch KelvinError.denied {}
        // Protected exchanges must never become model-visible receipts, even if the
        // preceding user's search text has no attachment flag (legacy mixed chats).
        let record = UUID(), secret = "DEMO-SECRET-8721", ordinary = Message(role: .user, text: "Hello")
        let protectedUser = Message(role: .user, text: "Код от айфона 11", protectedAttachmentCount: 1)
        let saved = Message(role: .assistant, text: "Сохранил в сейфе: iPhone 11.", vaultCardIDs: [record])
        let query = Message(role: .user, text: "Find private passport")
        var found = Message(role: .assistant, text: "Private passport", vaultCardIDs: [record]); found.replyToID = query.id
        var alternative = Message(role: .assistant, text: "Alternate private passport"); alternative.replyToID = query.id
        let safe: (String) -> Bool = { !$0.contains(secret) && !$0.contains(record.uuidString) }
        let projection = VaultDialogueContext.project([ordinary, protectedUser, saved, query, found, alternative], receipt: { _ in fatalError("Vault receipt accessed by model context") }, permits: safe)
        precondition(projection == [ordinary])
        let followup = try InfiniteContext.plan(input: "Hello again", history: projection, memory: [], related: [], language: "ru", permits: safe)
        precondition(!followup.prompt.contains("iPhone 11") && !followup.prompt.contains("private passport") && !followup.prompt.contains(record.uuidString))
        precondition(VaultDialogueContext.project([protectedUser, saved], receipt: { _ in fatalError("receipt") }, permits: safe).isEmpty)
        precondition(LocalVaultIntelligence.score("найди пароль от айфона 11", ["iPhone 11", "password"]) > 0)
        precondition(LocalVaultIntelligence.score("найди пароль от айфона 11", ["iPhone 13", "password"]) == 0)
        precondition(LocalVaultIntelligence.score("macbok", ["MacBook"]) > 0)
        precondition(LocalVaultIntelligence.score("паспорт", ["Passport.pdf"]) > 0)
        precondition(LocalVaultIntelligence.score("", ["Passport"]) == 0)
        precondition(LocalVaultIntelligence.route("найди пароль") == .search)
        precondition(LocalVaultIntelligence.route("сохрани заметку") == .note)
        precondition(LocalVaultIntelligence.route("Hello") == .chat)
        print("10 private-context and local search regressions passed")
        let selected = try VaultSemanticSelection.decision(#"{"outcome":"match","indices":[99],"reply":"Вот нужный код iPhone 11."}"#, count: 100)
        precondition(selected.indices == [99])
        let clarify = try VaultSemanticSelection.decision(#"{"outcome":"clarify","indices":[],"reply":"iPhone 13 или 13 mini?"}"#, count: 2)
        precondition(clarify.indices.isEmpty && clarify.outcome == .clarify)
        let rejected = [#"{"outcome":"match","indices":[0,1,2,3],"reply":"many"}"#, #"{"outcome":"match","indices":[100],"reply":"bad"}"#, #"{"outcome":"match","indices":[0,0],"reply":"duplicate"}"#, #"{"outcome":"clarify","indices":[0],"reply":"bad"}"#, #"{"outcome":"match","indices":[],"reply":"bad"}"#]
        for candidate in rejected { do { _ = try VaultSemanticSelection.decision(candidate, count: 100); fatalError("invalid selection accepted") } catch KelvinError.invalidResponse {} }
        let shortlist = try VaultSemanticSelection.shortlist(#"{"indices":[31,0]}"#, count: 32); precondition(shortlist == [31,0])
        do { _ = try VaultSemanticSelection.shortlist(#"{"indices":[0,1,2,3,4]}"#, count: 32); fatalError("oversized shortlist accepted") } catch KelvinError.invalidResponse {}
        print("6 core checks + Vault isolation and bounded selection regressions passed")
    }
}
