import Foundation
import XCTest
@testable import KelvinEngine
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// Test-only reversible cipher. Production AppleVault uses AES-GCM.
private final class CountingCipher: DataCipher, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var failAt: Int?
    var seals: Int { lock.lock(); defer { lock.unlock() }; return count }
    func failAfter(_ number: Int?) { lock.lock(); defer { lock.unlock() }; failAt = number.map { count + $0 } }
    func seal(_ data: Data) throws -> Data {
        lock.lock(); defer { lock.unlock() }; count += 1
        if let failAt, count >= failAt { throw KelvinError.denied }
        return Data(data.map { $0 ^ 0xA9 })
    }
    func open(_ data: Data) throws -> Data { Data(data.map { $0 ^ 0xA9 }) }
}
final class EncryptedMemoryDatabaseTests: XCTestCase {
    private func location() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        return dir.appendingPathComponent("memory-v1.enc")
    }
    private func legacy(_ url:URL, cipher:CountingCipher) throws -> (Workspace, MemoryRecord, Conversation) {
        let w = Workspace(name:"Legacy workspace"), r = MemoryRecord(workspaceID:w.id,category:.goals,text:"private migration sentinel")
        var c = Conversation(workspaceID:w.id,title:"Legacy chat"); c.messages = [.init(role:.user,text:"private question"),.init(role:.assistant,text:"private answer")]
        let state = MemoryState(workspaces:[w],records:[r],conversations:[c]); try cipher.seal(JSONEncoder().encode(state)).write(to:url)
        return (w,r,c)
    }
    func testLegacyMigrationPreservesRecordsAndMessages() async throws {
        let url = try location(), cipher = CountingCipher(), (w,r,c) = try legacy(url,cipher:cipher)
        let store = try MemoryStore(file:url,cipher:cipher), snapshot = try await store.snapshot(w.id)
        XCTAssertEqual(snapshot.records,[r]); XCTAssertEqual(snapshot.conversations,[c]); XCTAssertEqual(Data(try Data(contentsOf:url).prefix(16)),Data("SQLite format 3\u{0}".utf8))
        let disk = try Data(contentsOf:url); XCTAssertNil(disk.range(of:Data(r.text.utf8))); XCTAssertNil(disk.range(of:Data(c.messages[0].text.utf8)))
        let reopened = try MemoryStore(file:url,cipher:cipher), again = try await reopened.snapshot(w.id); XCTAssertEqual(again.conversations,[c])
    }
    func testFailedMigrationKeepsOriginalBytes() throws {
        let url = try location(), cipher = CountingCipher(); _ = try legacy(url,cipher:cipher)
        let original = try Data(contentsOf:url); cipher.failAfter(1)
        XCTAssertThrowsError(try MemoryStore(file:url,cipher:cipher)); XCTAssertEqual(try Data(contentsOf:url),original)
        cipher.failAfter(nil); XCTAssertNoThrow(try MemoryStore(file:url,cipher:cipher))
    }
    func testAppendingMessageSealsOnlyNewRow() async throws {
        let url = try location(), cipher = CountingCipher(), store = try MemoryStore(file:url,cipher:cipher)
        let w = try await store.createWorkspace("A"), c = try await store.createConversation(workspace:w.id,title:"Chat")
        for i in 0..<25 { try await store.add(.init(workspaceID:w.id,category:.goals,text:"Memory \(i)"),workspace:w.id) }
        for i in 0..<20 { try await store.append(.init(role:.user,text:"Message \(i)"),conversation:c.id,workspace:w.id) }
        let before = cipher.seals; try await store.append(.init(role:.assistant,text:"new response"),conversation:c.id,workspace:w.id)
        XCTAssertEqual(cipher.seals-before,1)
    }
    func testRequestWriteRollsBackOnEncryptionFailure() async throws {
        let url = try location(), cipher = CountingCipher(), store = try MemoryStore(file:url,cipher:cipher)
        let w = try await store.createWorkspace("A"), c = try await store.createConversation(workspace:w.id,title:"Chat")
        cipher.failAfter(2)
        do { _ = try await store.beginRequest(.init(role:.user,text:"must rollback"),conversation:c.id,workspace:w.id); XCTFail() } catch { XCTAssertEqual(error as? KelvinError,.denied) }
        let snapshot = try await store.snapshot(w.id); XCTAssertTrue(snapshot.requests.isEmpty); XCTAssertTrue(snapshot.conversations[0].messages.isEmpty)
        cipher.failAfter(nil); let reopened = try MemoryStore(file:url,cipher:cipher), persisted = try await reopened.snapshot(w.id); XCTAssertTrue(persisted.requests.isEmpty); XCTAssertTrue(persisted.conversations[0].messages.isEmpty)
    }
    func testTamperedRoutingMetadataRejected() async throws {
        let url = try location(), cipher = CountingCipher(), store = try MemoryStore(file:url,cipher:cipher)
        let w = try await store.createWorkspace("A"); try await store.add(.init(workspaceID:w.id,category:.goals,text:"private"),workspace:w.id)
        var raw: OpaquePointer?; XCTAssertEqual(sqlite3_open(url.path,&raw),SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw,"UPDATE encrypted_rows SET workspace='tampered' WHERE kind='record'",nil,nil,nil),SQLITE_OK); sqlite3_close(raw)
        XCTAssertThrowsError(try MemoryStore(file:url,cipher:cipher))
    }
}
