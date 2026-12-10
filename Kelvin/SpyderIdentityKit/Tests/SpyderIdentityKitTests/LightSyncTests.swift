import Foundation
import XCTest
@testable import SpyderIdentityKit

final class LightSyncTests: XCTestCase {
    let hash = String(repeating: "a", count: 64)
    var anchor: SpyderCheckpointAnchor { .init(chain_id: "spider-names-devnet-1", genesis_hash: hash, validator_set_hash: hash) }
    func record(_ height: UInt64, hash other: String? = nil) -> SpyderCheckpointRecord {
        .init(anchor: anchor, height: height, block_hash: other ?? hash, timestamp_ms: height * 1000, balance_root: hash, identity_root: hash)
    }
    func engine(_ requests: Int = 4, _ bytes: Int = 64) -> IdentitySyncEngine {
        .init(limits: .init(requests: requests, bytes: bytes, batchCount: 2, batchBytes: 16))
    }
    func testBoundedResume() async throws {
        var e = engine(); var committed: [UInt64] = []; var progress: [UInt64] = []
        let first = try await e.advance(from: nil, to: 7, anchor: anchor, fetch: { String($0) }, verify: { cp,batch in self.record((cp?.height ?? 0) + UInt64(batch.count)) }, commit: { _,next in committed.append(next.height) }, report: { progress.append($0.verifiedHeight) })
        XCTAssertEqual(committed, [2,4]); XCTAssertEqual(progress,[2,4]); XCTAssertFalse(first.progress.reachedAdvertisedHeight)
        var next = engine()
        let second = try await next.advance(from: first.checkpoint, to: 7, anchor: anchor, fetch: { String($0) }, verify: { cp,batch in self.record((cp?.height ?? 0) + UInt64(batch.count)) }, commit: { _,next in committed.append(next.height) }, report: { _ in })
        XCTAssertEqual(committed,[2,4,6,7]); XCTAssertTrue(second.progress.reachedAdvertisedHeight)
    }
    func testWrongHeightNeverCommits() async throws {
        var e = engine(); var committed = false
        do { _ = try await e.advance(from: record(2), to: 4, anchor: anchor, fetch: { String($0) }, verify: { _,_ in self.record(5) }, commit: { _,_ in committed = true }, report: { _ in }); XCTFail("accepted wrong height") } catch { XCTAssertEqual(error as? IdentitySyncFailure,.invalidCheckpoint) }
        XCTAssertFalse(committed)
    }
    func testRollbackRejectedBeforeFetch() async throws {
        var e = engine()
        do { _ = try await e.advance(from: record(5), to: 4, anchor: anchor, fetch: { _ in XCTFail("unexpected fetch"); return "x" }, verify: { _,_ in self.record(4) }, commit: { _,_ in XCTFail("committed") }, report: { _ in }); XCTFail("accepted rollback") } catch { XCTAssertEqual(error as? IdentitySyncFailure,.invalidCheckpoint) }
    }
    func testWrongAnchorNeverCommits() async throws {
        var e = engine()
        let wrong = SpyderCheckpointRecord(anchor: .init(chain_id:"other",genesis_hash:hash,validator_set_hash:hash),height:2,block_hash:hash,timestamp_ms:2000,balance_root:hash,identity_root:hash)
        do { _ = try await e.advance(from: nil, to: 2, anchor: anchor, fetch: { String($0) }, verify: { _,_ in wrong }, commit: { _,_ in XCTFail("committed") }, report: { _ in }); XCTFail("accepted other chain") } catch { XCTAssertTrue(error is SpyderCheckpointPolicy.Failure) }
    }
    func testFailedFetchChargedAndResume() async throws {
        var e = engine(6); var cp: SpyderCheckpointRecord?
        do { _ = try await e.advance(from: nil,to:5,anchor:anchor,fetch:{ h in if h == 3 { throw URLError(.networkConnectionLost) }; return String(h) },verify:{ prev,batch in self.record((prev?.height ?? 0) + UInt64(batch.count)) },commit:{ _,next in cp = next },report:{ _ in }); XCTFail("expected error") } catch { XCTAssertEqual(e.requests,3); XCTAssertEqual(cp?.height,2) }
        let result = try await e.advance(from: cp,to:5,anchor:anchor,fetch:{ String($0) },verify:{ prev,batch in self.record((prev?.height ?? 0) + UInt64(batch.count)) },commit:{ _,next in cp = next },report:{ _ in })
        XCTAssertTrue(result.progress.reachedAdvertisedHeight); XCTAssertEqual(e.requests,6)
    }
    func testByteBudget() async throws {
        var e = engine(10, 10)
        let result = try await e.advance(from: nil,to:4,anchor:anchor,fetch:{ _ in "123456" },verify:{ prev,batch in self.record((prev?.height ?? 0) + UInt64(batch.count)) },commit:{ _,_ in },report:{ _ in })
        XCTAssertEqual(result.checkpoint?.height,1); XCTAssertEqual(e.requests,2); XCTAssertEqual(e.bytes,12)
    }
    func testCommitFailureStopsProgress() async throws {
        var e = engine()
        do { _ = try await e.advance(from:nil,to:2,anchor:anchor,fetch:{ String($0) },verify:{ _,_ in self.record(2) },commit:{ _,_ in throw URLError(.cannotWriteToFile) },report:{ _ in XCTFail("reported uncommitted state") }); XCTFail("accepted failed persistence") } catch { XCTAssertTrue(error is URLError) }
    }
    func testCancellationBeforeCommit() async throws {
        let a = anchor; let r = record(2)
        let task = Task {
            var e = IdentitySyncEngine(limits: .standard)
            return try await e.advance(from:nil,to:2,anchor:a,fetch:{ String($0) },verify:{ _,_ in withUnsafeCurrentTask { $0?.cancel() }; return r },commit:{ _,_ in XCTFail("committed after cancellation") },report:{ _ in XCTFail("reported after cancellation") })
        }
        do { _ = try await task.value; XCTFail("accepted cancelled task") } catch { XCTAssertTrue(error is CancellationError) }
    }
}
