import XCTest
@testable import KelvinEngine
import Foundation
private struct TestCipher: DataCipher { func seal(_ data:Data)throws->Data { data }; func open(_ data:Data)throws->Data { data } }
final class ConversationManagementTests: XCTestCase {
    private func location() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("store") }
    func testRenamePinArchivePersistAndExport() async throws {
        let url = location(), s = try MemoryStore(file:url,cipher:TestCipher())
        let w = try await s.createWorkspace("Personal"), c = try await s.createConversation(workspace:w.id,title:"Old")
        try await s.updateConversation(c.id,workspace:w.id,title:" New ",pinned:true,archived:true)
        let reopened = try MemoryStore(file:url,cipher:TestCipher()), rows = try await reopened.conversations(w.id)
        XCTAssertEqual(rows.first?.title,"New"); XCTAssertEqual(rows.first?.pinned,true); XCTAssertEqual(rows.first?.archived,true)
        let archive = try PortableMemory.decode(try await reopened.export(workspace:w.id)); XCTAssertEqual(archive.conversations.first?.archived,true)
    }
    func testLegacyMetadataDefaults() throws {
        let id = UUID(), w = UUID(), json = "{\"id\":\"\(id)\",\"workspaceID\":\"\(w)\",\"title\":\"Old\",\"messages\":[]}"
        let c = try JSONDecoder().decode(Conversation.self,from:Data(json.utf8)); XCTAssertNil(c.pinned); XCTAssertNil(c.archived)
    }
    func testCrossWorkspaceEditsAndBranchDenied() async throws {
        let s = try MemoryStore(file:location(),cipher:TestCipher()), a = try await s.createWorkspace("A"), b = try await s.createWorkspace("B"), c = try await s.createConversation(workspace:a.id,title:"A"), m = Message(role:.user,text:"private")
        try await s.append(m,conversation:c.id,workspace:a.id)
        do { try await s.updateConversation(c.id,workspace:b.id,title:"B"); XCTFail() } catch { XCTAssertEqual(error as? KelvinError,.missingRecord) }
        do { _ = try await s.branchConversation(c.id,through:m.id,workspace:b.id); XCTFail() } catch { XCTAssertEqual(error as? KelvinError,.missingRecord) }
        do { try await s.deleteConversation(c.id,workspace:b.id); XCTFail() } catch { XCTAssertEqual(error as? KelvinError,.missingRecord) }
    }
    func testBranchCopiesOnlyPrefixWithDistinctIDs() async throws {
        let s = try MemoryStore(file:location(),cipher:TestCipher()), w = try await s.createWorkspace("A"), c = try await s.createConversation(workspace:w.id,title:"A"), m = Message(role:.user,text:"first")
        try await s.append(m,conversation:c.id,workspace:w.id); try await s.append(.init(role:.assistant,text:"answer"),conversation:c.id,workspace:w.id)
        let branch = try await s.branchConversation(c.id,through:m.id,workspace:w.id); XCTAssertNotEqual(c.id,branch.id); XCTAssertEqual(branch.messages.map(\.text),["first"]); XCTAssertNotEqual(branch.messages.first?.id,m.id)
    }
    func testActiveConversationCannotBeDeleted() async throws {
        let s = try MemoryStore(file:location(),cipher:TestCipher()), w = try await s.createWorkspace("A"), c = try await s.createConversation(workspace:w.id,title:"A")
        let request = try await s.beginRequest(.init(role:.user,text:"hello"),conversation:c.id,workspace:w.id)
        do { try await s.deleteConversation(c.id,workspace:w.id); XCTFail() } catch { XCTAssertEqual(error as? KelvinError,.busy) }
        try await s.failRequest(request,cancelled:true); try await s.deleteConversation(c.id,workspace:w.id)
        let snapshot = try await s.snapshot(w.id); XCTAssertTrue(snapshot.conversations.isEmpty); XCTAssertTrue(snapshot.requests.isEmpty)
    }
}
final class BrowserAddressTests: XCTestCase {
    func testHTTPSOnlyAndNoEmbeddedCredentials() throws {
        XCTAssertEqual(try BrowserAddress.validate("https://example.org/path?q=1").host,"example.org")
        for address in ["http://example.org", "file:///private/data", "javascript:alert(1)", "https://user:password@example.org", "https://example.org\\@evil.org", "https://"] { XCTAssertThrowsError(try BrowserAddress.validate(address), address) }
    }
}
