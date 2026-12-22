import Foundation

@main struct UnifiedConversationChecks {
    static func main() throws {
        let workspace = UUID(), topic = UUID(), other = UUID()
        let u1 = Message(role: .user, text: "Remember Ali's birthday", date: Date(timeIntervalSince1970: 1))
        var a1 = Message(role: .assistant, text: "Saved", date: Date(timeIntervalSince1970: 2))
        a1.replyToID = u1.id; a1.passTopicID = topic; a1.passTopicTitle = "Ali's birthday"; a1.passRememberedFact = "Ali's birthday is December 22."
        let u2 = Message(role: .user, text: "Trip", date: Date(timeIntervalSince1970: 3))
        var a2 = Message(role: .assistant, text: "Let's plan", date: Date(timeIntervalSince1970: 4))
        a2.replyToID = u2.id; a2.passTopicID = other; a2.passTopicTitle = "Trip"
        let u3 = Message(role: .user, text: "When is Ali's birthday?", date: Date(timeIntervalSince1970: 5))
        var a3 = Message(role: .assistant, text: "December 22", date: Date(timeIntervalSince1970: 6))
        a3.replyToID = u3.id; a3.passTopicID = topic; a3.passTopicTitle = "Ali's birthday"
        var first = Conversation(workspaceID: workspace, title: "Vault")
        first.messages = [u1, a1, u2, a2]; first.archived = true
        var second = Conversation(workspaceID: workspace, title: "Vault")
        second.messages = [u3, a3]
        let index = PassUnifiedIndex.build([first, second])
        precondition(index.messages.map(\.id) == [u1.id,a1.id,u2.id,a2.id,u3.id,a3.id])
        precondition(index.topics.count == 2)
        precondition(index.topics.first?.firstAnchor == u1.id && index.topics.first?.latestAnchor == u3.id)
        precondition(index.topicByMessage[u3.id] == topic && index.appendSegment == second.id)
        let old = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(u1))
        precondition(old.passTopicID == nil && old.passRememberedFact == nil)
        let plan = try PassOnlineContract.selected(#"{"topicIndex":0,"title":"Ali's birthday","recordIndices":[0],"rememberedFact":null}"#, topicCount: 2, recordCount: 1)
        let resolved = try PassOnlineContract.topic(plan, topics: index.topics, newID: UUID())
        precondition(resolved.id == topic)
        precondition((try? PassOnlineContract.selected(#"{"topicIndex":0,"title":"Ali","recordIndices":[1]}"#, topicCount: 2, recordCount: 1)) == nil)
        precondition((try? PassOnlineContract.selected(#"{"topicIndex":0,"title":"Ali","recordIndices":[0,0]}"#, topicCount: 2, recordCount: 1)) == nil)
        precondition(PassOnlineContract.allowsExplicitMemory("Запомни день рождения Али"))
        precondition(!PassOnlineContract.allowsExplicitMemory("Не запоминай это"))
        precondition(!PassOnlineContract.allowsExplicitMemory("Когда день рождения Али?"))
        let input = PassOnlineContract.Input(request: "Show Ali's photo", localDate: "2026-12-22", topics: [], availableRecords: ["Photo of Ali"], recent: [], relevant: [], rememberedFacts: [], mode: "chat")
        let prompt = try PassOnlineContract.prompt(input, planning: true, budget: 8192)
        precondition(prompt.contains("Photo of Ali") && !prompt.contains(topic.uuidString))
        precondition(!ConversationPolicy.permits(999) && ConversationPolicy.permits(998))
    }
}
