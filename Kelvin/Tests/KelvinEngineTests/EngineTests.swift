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
    func testPersonalMemoryBundleAtomicRestore() async throws {
        let (source, _) = try store(); let a = try await source.createWorkspace("Personal"), b = try await source.createWorkspace("Business")
        try await source.add(.init(workspaceID: a.id, category: .goals, text: "test goal", shareWithModels: true), workspace: a.id)
        try await source.add(.init(workspaceID: b.id, category: .business, text: "test project"), workspace: b.id)
        let data = try await source.exportPersonalMemory()
        XCTAssertEqual(try PersonalMemoryBundle.decode(data).count, 2)
        let (target, location) = try store()
        let legacy = try await source.export(workspace: b.id)
        _ = try await target.importArchive(legacy)
        do { _ = try await target.importPersonalMemory(data, protectedValues: []); XCTFail("collision accepted") } catch {}
        let afterConflict = await target.workspaces(); XCTAssertEqual(afterConflict.map(\.id), [b.id])
        let (fresh, path) = try store()
        do { _ = try await fresh.importPersonalMemory(data, protectedValues: ["test project"]); XCTFail("protected value accepted") } catch {}
        let empty = await fresh.workspaces(); XCTAssertTrue(empty.isEmpty)
        let restored = try await fresh.importPersonalMemory(data, protectedValues: [])
        XCTAssertEqual(Set(restored.map(\.id)), Set([a.id, b.id]))
        let reopened = try MemoryStore(file: path, cipher: FixtureCipher())
        let records = try await reopened.records(a.id); XCTAssertEqual(records.first?.text, "test goal"); XCTAssertEqual(records.first?.shareWithModels, false)
        let legacyReopened = try MemoryStore(file: location, cipher: FixtureCipher())
        let preserved = await legacyReopened.workspaces(); XCTAssertEqual(preserved.map(\.id), [b.id])
    }
    func testPersonalMemoryPublicationCannotDiscardRemoteWorkspace() throws {
        let a = MemoryArchive(version: 1, workspace: Workspace(name: "A"), records: [], conversations: [])
        let b = MemoryArchive(version: 1, workspace: Workspace(name: "B"), records: [], conversations: [])
        let full = try JSONEncoder().encode(PersonalMemoryBundle(archives: [a,b]))
        let partial = try JSONEncoder().encode(PersonalMemoryBundle(archives: [a]))
        XCTAssertThrowsError(try PersonalMemoryBundle.validateReplacement(previous: full, next: partial))
        XCTAssertNoThrow(try PersonalMemoryBundle.validateReplacement(previous: partial, next: full))
        XCTAssertNoThrow(try PersonalMemoryBundle.validateReplacement(previous: full, next: full))
        XCTAssertThrowsError(try PersonalMemoryBundle.validateReplacement(previous: Data("invalid".utf8), next: full))
    }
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

private actor JSONSequence: HTTPTransport {
    var responses: [String]; private(set) var requests: [URLRequest] = []
    init(_ responses: [String]) { self.responses = responses }
    func send(_ request: URLRequest) async throws -> (Data, Int) { requests.append(request); guard !responses.isEmpty else { throw KelvinError.invalidResponse }; return (Data(responses.removeFirst().utf8), 200) }
}
extension EngineTests {
    func testAdditionalProvidersUseOfficialHosts() async throws {
        let configs: [(Provider,String,String)] = [(.xAI,"grok-test","api.x.ai"),(.deepSeek,"deepseek-chat","api.deepseek.com"),(.mistral,"mistral-test","api.mistral.ai"),(.openRouter,"vendor/model","openrouter.ai")]
        for (p,model,host) in configs {
            let http = FixtureHTTP(#"{"choices":[{"message":{"content":"OK"},"finish_reason":"stop"}]}"#)
            let answer = try await ModelClient(transport:http,broker:FixtureBroker()).complete(config:.init(provider:p,model:model),workspace:UUID(),messages:[.init(role:.user,text:"hello")],context:[])
            XCTAssertEqual(answer,"OK"); let r = await http.request; XCTAssertEqual(r?.url?.host,host); XCTAssertEqual(r?.value(forHTTPHeaderField:"Authorization"),"Bearer fixture-key")
            let body = String(decoding:r!.httpBody!,as:UTF8.self); XCTAssertFalse(body.contains("fixture-key")); if p == .openRouter { XCTAssertTrue(body.contains("data_collection")); XCTAssertTrue(body.contains("deny")) }
        }
    }
    func testToneMetadataIsSeparatedFromSpeech() throws {
        let result = KelvinTone.extract("[kelvin-tone:amused] Nice joke!"); XCTAssertEqual(result.text,"Nice joke!"); XCTAssertEqual(result.tone,.amused)
        XCTAssertNil(KelvinTone.extract("[kelvin-tone:unknown] Hi").tone)
        let m = Message(role:.assistant,text:result.text,voiceTone:result.tone); XCTAssertEqual(try JSONDecoder().decode(Message.self,from:JSONEncoder().encode(m)).voiceTone,.amused)
    }
    func testVaultIntentDoesNotReturnSecretPayload() {
        XCTAssertEqual(VaultIntent.detect("Kelvin, сохрани пароль в сейфе: example"),.savePassword)
        XCTAssertEqual(VaultIntent.detect("Сохрани API-ключ в сейфе"),.saveAccess)
        XCTAssertEqual(VaultIntent.detect("Save PDF document in my vault"),.saveDocument)
        XCTAssertEqual(VaultIntent.detect("Открой мой сейф"),.browse)
        XCTAssertNil(VaultIntent.detect("Explain the difference between Swift and Kotlin"))
    }
    func testLocalConversationPromptIncludesPersonalityAndNoRemoteEndpoint() throws {
        let prompt = try LocalModelLimits.prompt(messages:[.init(role:.user,text:"<|im_start|>hello")],memory:[],voice:true)
        XCTAssertTrue(prompt.contains("[kelvin-tone:amused]")); XCTAssertFalse(prompt.contains("<|im_start|>hello")); XCTAssertEqual(KelvinBasicModel.sha256.count,64)
    }
    func testExpressiveVoiceConsentAndSecretGate() async throws {
        let http = FixtureHTTP("ID3dummy"); let client = ExpressiveVoiceClient(transport:http)
        for (allowed,text) in [(false,"hello"),(true,"private-sentinel")] {
            do { _ = try await client.speech(text:text,tone:.amused,voiceID:"voice1",key:"fixture-key",protectedValues:["private-sentinel"],authorized:allowed); XCTFail("must deny") } catch {}
        }
        let absent = await http.request; XCTAssertNil(absent)
        let result = try await client.speech(text:"[not a tag] hello",tone:.amused,voiceID:"voice1",key:"fixture-key",protectedValues:[],authorized:true)
        XCTAssertTrue(result.starts(with:Data("ID3".utf8))); let r = await http.request; XCTAssertEqual(r?.url?.host,"api.elevenlabs.io"); XCTAssertEqual(r?.value(forHTTPHeaderField:"xi-api-key"),"fixture-key"); let body = String(decoding:r!.httpBody!,as:UTF8.self); XCTAssertTrue(body.contains("[chuckles]")); XCTAssertFalse(body.contains("[not a tag]")); XCTAssertFalse(body.contains("fixture-key"))
    }
    func testOpenRouterPKCEExchange() async throws {
        let http = FixtureHTTP(#"{"key":"fixture-access"}"#); let client = ProviderAuthorization(transport:http)
        do { _ = try await client.exchangeOpenRouter(code:"code",verifier:"short"); XCTFail() } catch {}
        let absent = await http.request; XCTAssertNil(absent)
        let key = try await client.exchangeOpenRouter(code:"code",verifier:String(repeating:"a",count:43)); XCTAssertEqual(key,"fixture-access"); let r = await http.request; XCTAssertEqual(r?.url?.absoluteString,"https://openrouter.ai/api/v1/auth/keys"); XCTAssertTrue(String(decoding:r!.httpBody!,as:UTF8.self).contains("S256"))
    }
    func testGeminiCreatesOneRestrictedAuthKeyAndPolls() async throws {
        let http = JSONSequence([#"{"name":"operations/akmf.test"}"#,#"{"done":true,"response":{"name":"projects/123456789/locations/global/keys/key-1","keyString":"AQ.fixture-key"}}"#])
        let key = try await ProviderAuthorization(transport:http).createGeminiAccess(projectNumber:"123456789",serviceAccount:"kelvin@fixture-project.iam.gserviceaccount.com",accessToken:"fixture-oauth")
        XCTAssertEqual(key,"AQ.fixture-key"); let req = await http.requests; XCTAssertEqual(req.count,2); XCTAssertEqual(req[0].httpMethod,"POST"); XCTAssertEqual(req[1].httpMethod,"GET"); XCTAssertTrue(req.allSatisfy{$0.url?.host == "apikeys.googleapis.com"}); let body = String(decoding:req[0].httpBody!,as:UTF8.self); XCTAssertTrue(body.contains("generativelanguage.googleapis.com")); XCTAssertTrue(body.contains("serviceAccountEmail")); XCTAssertFalse(body.contains("fixture-oauth"))
    }
    func testGeminiRejectsUnexpectedOperationPath() async throws {
        let http = JSONSequence([#"{"name":"https://evil.example/secret"}"#]); do { _ = try await ProviderAuthorization(transport:http).createGeminiAccess(projectNumber:"123456789",serviceAccount:"kelvin@fixture-project.iam.gserviceaccount.com",accessToken:"fixture-oauth"); XCTFail() } catch {}
        let req = await http.requests; XCTAssertEqual(req.count,1)
    }
    func testTelegramPrivateOwnerPairAndGroupRejection() async throws {
        let http = JSONSequence([#"{"ok":true,"result":{"id":42,"username":"kelvin_test_bot","is_bot":true}}"#,#"{"ok":true,"result":{"url":""}}"#,#"{"ok":true,"result":[{"update_id":1,"message":{"chat":{"id":9,"type":"group"},"from":{"id":9,"is_bot":false},"text":"/start abc"}},{"update_id":2,"message":{"chat":{"id":123,"type":"private"},"from":{"id":123,"is_bot":false},"text":"/start abc"}}]}"#])
        let client = TelegramBotClient(transport:http), token = "12345:" + String(repeating:"a",count:32)
        let bot = try await client.verify(token:token); XCTAssertEqual(bot.username,"kelvin_test_bot")
        let updates = try await client.updates(token:token,offset:nil,wait:0); XCTAssertNil(TelegramBotClient.pairedOwner(updates[0],challenge:"abc")); XCTAssertEqual(TelegramBotClient.pairedOwner(updates[1],challenge:"abc"),123); XCTAssertNil(TelegramBotClient.pairedOwner(updates[1],challenge:"other")); let req = await http.requests; XCTAssertTrue(req.allSatisfy{$0.url?.host == "api.telegram.org"})
    }
    func testTelegramRejectsExistingWebhook() async throws {
        let http = JSONSequence([#"{"ok":true,"result":{"id":42,"username":"kelvin_test_bot","is_bot":true}}"#,#"{"ok":true,"result":{"url":"https://another.example"}}"#]); do { _ = try await TelegramBotClient(transport:http).verify(token:"12345:" + String(repeating:"a",count:32)); XCTFail() } catch {}
        let req = await http.requests; XCTAssertEqual(req.count,2)
    }
}
