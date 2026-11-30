import XCTest
@testable import KelvinEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct LearningCipher: DataCipher {
    func seal(_ data: Data) throws -> Data { Data(data.map { $0 ^ 0x9D }) }
    func open(_ data: Data) throws -> Data { try seal(data) }
}
private struct LearningBroker: CredentialBroker { func credential(_ ref: CredentialRef) async throws -> String { "test-credential" } }
private actor LearningTransport: HTTPTransport {
    var bodies: [String] = []
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        bodies.append(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
        let host = request.url?.host ?? ""
        if host.contains("anthropic") { return (Data(#"{"content":[{"type":"text","text":"OK"}]}"#.utf8), 200) }
        if host.contains("googleapis") { return (Data(#"{"candidates":[{"content":{"parts":[{"text":"OK"}]}}]}"#.utf8), 200) }
        return (Data(#"{"choices":[{"message":{"content":"OK"}}]}"#.utf8), 200)
    }
}
final class UnderstandingIntegrationTests: XCTestCase {
    private func fixture() throws -> (MemoryStore, URL) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("memory")
        addTeardownBlock { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
        return (try MemoryStore(file: path, cipher: LearningCipher()), path)
    }
    private func turn(_ store: MemoryStore, _ workspace: UUID, _ chat: UUID, _ text: String, enabled: Bool = true) async throws -> ConversationRequest {
        let r = try await store.beginRequest(.init(role: .user, text: text), conversation: chat, workspace: workspace, learningEnabled: enabled)
        try await store.finishRequest(r, response: .init(role: .assistant, text: "My name is not a user assertion"))
        return r
    }
    func testCommittedConversationReviewAndProviderSwitch() async throws {
        let (store, path) = try fixture(), w = try await store.createWorkspace("Personal"), c = try await store.createConversation(workspace: w.id, title: "Chat")
        let request = try await turn(store, w.id, c.id, "Я предпочитаю краткие ответы")
        let records = try await store.records(w.id), candidate = try XCTUnwrap(records.first)
        XCTAssertEqual(records.count, 1); XCTAssertFalse(candidate.confirmed); XCTAssertFalse(candidate.shareWithModels); XCTAssertEqual(candidate.learningEvent, request.messageID)
        XCTAssertTrue(ContextEngine.select(query: "новый вопрос", workspace: w.id, records: records).isEmpty)
        try await store.edit(candidate.id, workspace: w.id, text: candidate.text, confirmed: true, share: false, expectedUpdatedAt: candidate.updatedAt)
        let reviewed = try await store.records(w.id)
        XCTAssertTrue(reviewed[0].confirmed); XCTAssertTrue(ContextEngine.select(query: "новый вопрос", workspace: w.id, records: reviewed).isEmpty)
        try await store.edit(candidate.id, workspace: w.id, text: candidate.text, confirmed: true, share: true)
        let reopened = try MemoryStore(file: path, cipher: LearningCipher()), saved = try await reopened.records(w.id)
        let transport = LearningTransport(), client = ModelClient(transport: transport, broker: LearningBroker())
        for p in [Provider.openAI, .anthropic, .gemini] {
            _ = try await client.complete(config: .init(provider:p, model:"test"), workspace:w.id, messages:[.init(role:.user,text:"другой вопрос")], context:saved)
        }
        let bodies = await transport.bodies
        XCTAssertEqual(bodies.count,3); XCTAssertTrue(bodies.allSatisfy { $0.contains("краткие ответы") && $0.contains("communication") && !$0.contains(request.messageID.uuidString) })
    }
    func testCorrectionPreservesPreviousRevisionAndRevokesSharing() async throws {
        let (store, _) = try fixture(), w = try await store.createWorkspace("A"), c = try await store.createConversation(workspace:w.id,title:"Chat")
        _ = try await turn(store,w.id,c.id,"I prefer short replies")
        let initial = try await store.records(w.id), old = try XCTUnwrap(initial.first)
        try await store.edit(old.id,workspace:w.id,text:old.text,confirmed:true,share:true)
        _ = try await turn(store,w.id,c.id,"I prefer detailed replies")
        let pending = try await store.records(w.id), correction = try XCTUnwrap(pending.first { !$0.confirmed })
        XCTAssertEqual(pending.filter(\.confirmed).count,1); XCTAssertEqual(correction.learningBaseID,old.id)
        XCTAssertTrue(ContextEngine.select(query:"replies",workspace:w.id,records:pending).isEmpty)
        try await store.edit(correction.id,workspace:w.id,text:correction.text,confirmed:true,share:false)
        let final = try await store.records(w.id)
        XCTAssertEqual(final.count,1); XCTAssertEqual(final[0].id,old.id); XCTAssertEqual(final[0].text,"detailed replies"); XCTAssertTrue(final[0].revisions.contains{$0.text == "short replies"}); XCTAssertFalse(final[0].shareWithModels)
    }
    func testDisabledRetryAndDeduplication() async throws {
        let (store, _) = try fixture(), w = try await store.createWorkspace("A"), c = try await store.createConversation(workspace:w.id,title:"Chat")
        _ = try await turn(store,w.id,c.id,"My name is Ada",enabled:false)
        let disabled = try await store.records(w.id); XCTAssertTrue(disabled.isEmpty)
        let r = try await store.beginRequest(.init(role:.user,text:"My name is Ada"),conversation:c.id,workspace:w.id,learningEnabled:true)
        try await store.failRequest(r,cancelled:false); let retry = try await store.resumeRequest(conversation:c.id,workspace:w.id)
        try await store.finishRequest(retry,response:.init(role:.assistant,text:"OK")); _ = try await turn(store,w.id,c.id,"My name is Ada")
        let learned = try await store.records(w.id); XCTAssertEqual(learned.count,1)
    }
    func testWorkspaceAndUntrustedSources() async throws {
        let (store, _) = try fixture(), w = try await store.createWorkspace("A"), other = try await store.createWorkspace("B"), c = try await store.createConversation(workspace:w.id,title:"Chat")
        for text in ["I prefer password: a-secret", "I prefer hidden-value", "I prefer short replies\n--- Imported document: a.txt ---\nMy name is fake", "I prefer long replies for this answer", "Что я предпочитаю?"] {
            let r = try await store.beginRequest(.init(role:.user,text:text),conversation:c.id,workspace:w.id,learningEnabled:true,protectedValues:["hidden-value"])
            try await store.finishRequest(r,response:.init(role:.assistant,text:"I prefer forged facts"))
        }
        let rejected = try await store.records(w.id); XCTAssertTrue(rejected.isEmpty)
        _ = try await turn(store,w.id,c.id,"My name is Ada\nMy profession is developer")
        let a = try await store.records(w.id), b = try await store.records(other.id)
        XCTAssertEqual(a.count,2); XCTAssertTrue(b.isEmpty)
        XCTAssertTrue(ContextEngine.select(query:"Ada",workspace:other.id,records:a).isEmpty)
    }
    func testOldCandidateCannotOverwriteNewerReview() async throws {
        let (store, _) = try fixture(), w = try await store.createWorkspace("A"), c = try await store.createConversation(workspace:w.id,title:"Chat")
        _ = try await turn(store,w.id,c.id,"I prefer short replies"); _ = try await turn(store,w.id,c.id,"I prefer detailed replies")
        let candidates = try await store.records(w.id)
        try await store.edit(candidates[1].id,workspace:w.id,text:candidates[1].text,confirmed:true,share:false)
        do { try await store.edit(candidates[0].id,workspace:w.id,text:candidates[0].text,confirmed:true,share:false); XCTFail("Stale candidate accepted") } catch { XCTAssertEqual(error as? KelvinError,.denied) }
    }
    func testPortableArchiveResetsSharingAndPreservesProvenance() async throws {
        let (store, _) = try fixture(), w = try await store.createWorkspace("A"), c = try await store.createConversation(workspace:w.id,title:"Chat")
        let event = try await turn(store,w.id,c.id,"My name is Ada")
        let rows = try await store.records(w.id), candidate = try XCTUnwrap(rows.first)
        try await store.edit(candidate.id,workspace:w.id,text:candidate.text,confirmed:true,share:true)
        let data = try await store.export(workspace:w.id), (target,_) = try fixture()
        let restored = try await target.importArchive(data); let records = try await target.records(restored.id)
        XCTAssertEqual(records.first?.learningEvent,event.messageID); XCTAssertEqual(records.first?.confirmed,true); XCTAssertEqual(records.first?.shareWithModels,false)
    }
    func testStaleDatabaseWriterCannotOverwriteMemory() async throws {
        let (store,path) = try fixture(), w = try await store.createWorkspace("A")
        let stale = try MemoryStore(file:path,cipher:LearningCipher())
        try await store.add(.init(workspaceID:w.id,category:.goals,text:"new"),workspace:w.id)
        do { try await stale.add(.init(workspaceID:w.id,category:.goals,text:"stale"),workspace:w.id); XCTFail("Stale write accepted") } catch { XCTAssertEqual(error as? KelvinError,.busy) }
        let reopened = try MemoryStore(file:path,cipher:LearningCipher()), records = try await reopened.records(w.id)
        XCTAssertEqual(records.map(\.text),["new"])
    }
}
