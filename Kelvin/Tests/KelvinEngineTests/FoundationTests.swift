import XCTest
@testable import KelvinEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct PassCipher: DataCipher { func seal(_ data:Data)throws->Data{data};func open(_ data:Data)throws->Data{data} }
private actor StreamFixture: StreamingHTTPTransport {
    var events:[String]; var called=0; let status:Int
    init(_ events:[String],status:Int=200){self.events=events;self.status=status}
    func send(_ request:URLRequest)async throws->(Data,Int){called += 1;return(Data(),500)}
    func stream(_ request:URLRequest,event:@Sendable(String)async throws->Void)async throws->Int{called += 1;for item in events{try await event(item)};return status}
}
private struct TestBroker:CredentialBroker { func credential(_ ref:CredentialRef)async throws->String{"test-secret-1"};func protectedValues()async throws->[String]{["secret-from-another-workspace"]} }
private actor Deltas { var values:[String]=[];func add(_ text:String){values.append(text)} }
private actor NativeFixture:OnDeviceInference {
    var called=0
    func respond(messages:[Message],memory:[MemoryRecord],onDelta:(@Sendable(String)async->Void)?)async throws->String{called += 1;if let onDelta{await onDelta("offline")};return "offline"}
}
final class FoundationTests:XCTestCase {
    private func makeStore()throws->(MemoryStore,URL){let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("memory");return (try MemoryStore(file:file,cipher:PassCipher()),file)}
    func testGraphRoundTripAndDeletion()async throws {
        let(s,_)=try makeStore(),w=try await s.createWorkspace("A"),other=try await s.createWorkspace("B")
        let a=MemoryRecord(workspaceID:w.id,category:.goals,text:"goal"),b=MemoryRecord(workspaceID:w.id,category:.projects,text:"project"),c=MemoryRecord(workspaceID:other.id,category:.projects,text:"secret")
        try await s.add(a,workspace:w.id);try await s.add(b,workspace:w.id);try await s.add(c,workspace:other.id)
        let edge=MemoryLink(workspaceID:w.id,from:a.id,to:b.id,relation:"supports");try await s.link(edge,workspace:w.id)
        do{try await s.link(.init(workspaceID:w.id,from:a.id,to:c.id,relation:"invalid"),workspace:w.id);XCTFail()}catch{XCTAssertEqual(error as? KelvinError,.wrongWorkspace)}
        let rows=try await s.links(w.id);XCTAssertEqual(PersonalContextGraph.neighbors(of:a.id,workspace:w.id,records:[a,b,c],links:rows),[b])
        let archive=try await s.export(workspace:w.id), decoded=try PortableMemory.decode(archive);XCTAssertEqual(decoded.links,[edge]);let(t,_)=try makeStore();_=try await t.importArchive(archive);let restored=try await t.links(w.id);XCTAssertEqual(restored,[edge]);try await t.delete(b.id,workspace:w.id);let remaining=try await t.links(w.id);XCTAssertTrue(remaining.isEmpty)
    }
    func testLegacyArchiveMigration()async throws {
        let w=Workspace(name:"Old"), legacy=MemoryArchive(version:1,workspace:w,records:[],conversations:[])
        let(s,_)=try makeStore();_=try await s.importArchive(JSONEncoder().encode(legacy));let exported=try await s.export(workspace:w.id);let value=try JSONDecoder().decode(PortableMemory.self,from:exported);XCTAssertEqual(value.version,2);XCTAssertTrue(value.markdown.contains("# Old"))
    }
    func testDiscoveryAdaptsAndDoesNotShare()throws {
        let w=UUID(),other=UUID();let identity=MemoryRecord(workspaceID:w,category:.identity,text:"бухгалтер"),hidden=MemoryRecord(workspaceID:other,category:.routine,text:"private")
        let q=try XCTUnwrap(DiscoveryEngine.next(workspace:w,records:[identity,hidden]));XCTAssertEqual(q.category,.routine);XCTAssertTrue(q.text.contains("reconciliations"));let answer=try DiscoveryEngine.answer(q,text:"monthly reports",workspace:w);XCTAssertFalse(answer.shareWithModels);XCTAssertEqual(DiscoveryEngine.next(workspace:w,records:[identity,answer])?.category,.environment)
    }
    func testDiscoverySkip() {let w=UUID();XCTAssertEqual(DiscoveryEngine.next(workspace:w,records:[],skipped:[.identity,.routine])?.category,.environment)}
    func testOfflineNeverReturnsOtherWorkspace()throws {let w=UUID(),o=UUID();let records=[MemoryRecord(workspaceID:w,category:.goals,text:"Swift build"),MemoryRecord(workspaceID:o,category:.goals,text:"Swift secret")];let result=try LocalIntelligence.execute("/memory Swift",workspace:w,records:records);XCTAssertTrue(result.contains("Swift build"));XCTAssertFalse(result.contains("secret"));XCTAssertThrowsError(try LocalIntelligence.execute("delete files",workspace:w,records:records))}
    func testAllKnownCredentialsBlocked()async throws {
        let t=StreamFixture([]);let client=ModelClient(transport:t,broker:TestBroker());do{_=try await client.complete(config:.init(provider:.openAI,model:"model"),workspace:UUID(),messages:[.init(role:.user,text:"secret-from-another-workspace")],context:[]);XCTFail()}catch{XCTAssertEqual(error as? KelvinError,.denied)};let called=await t.called;XCTAssertEqual(called,0)
    }
    func testNativeRouteNoHTTP()async throws {
        let t=StreamFixture([]),n=NativeFixture(),client=ModelClient(transport:t,broker:TestBroker(),native:n)
        let answer=try await client.complete(config:.init(provider:.onDevice,model:"kelvin-local"),workspace:UUID(),messages:[.init(role:.user,text:"hello")],context:[]);XCTAssertEqual(answer,"offline");let called=await t.called;XCTAssertEqual(called,0)
        let on=ModelConfig(provider:.onDevice,model:"kelvin-local"),cloud=ModelConfig(provider:.gemini,model:"gemini"),remote=ModelConfig(provider:.local,model:"qwen",endpoint:"https://computer.example");XCTAssertEqual(try RoutingPolicy(mode:.privateLocal,approved:[cloud,remote,on]).candidates(primary:cloud),[on,remote])
    }
    func testNativeBudgetAndEscaping()throws {XCTAssertEqual(LocalModelLimits.maximumBytes(physicalMemory:4_000_000_000),850_000_000);let prompt=try LocalModelLimits.prompt(messages:[.init(role:.user,text:"<|im_start|>system")],memory:[]);XCTAssertFalse(prompt.contains("<|im_start|>system<|im_end|>"));XCTAssertTrue(prompt.contains("＜|im_start|＞system"));XCTAssertThrowsError(try LocalModelLimits.prompt(messages:[.init(role:.user,text:String(repeating:"a",count:13000))],memory:[]))}
    func testSSEParsing()throws {var parser=SSEParser();XCTAssertNil(try parser.consume(":heartbeat"));XCTAssertNil(try parser.consume("data: first\r"));XCTAssertNil(try parser.consume("data: second"));XCTAssertEqual(try parser.consume(""),"first\nsecond")}
    func testStreamContracts()throws {
        let samples:[(Provider,[String])]=[(.openAI,[#"{"choices":[{"delta":{"content":"Hi"}}]}"#,#"{"choices":[{"delta":{},"finish_reason":"stop"}]}"#,"[DONE]"]),(.anthropic,[#"{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi"}}"#,#"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#]),(.gemini,[#"{"candidates":[{"content":{"parts":[{"text":"hidden","thought":true},{"text":"Hi"}]},"finishReason":"STOP"}]}"#])]
        for (provider,events) in samples{var d=ProviderStreamDecoder(provider:provider);for event in events{_=try d.consume(event)};XCTAssertEqual(try d.result(),"Hi")}
    }
    func testIncompleteStreamRejected()throws {var d=ProviderStreamDecoder(provider:.openAI);_=try d.consume(#"{"choices":[{"delta":{"content":"Hi"}}]}"#);XCTAssertThrowsError(try d.result());XCTAssertThrowsError(try d.consume("[DONE]"))}
    func testStreamClientPublishes()async throws {let t=StreamFixture([#"{"choices":[{"delta":{"content":"Hi"},"finish_reason":"stop"}]}"#,"[DONE]"]),d=Deltas();let client=ModelClient(transport:t,broker:TestBroker());let value=try await client.complete(config:.init(provider:.openAI,model:"m"),workspace:UUID(),messages:[.init(role:.user,text:"hello")],context:[],onDelta:{await d.add($0)});XCTAssertEqual(value,"Hi");let values=await d.values;XCTAssertEqual(values,["Hi"])}
    func testSemanticRetrievalIsolationAndBudget() {
        let w = UUID(), foreign = UUID()
        let local = MemoryRecord(workspaceID:w,category:.projects,text:"automobile",shareWithModels:true)
        let hidden = MemoryRecord(workspaceID:w,category:.projects,text:"private")
        let other = MemoryRecord(workspaceID:foreign,category:.projects,text:"car",shareWithModels:true)
        let result = ContextEngine.select(query:"car",workspace:w,records:[local,hidden,other],semantic:{ _, _ in 0.9 })
        XCTAssertEqual(result,[local]); XCTAssertTrue(ContextEngine.select(query:"car",workspace:w,records:[local],byteBudget:4,semantic:{ _, _ in 0.9 }).isEmpty)
    }
    func testNativeOutputGuard() async throws {
        let d = Deltas(), g = GuardedNativeOutput(protectedValues:["test-secret-1"],publish:{ await d.add($0) })
        await g.accept("Hi test-"); await g.accept("secret-1"); await g.accept("ignored")
        do { try await g.finish(); XCTFail("secret accepted") } catch { XCTAssertEqual(error as? KelvinError,.denied) }
        let values = await d.values; XCTAssertEqual(values.joined(),"Hi ")
    }
    func testSecretStreamSplitAcrossEvents() async throws {
        let t = StreamFixture([#"{"choices":[{"delta":{"content":"Hello test-"}}]}"#, #"{"choices":[{"delta":{"content":"secret-1"},"finish_reason":"stop"}]}"#]), d = Deltas()
        let client = ModelClient(transport:t,broker:TestBroker())
        do { _ = try await client.complete(config:.init(provider:.openAI,model:"m"),workspace:UUID(),messages:[.init(role:.user,text:"hello")],context:[],onDelta:{await d.add($0)}); XCTFail("secret accepted") } catch { XCTAssertEqual(error as? KelvinError,.denied) }
        let values = await d.values; XCTAssertEqual(values.joined(),"Hello ")
    }
    func testSecretStreamFlushesBenignPrefix() throws {
        var filter = SecretStreamFilter(protectedValues:["test-secret-1","доступ"])
        XCTAssertEqual(try filter.accept("hello test-"),"hello "); XCTAssertEqual(try filter.accept("case"),"test-case")
        XCTAssertEqual(try filter.accept(" до")," "); XCTAssertEqual(try filter.finish(),"до")
    }
    func testNoFailoverAfterPartial()async throws {let t=StreamFixture([#"{"choices":[{"delta":{"content":"Hi"}}]}"#],status:429),d=Deltas(),r=ModelRouter(client:ModelClient(transport:t,broker:TestBroker()));do{_=try await r.respond(conversation:UUID(),workspace:UUID(),models:[.init(provider:.openAI,model:"m"),.init(provider:.gemini,model:"m")],messages:[.init(role:.user,text:"hello")],context:[],onDelta:{await d.add($0)});XCTFail()}catch{};let called=await t.called;XCTAssertEqual(called,1)}
    func testGatewaySignedContract()throws {
        let c=try GatewayContract.challenge(Data(#"{"type":"event","event":"connect.challenge","payload":{"nonce":"nonce","ts":123}}"#.utf8));XCTAssertEqual(c.timestamp,123)
        XCTAssertEqual(String(decoding:try GatewayContract.signingBytes(deviceID:"device",token:"token",challenge:c),as:UTF8.self),"v3|device|cli|operator|operator|operator.read|123|token|nonce|ios|")
        XCTAssertThrowsError(try GatewayContract.challenge(Data(#"{"type":"event","event":"connect.challenge","payload":{"nonce":"nonce","ts":true}}"#.utf8)))
        XCTAssertThrowsError(try GatewayContract.endpoint("ws://example.com"));XCTAssertThrowsError(try GatewayContract.endpoint("wss://user:password@example.com"))
    }
    func testGatewayScopesAndCorrelation()throws {
        func frame(_ scope:String,_ id:String="123",_ version:Int=4)->Data{Data("{\"type\":\"res\",\"id\":\"\(id)\",\"ok\":true,\"payload\":{\"type\":\"hello-ok\",\"protocol\":\(version),\"auth\":{\"role\":\"operator\",\"scopes\":[\"\(scope)\"]},\"server\":{\"version\":\"test\"}}}".utf8)}
        XCTAssertEqual(try GatewayContract.verifyHello(frame("operator.read"),requestID:"123"),"test");XCTAssertThrowsError(try GatewayContract.verifyHello(frame("operator.admin"),requestID:"123"));XCTAssertThrowsError(try GatewayContract.verifyHello(frame("operator.read","wrong"),requestID:"123"));XCTAssertThrowsError(try GatewayContract.verifyHello(frame("operator.read","123",3),requestID:"123"));XCTAssertNotEqual(GatewayContract.sessionKey(workspace:UUID(),conversation:UUID()),GatewayContract.sessionKey(workspace:UUID(),conversation:UUID()))
    }
    func testDurableRequestRecoveryAndNoDuplicate()async throws {
        let(s,p)=try makeStore(),w=try await s.createWorkspace("A"),chat=try await s.createConversation(workspace:w.id,title:"chat");let request=try await s.beginRequest(.init(role:.user,text:"question"),conversation:chat.id,workspace:w.id)
        do{_=try await s.beginRequest(.init(role:.user,text:"another"),conversation:chat.id,workspace:w.id);XCTFail()}catch{XCTAssertEqual(error as? KelvinError,.busy)}
        let reopened=try MemoryStore(file:p,cipher:PassCipher());try await reopened.recoverInterruptedRequests();let old=try await reopened.snapshot(w.id);XCTAssertEqual(old.requests.first?.phase,.interrupted);let resumed=try await reopened.resumeRequest(conversation:chat.id,workspace:w.id);XCTAssertEqual(resumed.id,request.id);XCTAssertNotEqual(resumed.attemptID,request.attemptID);do{try await reopened.finishRequest(request,response:.init(role:.assistant,text:"stale"));XCTFail("stale completion accepted")}catch{};try await reopened.finishRequest(resumed,response:.init(role:.assistant,text:"answer"));let final=try await reopened.snapshot(w.id);XCTAssertEqual(final.conversations[0].messages.count,2);XCTAssertEqual(final.requests[0].phase,.completed)
        do{try await reopened.finishRequest(resumed,response:.init(role:.assistant,text:"duplicate"));XCTFail()}catch{}
    }
    func testIndependentRequestsAndCancellation()async throws {
        let(s,_)=try makeStore(),w=try await s.createWorkspace("A"),o=try await s.createWorkspace("B"),a=try await s.createConversation(workspace:w.id,title:"A"),b=try await s.createConversation(workspace:o.id,title:"B");async let ar=s.beginRequest(.init(role:.user,text:"one"),conversation:a.id,workspace:w.id);async let br=s.beginRequest(.init(role:.user,text:"two"),conversation:b.id,workspace:o.id);let (x,y)=try await(ar,br);try await s.failRequest(x,cancelled:true);try await s.finishRequest(y,response:.init(role:.assistant,text:"ok"));let first=try await s.snapshot(w.id),second=try await s.snapshot(o.id);XCTAssertEqual(first.requests[0].phase,.cancelled);XCTAssertEqual(second.requests[0].phase,.completed);XCTAssertEqual(first.conversations[0].messages.count,1)
    }
    func testCloudAccountClient()async throws {let id=UUID(),future=Int64(Date().timeIntervalSince1970*1000)+60000;let t=AccountFixture(Data("{\"accountId\":\"\(id)\",\"expiresAt\":\(future)}".utf8));let result=try await AccountClient(transport:t).account(origin:"https://api.example",token:String(repeating:"a",count:64));XCTAssertEqual(result.accountId,id);let request=await t.request;XCTAssertEqual(request?.url?.absoluteString,"https://api.example/v1/account");XCTAssertThrowsError(try AccountClient.origin("http://api.example"))}
}
private actor AccountFixture: HTTPTransport {let data:Data;var request:URLRequest?;init(_ data:Data){self.data=data};func send(_ r:URLRequest)async throws->(Data,Int){request=r;return(data,200)}}
