import Foundation
private struct TestCipher: DataCipher { func seal(_ data: Data) throws -> Data { data }; func open(_ data: Data) throws -> Data { data } }
@main struct NativeChatChecks {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("db"), store = try MemoryStore(file: file, cipher: TestCipher())
        let w = try await store.createWorkspace("Personal"), other = try await store.createWorkspace("Other")
        let chat = try await store.createConversation(workspace: w.id, title: "Native chat")
        let user = Message(role: .user, text: "Question")
        var response = Message(role: .assistant, text: "First answer"); response.replyToID = user.id; response.responseModel = "gpt-fixture"; response.answerSources = [AnswerSource(kind: "web", title: "Article", url: "https://example.org/article")]
        try await store.appendExchange(user: user, assistant: response, conversation: chat.id, workspace: w.id)
        try await store.appendExchange(user: Message(role: .user, text: "Later question"), assistant: Message(role: .assistant, text: "Later answer"), conversation: chat.id, workspace: w.id)
        let branch = try await store.continueConversation(chat.id, workspace: w.id, through: response.id)
        let inherited = try await store.continuationHistory(branch.id, workspace: w.id); precondition(inherited.map(\.id) == [user.id, response.id])
        do { _ = try await store.continueConversation(chat.id, workspace: w.id, through: user.id); fatalError("user point accepted") } catch KelvinError.missingRecord {}
        var alt = Message(role: .assistant, text: "Alternative"); alt.replyToID = user.id; alt.alternativeOfID = response.id
        try await store.appendAlternative(alt, conversation: chat.id, workspace: w.id)
        let alternateBranch = try await store.continueConversation(chat.id, workspace: w.id, through: alt.id)
        let alternateHistory = try await store.continuationHistory(alternateBranch.id, workspace: w.id); precondition(alternateHistory.map(\.id) == [user.id, alt.id])
        do { try await store.appendAlternative(alt, conversation: chat.id, workspace: w.id); fatalError("duplicate accepted") } catch KelvinError.invalidInput {}
        try await store.updateAnswer(response.id, workspace: w.id, feedback: 1)
        try await store.updateAnswer(response.id, workspace: w.id, checklistKey: "0.2", checked: true)
        do { try await store.updateAnswer(response.id, workspace: w.id, checklistKey: "secret", checked: true); fatalError("invalid key accepted") } catch KelvinError.invalidInput {}
        do { try await store.updateAnswer(response.id, workspace: other.id, feedback: -1); fatalError("workspace leak") } catch KelvinError.missingRecord {}
        let reopened = try MemoryStore(file: file, cipher: TestCipher())
        let persisted = try await reopened.transcript(chat.id, workspace: w.id)
        precondition(persisted.messages.count == 5 && persisted.messages[1].id == response.id && persisted.messages[1].feedback == 1 && persisted.messages[1].checklistState == ["0.2": true] && persisted.messages[1].answerSources == response.answerSources && persisted.messages[1].responseModel == "gpt-fixture" && persisted.messages.last == alt)
        let restoredBranch = try await reopened.continuationHistory(branch.id, workspace: w.id); precondition(restoredBranch.map(\.id) == [user.id, response.id])
        try await reopened.deleteConversation(chat.id, workspace: w.id, forgetContext: true)
        let deleted = try await reopened.transcript(branch.id, workspace: w.id); precondition(deleted.continuedFrom == nil && deleted.continuedThrough == nil)
        let absent = try await reopened.continuationHistory(branch.id, workspace: w.id); precondition(absent.isEmpty)
        let legacy = Data("{\"id\":\"\(UUID().uuidString)\",\"role\":\"assistant\",\"text\":\"Old\",\"date\":0}".utf8)
        let old = try JSONDecoder().decode(Message.self, from: legacy); precondition(old.responseModel == nil && old.answerSources == nil && old.checklistState == nil && old.feedback == nil)
        print("Native Chat storage: alternative, branch anchor, duplicate rejection, workspace isolation, feedback, checklist, source and model persistence, deletion, legacy decoding passed")
    }
}
