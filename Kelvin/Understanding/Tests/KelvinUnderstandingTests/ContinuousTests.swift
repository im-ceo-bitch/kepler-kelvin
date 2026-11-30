import Foundation
import XCTest
@testable import KelvinUnderstanding

final class ContinuousTests: XCTestCase {
    func directory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {try? FileManager.default.removeItem(at:dir)}; return dir
    }
    func testPersistentCandidateReviewAndFeedback() async throws {
        let scope=MemoryScope(account:UUID()), dir=directory(), event=UUID()
        let first=try MemoryEngine(scope:scope,directory:dir)
        let result=try await first.observeUserMessage("Я предпочитаю краткие ответы",event:event,learningEnabled:true)
        guard case .pending(let id)=result else { return XCTFail() }
        let before=await first.list(); XCTAssertTrue(before.isEmpty)
        // App restart: open only after prior writer is idle.
        let e=try MemoryEngine(scope:scope,directory:dir)
        let q=await e.candidates(); XCTAssertEqual(q.first?.id,id)
        let duplicate=try await e.observeUserMessage("Я предпочитаю краткие ответы",event:event,learningEnabled:true); XCTAssertEqual(duplicate,.duplicate)
        let f=try await e.review(id,approve:true); XCTAssertEqual(f?.value,"краткие ответы"); XCTAssertEqual(f?.sharing,.local)
        let revised=try await e.observeUserMessage("Поправка: отвечай подробно",event:UUID(),learningEnabled:true)
        guard case .pending(let correction)=revised else {return XCTFail()}
        let updated=try await e.review(correction,approve:true); XCTAssertEqual(updated?.revision,2); XCTAssertEqual(updated?.history.first?.value,"краткие ответы")
        let p=await PersonalizationProfile.derive(facts:e.list(),scope:scope); XCTAssertEqual(p.communication,"подробно")
    }
    func testLearningOptInNoiseAndSecretExclusion() async throws {
        let e=try MemoryEngine(scope:.init(account:UUID()),directory:directory())
        let disabled=try await e.observeUserMessage("I prefer tables",event:UUID(),learningEnabled:false); XCTAssertEqual(disabled,.disabled)
        for text in ["Hello", "What is a server?", "I prefer api_key: secret123", "Assistant says I prefer tables", "I prefer tables?"] {
            let outcome=try await e.observeUserMessage(text,event:UUID(),learningEnabled:true); XCTAssertEqual(outcome,.noSignal)
        }
        let q=await e.candidates(); XCTAssertTrue(q.isEmpty)
    }
    func testRejectDoesNotTeachAndReplayDoesNotRestore() async throws {
        let e=try MemoryEngine(scope:.init(account:UUID()),directory:directory()), event=UUID()
        guard case .pending(let id)=try await e.observeUserMessage("I prefer tables",event:event,learningEnabled:true) else {return XCTFail()}
        let rejected=try await e.review(id,approve:false); XCTAssertNil(rejected)
        let replay=try await e.observeUserMessage("I prefer tables",event:event,learningEnabled:true); XCTAssertEqual(replay,.duplicate)
        let facts=await e.list(); XCTAssertTrue(facts.isEmpty)
    }
    func testStaleCorrectionCannotOverwriteNewerDecision() async throws {
        let e=try MemoryEngine(scope:.init(account:UUID()),directory:directory())
        guard case .pending(let a)=try await e.observeUserMessage("I prefer short answers",event:UUID(),learningEnabled:true),
              case .pending(let b)=try await e.observeUserMessage("I prefer detailed answers",event:UUID(),learningEnabled:true) else {return XCTFail()}
        _=try await e.review(a,approve:true)
        do {_=try await e.review(b,approve:true); XCTFail()} catch {XCTAssertEqual(error as? MemoryError,.conflict)}
        let facts=await e.list(); XCTAssertEqual(facts.first?.value,"short answers")
    }
    func testScopedConversationPipelineAndProviderNeutralContext() async throws {
        let dir=directory(), account=UUID(), w=UUID(), w2=UUID(), session=UnderstandingSession(account:account,directory:dir)
        let e=try await session.engine(workspace:w)
        guard case .pending(let id)=try await session.observeCommittedUserMessage("I prefer technical detail",messageID:UUID(),workspace:w,learningEnabled:true) else {return XCTFail()}
        let f=try await e.review(id,approve:true)!
        let denied=try await session.modelContext(workspace:w,query:"technical detail",consent:true); XCTAssertEqual(String(decoding:denied,as:UTF8.self),"[]")
        try await e.allowModelSharing(f.id,allowed:true)
        let a=try await session.modelContext(workspace:w,query:"technical detail",consent:true)
        let b=try await session.modelContext(workspace:w,query:"technical detail",consent:true); XCTAssertEqual(a,b); XCTAssertTrue(String(decoding:a,as:UTF8.self).contains("technical detail"))
        let c=try await session.modelContext(workspace:w2,query:"technical detail",consent:true); XCTAssertEqual(String(decoding:c,as:UTF8.self),"[]")
        let other=UnderstandingSession(account:UUID(),directory:dir); let d=try await other.modelContext(workspace:w,query:"technical detail",consent:true); XCTAssertEqual(String(decoding:d,as:UTF8.self),"[]")
    }
    func testLegacyMigrationConsentIdempotencyAndScope() async throws {
        let scope=MemoryScope(account:UUID()), e=try MemoryEngine(scope:scope,directory:directory())
        let notes=[LegacyMemoryRecord(id:UUID(),scope:scope,text:"Project notes",modified:Date()),LegacyMemoryRecord(id:UUID(),scope:scope,text:"password: secret123",modified:Date())]
        do {_=try await e.migrateLegacy(notes,approved:false); XCTFail()} catch {XCTAssertEqual(error as? MemoryError,.invalid)}
        let a=try await e.migrateLegacy(notes,approved:true); XCTAssertEqual(a.imported,1); XCTAssertEqual(a.skipped,1)
        let b=try await e.migrateLegacy(notes,approved:true); XCTAssertEqual(b.alreadyPresent,1)
        let f=await e.list(); XCTAssertEqual(f.first?.status,.candidate); XCTAssertEqual(f.first?.sharing,.local)
        do {_=try await e.migrateLegacy([.init(id:UUID(),scope:.init(account:UUID()),text:"Other account",modified:Date())],approved:true); XCTFail()} catch {XCTAssertEqual(error as? MemoryError,.scope)}
    }
    func testBackupDropsPendingAndSharing() async throws {
        let scope=MemoryScope(account:UUID()), e=try MemoryEngine(scope:scope,directory:directory())
        guard case .pending(let id)=try await e.observeUserMessage("I prefer tables",event:UUID(),learningEnabled:true) else {return XCTFail()}
        let f=try await e.review(id,approve:true)!; try await e.allowModelSharing(f.id,allowed:true)
        _=try await e.observeUserMessage("My goal is testing",event:UUID(),learningEnabled:true)
        let bytes=try await e.exportLocal(), restored=try MemoryEngine(scope:scope,directory:directory())
        try await restored.restore(bytes,confirmedReplace:true)
        let q=await restored.candidates(); XCTAssertTrue(q.isEmpty)
        let facts=await restored.list(); XCTAssertEqual(facts.first?.sharing,.local); XCTAssertEqual(facts.first?.value,"tables")
    }
}

extension ContinuousTests {
    func testExpiredPurgedAndLegacyReview() async throws {
        let scope=MemoryScope(account:UUID()), e=try MemoryEngine(scope:scope,directory:directory())
        let note=LegacyMemoryRecord(id:UUID(),scope:scope,text:"User note",modified:Date())
        _=try await e.migrateLegacy([note],approved:true)
        let records=await e.list(); let f=try XCTUnwrap(records.first)
        let approved=try await e.confirmFact(f.id,expectedRevision:f.revision,userEvent:UUID()); XCTAssertEqual(approved.status,.confirmed)
        let exp=try await e.record(.init(category:.episodic,subject:"user",predicate:"temp",value:"old",source:.init(kind:.user,event:UUID()),expires:Date(timeIntervalSince1970:1)),confirmedByUser:true)
        do {try await e.allowModelSharing(exp.id,allowed:true); XCTFail()} catch {XCTAssertEqual(error as? MemoryError,.invalid)}
        let count=try await e.purgeExpired(); XCTAssertEqual(count,1)
        let remaining=await e.list(); XCTAssertEqual(remaining.count,1)
    }
    func testForgetRemovesRelatedPendingAndRevisions() async throws {
        let e=try MemoryEngine(scope:.init(account:UUID()),directory:directory())
        guard case .pending(let id)=try await e.observeUserMessage("I prefer short answers",event:UUID(),learningEnabled:true) else {return XCTFail()}
        let f=try await e.review(id,approve:true)!
        _=try await e.observeUserMessage("I prefer longer answers",event:UUID(),learningEnabled:true)
        try await e.delete(f.id)
        let q=await e.candidates(); let facts=await e.list(); XCTAssertTrue(q.isEmpty); XCTAssertTrue(facts.isEmpty)
        let data=try await e.exportLocal(); XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("answers"))
    }
}
