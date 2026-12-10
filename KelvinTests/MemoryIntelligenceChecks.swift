import Foundation
private struct TestCipher: DataCipher { func seal(_ data: Data) throws -> Data { data }; func open(_ data: Data) throws -> Data { data } }
@main struct MemoryIntelligenceChecks {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("db")
        let store = try MemoryStore(file: path, cipher: TestCipher())
        let w = try await store.createWorkspace("Personal"), other = try await store.createWorkspace("Other")
        let source = try await store.createConversation(workspace: w.id, title: "Device")
        let user = Message(role: .user, text: "Нет, айфон 13 минии, не обычный")
        try await store.appendExchange(user: user, assistant: Message(role:.assistant,text:"Понял"), conversation:source.id, workspace:w.id)
        let old = MemoryRecord(workspaceID:w.id,category:.decisions,text:"iPhone 13",shareWithModels:true)
        let related = MemoryRecord(workspaceID:w.id,category:.projects,text:"Kelvin testing",shareWithModels:true)
        let hidden = MemoryRecord(workspaceID:w.id,category:.projects,text:"PRIVATE_HIDDEN",shareWithModels:false)
        try await store.add(old,workspace:w.id); try await store.add(related,workspace:w.id); try await store.add(hidden,workspace:w.id)
        let permits: @Sendable (String) -> Bool = { PassCloudPrivacy.permits($0,secrets:["SECRET_MARKER"],maxBytes:32768) }
        let plan = try InfiniteContext.plan(input:user.text,history:[],memory:[old,related,hidden],related:[],language:"ru",permits:permits)
        let rank = try MemoryIntelligence.rankRequest(query:user.text,plan:plan)!
        precondition(!rank.prompt.contains("PRIVATE_HIDDEN") && !rank.prompt.contains(old.id.uuidString))
        let chosen = try MemoryIntelligence.ranked("{\"slots\":[0]}",request:rank)
        precondition(chosen.0 == [old] && chosen.1.isEmpty)
        for invalid in ["{\"slots\":[0,0]}","{\"slots\":[99]}","not JSON"] {
            do { _ = try MemoryIntelligence.ranked(invalid,request:rank); fatalError("invalid accepted") } catch {}
        }
        let request = try MemoryIntelligence.extractionRequest(user:user,plan:plan)!
        precondition(!request.prompt.contains("PRIVATE_HIDDEN") && !request.prompt.contains(old.id.uuidString))
        let raw = """
        {"proposals":[{"category":"decisions","text":"iPhone 13 mini","evidence":"айфон 13 минии","replaces":0,"related":[1]}]}
        """
        let proposals = try MemoryIntelligence.proposals(raw,request:request,user:user,conversation:source.id,workspace:w.id,permits:permits)
        precondition(proposals.count == 1 && proposals[0].supersedesID == old.id && !proposals[0].confirmed && !proposals[0].shareWithModels && proposals[0].sourceMessageID == user.id)
        for bad in [raw.replacingOccurrences(of:"айфон 13 минии",with:"invented evidence"),raw.replacingOccurrences(of:"iPhone 13 mini",with:"SECRET_MARKER"),raw.replacingOccurrences(of:"\"replaces\":0",with:"\"replaces\":99")] {
            do { _ = try MemoryIntelligence.proposals(bad,request:request,user:user,conversation:source.id,workspace:w.id,permits:permits); fatalError("invalid proposal accepted") } catch {}
        }
        let attachment = Message(role:.user,text:"protected",protectedAttachmentCount:1)
        let rejected = try MemoryIntelligence.extractionRequest(user:attachment,plan:plan); precondition(rejected == nil)
        try await store.addMemorySuggestions(proposals,workspace:w.id)
        let before = try await store.records(w.id); precondition(before.count == 4 && before.first(where:{$0.id==old.id})!.isCurrent)
        let pendingPlan = try await store.globalContext(workspace:w.id,current:nil,query:"device",history:[],useMemory:true,useRelated:false,language:"en",permits:permits)
        precondition(pendingPlan.memory.contains{$0.id==old.id} && !pendingPlan.memory.contains{$0.id==proposals[0].id})
        do { try await store.approveMemorySuggestion(proposals[0],workspace:other.id,text:"wrong",share:true); fatalError("foreign approval") } catch {}
        try await store.approveMemorySuggestion(proposals[0],workspace:w.id,text:"iPhone 13 mini",share:true)
        let after = try await store.records(w.id); precondition(after.first(where:{$0.id==old.id})!.supersededByID == proposals[0].id && !after.first(where:{$0.id==old.id})!.shareWithModels)
        let active = try await store.globalContext(workspace:w.id,current:nil,query:"device",history:[],useMemory:true,useRelated:false,language:"en",permits:permits)
        precondition(active.memory.contains{$0.id==proposals[0].id} && !active.memory.contains{$0.id==old.id})
        let snapshot = await store.cloudState(); precondition(snapshot.links?.contains(where:{$0.from==proposals[0].id && $0.to==related.id}) == true)
        let reopen = try MemoryStore(file:path,cipher:TestCipher()); let reopened = try await reopen.records(w.id); precondition(reopened == after)
        try await reopen.deleteConversation(source.id,workspace:w.id,forgetContext:true)
        let forgotten = try await reopen.records(w.id); precondition(!forgotten.contains{$0.id==proposals[0].id} && forgotten.first(where:{$0.id==old.id})!.isCurrent == false)
        let forgottenSnapshot = await reopen.cloudState(); precondition(forgottenSnapshot.links?.isEmpty == true)
        let staleSource = try await reopen.createConversation(workspace:w.id,title:"Correction")
        let second = Message(role:.user,text:"new plan"); try await reopen.appendExchange(user:second,assistant:Message(role:.assistant,text:"ok"),conversation:staleSource.id,workspace:w.id)
        var stale = MemoryRecord(workspaceID:w.id,category:.projects,text:"New project",source:"model-suggestion",confirmed:false)
        stale.sourceConversationIDs=[staleSource.id];stale.sourceMessageID=second.id;stale.supersedesID=related.id;stale.replacementUpdatedAt=related.updatedAt
        try await reopen.addMemorySuggestions([stale],workspace:w.id); try await reopen.edit(related.id,workspace:w.id,text:"Changed manually",confirmed:true,share:true)
        do { try await reopen.approveMemorySuggestion(stale,workspace:w.id,text:"New project",share:true); fatalError("stale replacement approved") } catch {}
        try await reopen.deleteConversation(staleSource.id,workspace:w.id,forgetContext:false)
        let remaining = try await reopen.records(w.id); precondition(!remaining.contains{$0.id==stale.id})
        print("Memory Intelligence: candidate bounds, model slot validation, evidence, no secret/private context, review, replacement, links, reopen, deletion, stale correction passed")
    }
}
