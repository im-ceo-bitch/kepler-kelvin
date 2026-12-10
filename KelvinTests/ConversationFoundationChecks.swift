import Foundation
private struct TestCipher: DataCipher { func seal(_ data: Data) throws -> Data { data }; func open(_ data: Data) throws -> Data { data } }
@main struct ConversationFoundationChecks {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("memory"), store = try MemoryStore(file: file, cipher: TestCipher())
        let w = try await store.createWorkspace("Personal"), other = try await store.createWorkspace("Other")
        var full = Conversation(workspaceID: w.id, title: "Full")
        full.messages = (0..<999).map { Message(role: .user, text: "Message \($0)") }
        let card = UUID(); full.messages.append(Message(role: .assistant, text: "Credential card", vaultCardIDs: [card]))
        var old = Conversation(workspaceID: w.id, title: "Older title"); old.messages = [Message(role: .user, text: "Rare phrase")]
        let independent = MemoryRecord(workspaceID: w.id, category: .preferences, text: "Manual memory")
        var sourced = MemoryRecord(workspaceID: w.id, category: .conversation, text: "Exclusive"); sourced.sourceConversationIDs = [full.id]
        var shared = MemoryRecord(workspaceID: w.id, category: .conversation, text: "Shared"); shared.sourceConversationIDs = [full.id, old.id]
        let isolated = Conversation(workspaceID: other.id, title: "Other workspace")
        var fixture = MemoryState(workspaces: [w,other], records: [independent,sourced,shared], conversations: [full,old,isolated])
        for i in 0..<65 { fixture.conversations.append(Conversation(workspaceID: w.id, title: "History \(i)")) }
        try await store.restoreCloud(fixture)
        let catalog = try await store.catalog(w.id); precondition(catalog.count == 67 && catalog.first(where: {$0.id == full.id})?.count == 1000)
        let matches = try await store.catalog(w.id, query: "rare phrase"); precondition(matches.map(\.id) == [old.id])
        let excluded = try await store.catalog(other.id, query: "rare phrase"); precondition(excluded.isEmpty)
        precondition(ConversationPolicy.pageSize == 30 && ConversationPolicy.warning == 900 && !ConversationPolicy.permits(999) && ConversationPolicy.permits(998))
        do { try await store.appendExchange(user: Message(role:.user,text:"Overflow"),assistant:Message(role:.assistant,text:"No"),conversation:full.id,workspace:w.id); fatalError("overflow") } catch KelvinError.conversationLimit {}
        do { _ = try await store.appendVaultExchange(user: Message(role:.user,text:"Overflow"),assistant:Message(role:.assistant,text:"No"),conversation:full.id,workspace:w.id,privateChat:false); fatalError("vault overflow") } catch KelvinError.conversationLimit {}
        do { try await store.appendAttachment(KelvinAttachment(name:"x",byteCount:1,type:"text",sha256:"x"),conversation:full.id,workspace:w.id); fatalError("attachment overflow") } catch KelvinError.conversationLimit {}
        let continued = try await store.continueConversation(full.id,workspace:w.id)
        let previous = try await store.continuationHistory(continued.id,workspace:w.id); precondition(previous.count == 30 && previous.last?.vaultCardIDs == [card] && continued.messages.isEmpty)
        try await store.appendExchange(user: Message(role:.user,text:"Continue"),assistant:Message(role:.assistant,text:"Yes"),conversation:continued.id,workspace:w.id)
        try await store.updateConversation(old.id,workspace:w.id,title:"Renamed",pinned:true,archived:true)
        let renamed = try await store.catalog(w.id); precondition(renamed.first?.id == old.id && renamed.first?.title == "Renamed" && renamed.first?.archived == true)
        do { try await store.appendExchange(user:Message(role:.user,text:"x"),assistant:Message(role:.assistant,text:"y"),conversation:old.id,workspace:w.id); fatalError("archived write") } catch KelvinError.invalidInput {}
        let stale = await store.cloudState()
        try await store.deleteConversation(full.id,workspace:w.id,forgetContext:true)
        let after = await store.cloudState(); precondition(after.conversations.first(where: {$0.id == full.id})?.messages.isEmpty == true && after.conversations.first(where: {$0.id == full.id})?.deletedAt != nil)
        precondition(after.records.contains(where: {$0.id == independent.id}) && !after.records.contains(where: {$0.id == sourced.id}) && after.records.first(where: {$0.id == shared.id})?.sourceConversationIDs == [old.id])
        let removedHistory = try await store.continuationHistory(continued.id,workspace:w.id); precondition(removedHistory.isEmpty)
        try await store.restoreCloud(stale)
        let noResurrection = await store.cloudState(); precondition(noResurrection.conversations.first(where: {$0.id == full.id})?.deletedAt != nil && !noResurrection.records.contains(where: {$0.id == sourced.id}))
        let reopened = try MemoryStore(file:file,cipher:TestCipher()); let active = try await reopened.catalog(w.id); precondition(!active.contains(where: {$0.id == full.id}))
        try await reopened.deleteConversation(old.id,workspace:w.id,forgetContext:false)
        let retained = try await reopened.records(w.id); precondition(retained.contains(where: {$0.id == shared.id}))
        let merged = try MemoryStore(file:root.appendingPathComponent("second"),cipher:TestCipher()); try await merged.restoreCloud(stale); try await merged.mergeRemoteDeletions(await reopened.cloudState())
        let final = await merged.cloudState(); precondition(final.conversations.filter {$0.deletedAt != nil}.count == 2 && !final.records.contains(where: {$0.id == sourced.id}))
        print("Conversation foundation: catalog/search, limit (all writes), continuation, metadata, deletion modes, stale restore, reopen, conflict merge passed")
        // Optional scale fixture. Measures host storage only; NOT iOS frame rates or cold launch.
        if CommandLine.arguments.contains("--scale") {
            let large = try MemoryStore(file:root.appendingPathComponent("scale"),cipher:TestCipher())
            let begin = Date(); var conversations: [Conversation] = []
            for i in 0..<100 { var c = Conversation(workspaceID:w.id,title:"Scale \(i)"); c.messages = (0..<1000).map { Message(role:.user,text:"Fixture \(i) / \($0)") }; conversations.append(c) }
            try await large.restoreCloud(MemoryState(workspaces:[w],conversations:conversations))
            let loaded = try await large.catalog(w.id); precondition(loaded.reduce(0){$0+$1.count} == 100000)
            let selected = try await large.transcript(conversations[99].id,workspace:w.id); precondition(selected.messages.suffix(30).count == 30)
            let new = try await large.continueConversation(selected.id,workspace:w.id)
            let writeStart = Date(); try await large.appendExchange(user:Message(role:.user,text:"Scale write"),assistant:Message(role:.assistant,text:"Answer"),conversation:new.id,workspace:w.id)
            let elapsed = Date().timeIntervalSince(writeStart); let finalCount = try await large.transcript(new.id,workspace:w.id).messages.count; precondition(finalCount == 2)
            print("100000-message Linux fixture passed; append \(elapsed)s; elapsed \(Date().timeIntervalSince(begin))s (test cipher, no iOS UI)")
        }
    }
}
