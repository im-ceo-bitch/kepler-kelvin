import XCTest
@testable import KelvinEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
// Test-only reversible cipher. Never included in application target.
private struct FixtureCipher: DataCipher {func seal(_ d:Data)throws->Data {Data(d.map{$0 ^ 0xA5})}; func open(_ d:Data)throws->Data {try seal(d)}}
private struct FixtureBroker: CredentialBroker {func credential(_ ref:CredentialRef) async throws -> String {"fixture-key"}}
private actor FixtureHTTP: HTTPTransport {
    let reply: String; let status: Int; var request: URLRequest?
    init(_ reply:String,status:Int=200){self.reply=reply;self.status=status}
    func send(_ request:URLRequest)async throws->(Data,Int){self.request=request;return(Data(reply.utf8),status)}
}
final class EngineTests:XCTestCase {
    func store() throws -> (MemoryStore,URL) {let p=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("store");return(try MemoryStore(file:p,cipher:FixtureCipher()),p)}
    func testWorkspaceIsolation() async throws {let(s,_)=try store();let a=try await s.createWorkspace("A"),b=try await s.createWorkspace("B");let r=MemoryRecord(workspaceID:a.id,category:.business,text:"private");try await s.add(r,workspace:a.id);let rows=try await s.records(b.id);XCTAssertTrue(rows.isEmpty);do{try await s.add(r,workspace:b.id);XCTFail()}catch{XCTAssertEqual(error as? KelvinError,.wrongWorkspace)};do{try await s.delete(r.id,workspace:b.id);XCTFail()}catch{XCTAssertEqual(error as? KelvinError,.missingRecord)}}
    func testPersistenceRevision()async throws{let(s,p)=try store();let w=try await s.createWorkspace("Personal");let r=MemoryRecord(workspaceID:w.id,category:.goals,text:"old");try await s.add(r,workspace:w.id);try await s.edit(r.id,workspace:w.id,text:"new",confirmed:true,share:false);let reopened=try MemoryStore(file:p,cipher:FixtureCipher());let records=try await reopened.records(w.id);XCTAssertEqual(records.first?.text,"new");XCTAssertEqual(records.first?.revisions.first?.text,"old");try await reopened.delete(r.id,workspace:w.id);let remaining=try await reopened.records(w.id);XCTAssertTrue(remaining.isEmpty)}
    func testArchiveImportAndConsentReset()async throws{let(s,_)=try store();let w=try await s.createWorkspace("A");try await s.add(.init(workspaceID:w.id,category:.goals,text:"goal",shareWithModels:true),workspace:w.id);let c=try await s.createConversation(workspace:w.id,title:"Chat");try await s.append(.init(role:.user,text:"hello"),conversation:c.id,workspace:w.id);let data=try await s.export(workspace:w.id);let(t,_)=try store();let restored=try await t.importArchive(data);XCTAssertEqual(restored.id,w.id);let records=try await t.records(w.id);XCTAssertFalse(records[0].shareWithModels);let chats=try await t.conversations(w.id);XCTAssertEqual(chats[0].messages[0].text,"hello");do{_ = try await t.importArchive(data);XCTFail()}catch{}}
    func testContext() {let a=UUID(),b=UUID();let good=MemoryRecord(workspaceID:a,category:.goals,text:"Swift project",shareWithModels:true);let other=MemoryRecord(workspaceID:b,category:.goals,text:"Swift secret",shareWithModels:true);let unconfirmed=MemoryRecord(workspaceID:a,category:.goals,text:"Swift guess",confirmed:false,shareWithModels:true);let privateRecord=MemoryRecord(workspaceID:a,category:.goals,text:"Swift private");XCTAssertEqual(ContextEngine.select(query:"Swift",workspace:a,records:[good,other,unconfirmed,privateRecord]),[good]);XCTAssertTrue(ContextEngine.select(query:"Swift",workspace:a,records:[good],byteBudget:1).isEmpty)}
    func testThreeProviderContracts()async throws {let w=UUID();let fixtures:[(Provider,String,String,String)]=[(.openAI,"api.openai.com","Authorization",#"{"choices":[{"message":{"content":"OK"}}]}"#),(.anthropic,"api.anthropic.com","x-api-key",#"{"content":[{"type":"text","text":"OK"}]}"#),(.gemini,"generativelanguage.googleapis.com","x-goog-api-key",#"{"candidates":[{"content":{"parts":[{"text":"OK"}]}}]}"#)];for(p,host,header,response) in fixtures{let transport=FixtureHTTP(response);let client=ModelClient(transport:transport,broker:FixtureBroker());let result=try await client.complete(config:.init(provider:p,model:"test-model"),workspace:w,messages:[.init(role:.user,text:"hello")],context:[.init(workspaceID:w,category:.goals,text:"hello private")]);XCTAssertEqual(result,"OK");let req=await transport.request;XCTAssertEqual(req?.url?.host,host);XCTAssertNotNil(req?.value(forHTTPHeaderField:header));let body=String(decoding:req!.httpBody!,as:UTF8.self);XCTAssertFalse(body.contains("fixture-key"));XCTAssertFalse(body.contains("hello private"))}}
    func testHTTPFailure()async throws{let t=FixtureHTTP("secret provider error",status:429);let c=ModelClient(transport:t,broker:FixtureBroker());do{_ = try await c.complete(config:.init(provider:.openAI,model:"test"),workspace:UUID(),messages:[.init(role:.user,text:"hello")],context:[]);XCTFail()}catch{XCTAssertEqual(error as? KelvinError,.http(429))}}
    func testCancellationBeforeNetwork()async throws{let t=FixtureHTTP("{}");let c=ModelClient(transport:t,broker:FixtureBroker());let task=Task {try await Task.sleep(nanoseconds:100_000_000);return try await c.complete(config:.init(provider:.openAI,model:"test"),workspace:UUID(),messages:[.init(role:.user,text:"hello")],context:[])};task.cancel();do{_ = try await task.value;XCTFail()}catch is CancellationError{};let req=await t.request;XCTAssertNil(req)}
    func testWrongConversation()async throws{let(s,_)=try store();let a=try await s.createWorkspace("A"),b=try await s.createWorkspace("B");let c=try await s.createConversation(workspace:a.id,title:"chat");do{try await s.append(.init(role:.user,text:"secret"),conversation:c.id,workspace:b.id);XCTFail()}catch{XCTAssertEqual(error as? KelvinError,.missingRecord)}}
}

private actor SequenceHTTP: HTTPTransport {
    var statuses: [Int]; var hosts: [String] = []
    init(_ statuses: [Int]) { self.statuses = statuses }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        hosts.append(request.url?.host ?? ""); let status = statuses.removeFirst()
        return (Data(#"{"choices":[{"message":{"content":"OK"},"finish_reason":"stop"}]}"#.utf8), status)
    }
}
extension EngineTests {
    func testLocalHTTPSContract() async throws {
        let t = FixtureHTTP(#"{"choices":[{"message":{"content":"local"},"finish_reason":"stop"}]}"#)
        let result = try await ModelClient(transport:t,broker:FixtureBroker()).complete(config:.init(provider:.local,model:"qwen",endpoint:"https://personal.example:8443"),workspace:UUID(),messages:[.init(role:.user,text:"hello")],context:[])
        XCTAssertEqual(result,"local"); let req=await t.request; XCTAssertEqual(req?.url?.absoluteString,"https://personal.example:8443/v1/chat/completions")
    }
    func testInsecureLocalEndpointDenied() async throws {
        let t=FixtureHTTP("{}")
        do { _ = try await ModelClient(transport:t,broker:FixtureBroker()).complete(config:.init(provider:.local,model:"qwen",endpoint:"http://personal.example"),workspace:UUID(),messages:[.init(role:.user,text:"hello")],context:[]); XCTFail() } catch { XCTAssertEqual(error as? KelvinError,.invalidInput) }
        let req=await t.request; XCTAssertNil(req)
    }
    func testAdaptiveAndPrivatePolicy() throws {
        let cloud=ModelConfig(provider:.openAI,model:"gpt"), local=ModelConfig(provider:.local,model:"qwen",endpoint:"https://personal.example"), unauthorized=ModelConfig(provider:.anthropic,model:"claude")
        XCTAssertEqual(try RoutingPolicy(mode:.adaptive,approved:[cloud,local]).candidates(primary:unauthorized),[local,cloud])
        XCTAssertEqual(try RoutingPolicy(mode:.privateLocal,approved:[cloud,local]).candidates(primary:cloud),[local])
        XCTAssertThrowsError(try RoutingPolicy(mode:.privateLocal,approved:[cloud]).candidates(primary:cloud))
        let workspace = UUID(); XCTAssertNotEqual(CredentialRef(workspace:workspace,provider:.local,endpoint:"https://a.example"),CredentialRef(workspace:workspace,provider:.local,endpoint:"https://b.example"))
    }
    func testQuotaFailoverAndCooldown() async throws {
        let t=SequenceHTTP([429,200,200]); let router=ModelRouter(client:ModelClient(transport:t,broker:FixtureBroker())); let workspace=UUID(); let models=[ModelConfig(provider:.openAI,model:"gpt"),ModelConfig(provider:.local,model:"qwen",endpoint:"https://personal.example")]
        for _ in 0..<2 { let answer=try await router.respond(conversation:UUID(),workspace:workspace,models:models,messages:[.init(role:.user,text:"hello")],context:[]); XCTAssertEqual(answer,"OK") }
        let hosts=await t.hosts; XCTAssertEqual(hosts,["api.openai.com","personal.example","personal.example"])
    }
    func testKnownCredentialBlockedInContext() async throws {
        let t=FixtureHTTP("{}"); let client=ModelClient(transport:t,broker:FixtureBroker())
        do { _ = try await client.complete(config:.init(provider:.openAI,model:"gpt"),workspace:UUID(),messages:[.init(role:.user,text:"my fixture-key")],context:[]); XCTFail() } catch { XCTAssertEqual(error as? KelvinError,.denied) }
        let req=await t.request; XCTAssertNil(req)
    }
    func testHistoryBudget() throws {
        let pair=[Message(role:.user,text:"old"),Message(role:.assistant,text:"response")], last=Message(role:.user,text:"new")
        XCTAssertEqual(try ContextEngine.history(pair+[last],byteBudget:4),[last]); XCTAssertEqual(try ContextEngine.history(pair+[last],byteBudget:20),pair+[last]); XCTAssertThrowsError(try ContextEngine.history([last],byteBudget:1))
    }
    func testDuplicateMessagesRejected() async throws {
        let(s,_)=try store(); let w=try await s.createWorkspace("A"),c=try await s.createConversation(workspace:w.id,title:"A");let m=Message(role:.user,text:"hello");try await s.append(m,conversation:c.id,workspace:w.id)
        do {try await s.append(m,conversation:c.id,workspace:w.id); XCTFail()} catch { XCTAssertEqual(error as? KelvinError,.invalidInput) }
    }
    func testTruncatedAnswerRejected() async throws {
        let t=FixtureHTTP(#"{"choices":[{"message":{"content":"partial"},"finish_reason":"length"}]}"#)
        do { _ = try await ModelClient(transport:t,broker:FixtureBroker()).complete(config:.init(provider:.openAI,model:"gpt"),workspace:UUID(),messages:[.init(role:.user,text:"hello")],context:[]); XCTFail() } catch { XCTAssertEqual(error as? KelvinError,.invalidResponse) }
    }
}
