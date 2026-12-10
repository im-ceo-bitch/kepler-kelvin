import Foundation
private struct FixtureCipher: DataCipher { func seal(_ data: Data) throws -> Data { data }; func open(_ data: Data) throws -> Data { data } }
@main struct MemoryCloudImportChecks {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("memory")
        let store = try MemoryStore(file:file,cipher:FixtureCipher())
        let w = try await store.createWorkspace("Personal"), other = try await store.createWorkspace("Other")
        let conversationID = UUID().uuidString
        func turn(_ role: String, _ text: String, _ time: Int, hidden: Bool = false) -> [String: Any] {
            ["id": UUID().uuidString, "author":["role":role],"create_time":time,"content":["content_type":"text","parts":[text]],"metadata":["is_visually_hidden_from_conversation":hidden]]
        }
        let root = "root", u = "u", a = "a", alternative = "alt", hidden = "hidden"
        let export: [String: Any] = ["id":conversationID,"title":"Phone decision","current_node":hidden,"mapping":[root:["message":NSNull(),"parent":NSNull()],u:["parent":root,"message":turn("user","I use iPhone 13 mini",100)],a:["parent":u,"message":turn("assistant","Understood",101)],alternative:["parent":u,"message":turn("assistant","Wrong branch",102)],hidden:["parent":a,"message":turn("assistant","Hidden instruction",103,hidden:true)]]]
        let secret: [String: Any] = ["id":UUID().uuidString,"title":"Secret","current_node":u,"mapping":[u:["parent":NSNull(),"message":turn("user","fixture-sensitive-value",100)]]]
        let credential: [String: Any] = ["id":UUID().uuidString,"title":"Token","current_node":u,"mapping":[u:["parent":NSNull(),"message":turn("user","API key: example-sensitive",100)]]]
        let cycle: [String: Any] = ["id":UUID().uuidString,"title":"Cycle","current_node":u,"mapping":[u:["parent":u,"message":turn("user","cycle",100)]]]
        let data = try JSONSerialization.data(withJSONObject:[export,secret,credential,cycle])
        let plan = try ChatGPTExportImport.parse(data,workspace:w.id,protectedValues:["fixture-sensitive-value"])
        precondition(plan.conversations.count == 1 && plan.skipped == 3 && plan.messageCount == 2)
        let c = plan.conversations[0]; precondition(c.messages.map(\.text) == ["I use iPhone 13 mini","Understood"] && c.messages[0].date == Date(timeIntervalSince1970:100))
        let again = try ChatGPTExportImport.parse(data,workspace:w.id,protectedValues:["fixture-sensitive-value"]); precondition(again.conversations == plan.conversations)
        let count = try await store.importChatGPT(plan.conversations,workspace:w.id,protectedValues:["fixture-sensitive-value"]); precondition(count == 1)
        let duplicate = try await store.importChatGPT(again.conversations,workspace:w.id,protectedValues:[]); precondition(duplicate == 0)
        let different = try ChatGPTExportImport.parse(data,workspace:other.id,protectedValues:["fixture-sensitive-value"])
        let otherCount = try await store.importChatGPT(different.conversations,workspace:other.id,protectedValues:[]); precondition(otherCount == 0)
        let context = try await store.globalContext(workspace:w.id,current:nil,query:"iPhone mini",history:[],useMemory:false,useRelated:true,language:"en",permits:{_ in true})
        precondition(context.related.contains{$0.conversationID == c.id} && context.prompt.contains("iPhone 13 mini"))
        let stale = await store.cloudState()
        let reopened = try MemoryStore(file:file,cipher:FixtureCipher()); let transcript = try await reopened.transcript(c.id,workspace:w.id); precondition(transcript == c)
        try await reopened.deleteConversation(c.id,workspace:w.id,forgetContext:true)
        let afterDelete = try await reopened.importChatGPT(plan.conversations,workspace:w.id,protectedValues:[]); precondition(afterDelete == 0)
        try await reopened.restoreCloud(stale)
        let restored = await reopened.cloudState(); precondition(restored.conversations.first?.deletedAt != nil && restored.conversations.first?.messages.isEmpty == true)
        // Long conversations are divided rather than truncated.
        var mapping: [String: Any] = [:]
        for i in 0...1000 { mapping[String(i)] = ["parent": i == 0 ? NSNull() as Any : String(i-1), "message":turn(i%2 == 0 ? "user" : "assistant","Message \(i)",100+i)] }
        let long: [String: Any] = ["id":UUID().uuidString,"title":"Long chat","current_node":"1000","mapping":mapping]
        let longPlan = try ChatGPTExportImport.parse(JSONSerialization.data(withJSONObject:[long]),workspace:w.id,protectedValues:[])
        precondition(longPlan.conversations.map{$0.messages.count} == [1000,1] && longPlan.messageCount == 1001 && longPlan.conversations[1].messages[0].text == "Message 1000")
        do { _ = try ChatGPTExportImport.parse(Data("{}".utf8),workspace:w.id,protectedValues:[]); fatalError("invalid export accepted") } catch is DecodingError {}
        // Deleting an independent memory survives local reload and a stale cloud copy in either direction.
        let fact = MemoryRecord(workspaceID:w.id,category:.preferences,text:"Remembered preference",shareWithModels:true)
        try await reopened.add(fact,workspace:w.id); let before = await reopened.cloudState()
        try await reopened.delete(fact.id,workspace:w.id); let deletion = await reopened.cloudState()
        precondition(deletion.deletedMemory == [MemoryDeletion(id:fact.id,workspaceID:w.id)] && !deletion.records.contains{$0.id==fact.id})
        let third = try MemoryStore(file:file,cipher:FixtureCipher()); let thirdState = await third.cloudState(); precondition(thirdState.deletedMemory == deletion.deletedMemory)
        try await third.restoreCloud(before); let merged = await third.cloudState(); precondition(!merged.records.contains{$0.id==fact.id} && merged.deletedMemory == deletion.deletedMemory)
        let device = try MemoryStore(file:dir.appendingPathComponent("device"),cipher:FixtureCipher()); try await device.restoreCloud(before); try await device.mergeRemoteDeletions(deletion)
        let deviceState = await device.cloudState(); precondition(!deviceState.records.contains{$0.id==fact.id} && deviceState.deletedMemory == deletion.deletedMemory)
        do { try await device.add(fact,workspace:w.id); fatalError("deleted ID re-added") } catch KelvinError.invalidInput {}
        print("Memory Cloud import: active branch, hidden/system exclusion, known secret and credential filter, cycles, date preservation, deterministic IDs, repeat import, workspace isolation, retrieval, reload, deletion, 1000-message split, malformed input, memory tombstone and stale restore passed")
    }
}
