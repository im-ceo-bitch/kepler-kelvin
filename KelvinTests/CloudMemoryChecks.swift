import Foundation
private struct FixtureCipher: DataCipher { func seal(_ data: Data) throws -> Data { data }; func open(_ data: Data) throws -> Data { data } }
@main struct CloudMemoryChecks {
 static func main() async throws {
   let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true); defer {try? FileManager.default.removeItem(at:root)}
   let a=try MemoryStore(file:root.appendingPathComponent("a"),cipher:FixtureCipher()); let w=try await a.createWorkspace("Personal"); let c=try await a.createConversation(workspace:w.id,title:"Chat"); let item=KelvinAttachment(name:"test.pdf",byteCount:123,type:"public.pdf",sha256:"test")
   try await a.appendAttachment(item,conversation:c.id,workspace:w.id); try await a.appendExchange(user:Message(role:.user,text:"Hello"),assistant:Message(role:.assistant,text:"World"),conversation:c.id,workspace:w.id)
   let snapshot=await a.cloudState(); let b=try MemoryStore(file:root.appendingPathComponent("b"),cipher:FixtureCipher()); try await b.restoreCloud(snapshot); let restored=await b.cloudState(); precondition(restored==snapshot); precondition(restored.conversations.first?.messages.first?.attachments==[item]);
   var privateChat=Conversation(workspaceID:w.id,title:"Local private");privateChat.localOnly=true; var bad=snapshot;bad.conversations.append(privateChat); do {try await b.restoreCloud(bad); fatalError("accepted local-only archive") } catch KelvinError.invalidResponse {} ; let after=await b.cloudState();precondition(after==snapshot)
   let card = UUID(), normal = Message(role: .user, text: "Пароль от iPhone 13 мини", protectedAttachmentCount: 1), reply = Message(role: .assistant, text: "Сохранено", vaultCardIDs: [card])
   let protectedChat = try await a.appendVaultExchange(user: normal, assistant: reply, conversation: nil, workspace: w.id, privateChat: false)
   let reopened = try MemoryStore(file:root.appendingPathComponent("a"),cipher:FixtureCipher()); let stored = try await reopened.conversations(w.id)
   precondition(stored.first(where: { $0.id == protectedChat })?.messages == [normal,reply])
   let searchReply = Message(role: .assistant, text: "Найдено", vaultCardIDs: [card])
   _ = try await a.appendVaultExchange(user: Message(role: .user,text:"Дай тот код"), assistant: searchReply, conversation: protectedChat, workspace: w.id, privateChat: false)
   let privateID = try await a.appendVaultExchange(user: Message(role: .user,text:"Найди в сейфе"), assistant: Message(role: .assistant,text:"Найдено",vaultCardIDs:[card]), conversation: nil, workspace: w.id, privateChat: true)
   let cloudWithCards = await a.cloudState(); precondition(!cloudWithCards.conversations.contains { $0.id == privateID }); precondition(cloudWithCards.conversations.first(where: { $0.id == protectedChat })?.messages.last?.vaultCardIDs == [card])
   try await b.restoreCloud(cloudWithCards); let cloudRestored = await b.cloudState(); precondition(cloudRestored == cloudWithCards)
   let reopenedAgain = try MemoryStore(file:root.appendingPathComponent("a"),cipher:FixtureCipher()); let privateStored = try await reopenedAgain.conversations(w.id); precondition(privateStored.contains { $0.id == privateID && $0.localOnly == true })
   do { _ = try await a.appendVaultExchange(user: Message(role: .user,text:"Bad",protectedAttachmentCount:13),assistant:reply,conversation:nil,workspace:w.id,privateChat:false); fatalError("invalid attachment count accepted") } catch KelvinError.invalidInput {}
   print("Protected transcript reload, sync, local Vault transcript and invalid count: 6 checks passed")
   print("Cloud memory restore, attachment metadata, private archive rejection: 3 checks passed")
 }
}
