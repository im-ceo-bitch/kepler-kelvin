import Foundation
import XCTest
@testable import KelvinUnderstanding

private actor TestTransport: MemorySnapshotTransport {
    var store: [MemoryScope: RemoteMemorySnapshot] = [:]
    func read(scope: MemoryScope) async throws -> RemoteMemorySnapshot? {store[scope]}
    func write(scope: MemoryScope, bytes: Data, expectedVersion: String?) async throws -> String {
        guard store[scope]?.version == expectedVersion else {throw SnapshotSyncError.conflict}
        let v=UUID().uuidString; store[scope] = .init(bytes:bytes,version:v); return v
    }
}
final class SyncTests: XCTestCase {
    func testOptInVersionGuardAndLocalChanges() async throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:dir)}
        let e=try MemoryEngine(scope:.init(account:UUID()),directory:dir), t=TestTransport(), sync=SnapshotSync(engine:e,transport:t)
        do {_=try await sync.upload(enabled:false,approved:true,expectedVersion:nil); XCTFail()} catch {XCTAssertEqual(error as? SnapshotSyncError,.disabled)}
        let f=try await e.record(.init(category:.preference,subject:"user",predicate:"communication",value:"brief",source:.init(kind:.user,event:UUID())),confirmedByUser:true)
        try await e.allowModelSharing(f.id,allowed:true)
        _=try await e.observeUserMessage("My goal is safety",event:UUID(),learningEnabled:true)
        let version=try await sync.upload(enabled:true,approved:true,expectedVersion:nil)
        let review=try await sync.inspect(enabled:true)!
        let snapshot=try JSONDecoder().decode(MemorySnapshot.self,from:review.remote.bytes)
        XCTAssertEqual(snapshot.facts.first?.sharing,.local); XCTAssertEqual(snapshot.pending?.count,0)
        do {_=try await sync.upload(enabled:true,approved:true,expectedVersion:nil); XCTFail()} catch {XCTAssertEqual(error as? SnapshotSyncError,.conflict)}
        _=try await e.record(.init(category:.goal,subject:"user",predicate:"other",value:"new",source:.init(kind:.user,event:UUID())),confirmedByUser:true)
        do {try await sync.restore(review,enabled:true,approved:true); XCTFail()} catch {XCTAssertEqual(error as? SnapshotSyncError,.changed)}
        _=try await sync.upload(enabled:true,approved:true,expectedVersion:version)
        let latest=try await sync.inspect(enabled:true)!
        try await sync.restore(latest,enabled:true,approved:true)
        let facts=await e.list(); XCTAssertEqual(facts.count,2); XCTAssertTrue(facts.allSatisfy{$0.sharing == .local})
    }
}
