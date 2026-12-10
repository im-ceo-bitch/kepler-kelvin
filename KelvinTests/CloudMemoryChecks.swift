import Foundation
private struct FixtureCipher: DataCipher { func seal(_ data: Data) throws -> Data { data }; func open(_ data: Data) throws -> Data { data } }
@main struct CloudMemoryChecks {
 static func main() async throws {
   let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true); defer {try? FileManager.default.removeItem(at:root)}
   let a=try MemoryStore(file:root.appendingPathComponent("a"),cipher:FixtureCipher()); let w=try await a.createWorkspace("Personal"); let c=try await a.createConversation(workspace:w.id,title:"Chat"); let item=KelvinAttachment(name:"test.pdf",byteCount:123,type:"public.pdf",sha256:"test")
   try await a.appendAttachment(item,conversation:c.id,workspace:w.id); try await a.appendExchange(user:Message(role:.user,text:"Hello"),assistant:Message(role:.assistant,text:"World"),conversation:c.id,workspace:w.id)
   let snapshot=await a.cloudState(); let b=try MemoryStore(file:root.appendingPathComponent("b"),cipher:FixtureCipher()); try await b.restoreCloud(snapshot); let restored=await b.cloudState(); precondition(restored==snapshot); precondition(restored.conversations.first?.messages.first?.attachments==[item]);
   var privateChat=Conversation(workspaceID:w.id,title:"Local private");privateChat.localOnly=true; var bad=snapshot;bad.conversations.append(privateChat); do {try await b.restoreCloud(bad); fatalError("accepted local-only archive") } catch KelvinError.invalidResponse {} ; let after=await b.cloudState();precondition(after==snapshot)
   print("Cloud memory restore, attachment metadata, private archive rejection: 3 checks passed")
 }
}
