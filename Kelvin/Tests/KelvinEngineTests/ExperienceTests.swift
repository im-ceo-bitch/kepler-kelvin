import XCTest
@testable import KelvinEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
private struct TestCipher: DataCipher { func seal(_ data: Data) throws -> Data { data }; func open(_ data: Data) throws -> Data { data } }
private struct CatalogFixture: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        XCTAssertEqual(request.url?.host, "generativelanguage.googleapis.com")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "fake-token")
        XCTAssertNil(request.httpBody); XCTAssertFalse(request.url!.absoluteString.contains("fake-token"))
        return (Data(#"{"models":[{"name":"models/gemini-test","supportedGenerationMethods":["generateContent"]},{"name":"models/embed","supportedGenerationMethods":["embedContent"]}]}"#.utf8), 200)
    }
}
final class ExperienceTests: XCTestCase {
    func testBasicReplyDoesNotRevealMemoryOrClaimAction() {
        let w = UUID(), secret = "private sentinel text"
        let result = LocalIntelligence.basicReply("hello", workspace: w, records: [.init(workspaceID: w, category: .identity, text: secret)])
        XCTAssertFalse(result.contains(secret)); XCTAssertTrue(result.contains("local mode"))
        XCTAssertTrue(LocalIntelligence.basicReply("save password", workspace: w, records: []).contains("protected form"))
    }
    func testVoiceFirstBasicConversationAndHumor() {
        let w = UUID()
        let profession = LocalIntelligence.basicReply("Я бухгалтер", workspace: w, records: [], language: "ru-RU")
        XCTAssertTrue(profession.contains("сверки"))
        let history = [Message(role: .assistant, text: profession)]
        XCTAssertTrue(LocalIntelligence.basicReply("Отчёты", workspace: w, records: [], history: history, language: "ru-RU").contains("приложениями"))
        XCTAssertTrue(LocalIntelligence.basicReply("Не хочу работать", workspace: w, records: [], humor: 0.8).contains("Ха-ха"))
        XCTAssertFalse(LocalIntelligence.basicReply("Не хочу работать", workspace: w, records: [], humor: 0).contains("Ха-ха"))
        XCTAssertTrue(LocalIntelligence.basicReply("Telegram", workspace: w, records: []).contains("not available"))
    }
    func testPrivateDocumentValidationAndSummary() throws {
        let workspace = UUID()
        let payload = Data("%PDF-1.7 private-sentinel".utf8)
        let doc = try VaultDocument(workspace: workspace, title: "Contract.pdf", mediaType: "application/pdf", bytes: payload)
        XCTAssertEqual(doc.summary.byteCount, payload.count)
        XCTAssertFalse(String(describing: doc.summary).contains("private-sentinel"))
        XCTAssertThrowsError(try VaultDocument(workspace: workspace, title: "Wrong.pdf", mediaType: "application/pdf", bytes: Data("not a PDF".utf8)))
        XCTAssertThrowsError(try VaultDocument(workspace: workspace, title: "Large.pdf", mediaType: "application/pdf", bytes: Data(count: VaultDocument.maximumBytes + 1)))
        XCTAssertEqual(try JSONDecoder().decode(VaultDocument.self, from: JSONEncoder().encode(doc)), doc)
    }
    func testConversationLifecycleAndPrivateFlag() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("memory")
        defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
        let store = try MemoryStore(file: path, cipher: TestCipher())
        let w = try await store.createWorkspace("A"), other = try await store.createWorkspace("B")
        let c = try await store.createConversation(workspace: w.id, title: "Original")
        try await store.markConversationLocal(c.id, workspace: w.id)
        try await store.updateConversation(c.id, workspace: w.id, title: "Renamed")
        do { try await store.deleteConversation(c.id, workspace: other.id); XCTFail("Cross-workspace deletion") } catch {}
        let request = try await store.beginRequest(.init(role: .user, text: "Hello"), conversation: c.id, workspace: w.id)
        do { try await store.deleteConversation(c.id, workspace: w.id); XCTFail("Active deletion") } catch {}
        try await store.finishRequest(request, response: .init(role: .assistant, text: "Hi"))
        let original = try await store.conversations(w.id)
        let branch = try await store.branchConversation(c.id, through: original[0].messages[0].id, workspace: w.id)
        XCTAssertEqual(branch.localOnly, true)
        try await store.deleteConversation(branch.id, workspace: w.id)
        let reload = try MemoryStore(file: path, cipher: TestCipher()), chats = try await reload.conversations(w.id)
        XCTAssertEqual(chats.first?.title, "Renamed"); XCTAssertEqual(chats.first?.localOnly, true)
        try await reload.deleteConversation(c.id, workspace: w.id)
        let snapshot = try await reload.snapshot(w.id); XCTAssertTrue(snapshot.conversations.isEmpty); XCTAssertTrue(snapshot.requests.isEmpty)
    }
    func testLegacyConversationDecodes() throws {
        let data = Data("{\"id\":\"\(UUID())\",\"workspaceID\":\"\(UUID())\",\"title\":\"Old\",\"messages\":[]}".utf8)
        XCTAssertNil(try JSONDecoder().decode(Conversation.self, from: data).localOnly)
    }
    func testCatalogUsesHeaderAndFiltersUnsupported() async throws {
        let result = try await ProviderCatalog(transport: CatalogFixture()).models(provider: .gemini, key: "fake-token")
        XCTAssertEqual(result, ["gemini-test"])
    }
}
