import Foundation
import XCTest
@testable import KelvinUnderstanding

final class UnderstandingTests: XCTestCase {
    private func make(_ scope: MemoryScope = .init(account: UUID())) throws -> (MemoryEngine, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return (try MemoryEngine(scope: scope, directory: url), url)
    }
    private func input(_ value: String, predicate: String = "communication", category: MemoryCategory = .preference, kind: MemorySource.Kind = .user, expires: Date? = nil) -> MemoryInput {
        MemoryInput(category: category, subject: "user", predicate: predicate, value: value, source: .init(kind: kind, event: UUID()), expires: expires)
    }
    func testConfirmationRevisionAndSharingReset() async throws {
        let (e, _) = try make()
        let a = try await e.record(input("Краткие ответы"), confirmedByUser: true)
        try await e.allowModelSharing(a.id, allowed: true)
        let b = try await e.record(input("Подробные ответы", kind: .feedback), confirmedByUser: true, replacingRevision: a.revision)
        XCTAssertEqual(a.id,b.id); XCTAssertEqual(b.history.first?.value,"Краткие ответы"); XCTAssertEqual(b.revision,2); XCTAssertEqual(b.sharing,.local)
        do { _ = try await e.record(input("Старый ответ"), confirmedByUser: true, replacingRevision: 1); XCTFail() } catch { XCTAssertEqual(error as? MemoryError,.conflict) }
    }
    func testInferencesCannotOverrideOrBeConfirmed() async throws {
        let (e, _) = try make()
        _ = try await e.record(input("Explicit"), confirmedByUser:true)
        do { _ = try await e.record(input("Guessed", kind:.inferred)); XCTFail() } catch { XCTAssertEqual(error as? MemoryError,.conflict) }
        do { _ = try await e.record(input("Other",predicate:"new",kind:.inferred), confirmedByUser:true); XCTFail() } catch { XCTAssertEqual(error as? MemoryError,.invalid) }
        let a = try await e.record(input("Candidate",predicate:"candidate",kind:.inferred))
        do { try await e.allowModelSharing(a.id, allowed:true); XCTFail() } catch { XCTAssertEqual(error as? MemoryError,.invalid) }
    }
    func testConsentBudgetExpiryAndDeletion() async throws {
        let (e, _) = try make()
        let a = try await e.record(input("Говори кратко"), confirmedByUser:true)
        try await e.allowModelSharing(a.id, allowed:true)
        let b = try await e.record(input("Expired",predicate:"expired", expires:Date().addingTimeInterval(60)), confirmedByUser:true)
        try await e.allowModelSharing(b.id, allowed:true)
        let denied = await e.context(query:"communication",modelConsent:false)
        XCTAssertEqual(String(decoding:denied,as:UTF8.self),"[]")
        let small = await e.context(query:"communication",modelConsent:true,maxBytes:5)
        XCTAssertEqual(String(decoding:small,as:UTF8.self),"[]")
        let allowed = await e.context(query:"communication expired",modelConsent:true,now:Date().addingTimeInterval(120))
        let s = String(decoding:allowed,as:UTF8.self); XCTAssertTrue(s.contains("Говори кратко")); XCTAssertFalse(s.contains("Expired"))
        try await e.delete(a.id)
        let deleted = await e.context(query:"communication",modelConsent:true); XCTAssertEqual(String(decoding:deleted,as:UTF8.self),"[]")
    }
    func testPersistenceRestoreAndScope() async throws {
        let scope = MemoryScope(account:UUID(),workspace:UUID()); let (a,dir) = try make(scope)
        let f = try await a.record(input("Private workspace"),confirmedByUser:true); try await a.allowModelSharing(f.id,allowed:true)
        let bytes = try await a.exportLocal()
        let b = try MemoryEngine(scope:scope,directory:dir)
        let loaded = await b.list(); XCTAssertEqual(loaded.count,1); XCTAssertEqual(loaded.first?.sharing,.model)
        try await b.restore(bytes,confirmedReplace:true)
        let restored = await b.list(); XCTAssertEqual(restored.first?.sharing,.local)
        let c = try MemoryEngine(scope:.init(account:scope.account,workspace:UUID()),directory:dir)
        let empty = await c.list(); XCTAssertTrue(empty.isEmpty)
        do { try await c.restore(bytes,confirmedReplace:true); XCTFail() } catch { XCTAssertEqual(error as? MemoryError,.scope) }
        let d = try MemoryEngine(scope:.init(account:UUID(),workspace:scope.workspace),directory:dir)
        do { try await d.restore(bytes,confirmedReplace:true); XCTFail() } catch { XCTAssertEqual(error as? MemoryError,.scope) }
    }
    func testCorruptImportDoesNotEraseData() async throws {
        let (e, _) = try make(); let f = try await e.record(input("Keep"),confirmedByUser:true)
        do { try await e.restore(Data("broken".utf8),confirmedReplace:true); XCTFail() } catch {}
        let facts = await e.list(); XCTAssertEqual(facts,[f])
    }
    func testDeduplication() async throws {
        let (e, _) = try make(); let a = try await e.record(input("Ёлка  ТЕСТ"),confirmedByUser:true)
        let b = try await e.record(input("елка тест"),confirmedByUser:true)
        XCTAssertEqual(a,b)
    }
    func testKnownSecretPatternsRejected() async throws {
        let (e, _) = try make()
        for s in ["password: secret123","пароль=verysecret","Bearer test123456789","-----BEGIN PRIVATE KEY-----","ghp_abcdefghijklmnop","api_key: secret123"] {
            do { _ = try await e.record(input(s),confirmedByUser:true); XCTFail(s) } catch { XCTAssertEqual(error as? MemoryError,.sensitive) }
            XCTAssertNil(ExplicitLearning.propose(userMessage:"Я предпочитаю "+s,event:UUID()))
        }
        let facts = await e.list(); XCTAssertTrue(facts.isEmpty)
    }
    func testDiscoverySkipsKnownAndUsesLanguage() async throws {
        let (e, _) = try make(); let first = DiscoveryEngine.next(facts:[],scope:e.scope,language:"ru")!
        XCTAssertEqual(first.predicate,"profession"); XCTAssertTrue(first.question.contains("занимаешься"))
        _ = try await e.record(DiscoveryEngine.candidate(answer:"Engineer",prompt:first,event:UUID()),confirmedByUser:true)
        let facts = await e.list(); let next = DiscoveryEngine.next(facts:facts,scope:e.scope,language:"en")!
        XCTAssertEqual(next.predicate,"goals"); XCTAssertTrue(next.question.hasPrefix("What"))
    }
    func testExplicitLearningFixtures() throws {
        let jobs = ["accountant","engineer","manager","designer","teacher","developer","student","analyst","editor","consultant"]
        let prefs = ["short answers","detailed reports","tables","Russian","English","step-by-step explanations","examples","no emojis","direct language","technical detail"]
        let prefixes = ["I work as ","Remember: I work as ","Я работаю ","Запомни: я работаю ","Моя профессия: "]
        var cases = 0
        for prefix in prefixes { for job in jobs { for ending in ["", "."] {
            let p = try XCTUnwrap(ExplicitLearning.propose(userMessage:prefix+job+ending,event:UUID())); XCTAssertEqual(p.input.category,.identity); XCTAssertEqual(p.input.value,job); XCTAssertTrue(p.requiresReview); cases += 1
        } } }
        for prefix in ["I prefer ","Remember: I prefer ","Я предпочитаю ","Запомни: я предпочитаю ","Я ПРЕДПОЧИТАЮ "] { for pref in prefs { for ending in ["", "."] {
            let p = try XCTUnwrap(ExplicitLearning.propose(userMessage:prefix+pref+ending,event:UUID())); XCTAssertEqual(p.input.category,.preference); XCTAssertEqual(p.input.value,pref); XCTAssertTrue(p.requiresReview); cases += 1
        } } }
        XCTAssertEqual(cases,200)
        for s in ["He prefers short answers","Could you remember?","Я не предпочитаю","I prefer?","I prefer tables?","I prefer\nlong answers"] { XCTAssertNil(ExplicitLearning.propose(userMessage:s,event:UUID())) }
    }
    func testAllMemoryCategories() async throws {
        let (e, _) = try make()
        for category in MemoryCategory.allCases { _ = try await e.record(input("value",predicate:category.rawValue,category:category),confirmedByUser:true) }
        let facts = await e.list(); XCTAssertEqual(Set(facts.map(\.category)),Set(MemoryCategory.allCases))
    }
}

extension UnderstandingTests {
    func testGraphAndPersonalizationIsolatedAndCurrent() async throws {
        let (a,_) = try make(); let (b,_) = try make()
        let f = try await a.record(input("Кратко"),confirmedByUser:true)
        _ = try await a.record(input("Accountant",predicate:"profession",category:.identity),confirmedByUser:true)
        _ = try await a.record(input("Unconfirmed",predicate:"goals",category:.goal))
        _ = try await a.record(input("Expired",predicate:"routine",category:.behavior,expires:Date(timeIntervalSince1970:1)),confirmedByUser:true)
        _ = try await b.record(input("Cross account"),confirmedByUser:true)
        let aFacts = await a.list(); let bFacts = await b.list(); let combined = aFacts+bFacts
        let graph = PersonalContextGraph.edges(facts:combined,scope:a.scope)
        XCTAssertEqual(graph.count,2); XCTAssertTrue(graph.contains { $0.factID == f.id })
        let p = PersonalizationProfile.derive(facts:combined,scope:a.scope)
        XCTAssertEqual(p.communication,"Кратко"); XCTAssertEqual(p.profession,"Accountant"); XCTAssertNil(p.goal); XCTAssertNil(p.routine)
        let prompt = DiscoveryEngine.next(facts:combined,scope:b.scope,language:"uz")
        XCTAssertEqual(prompt?.predicate,"profession"); XCTAssertTrue(prompt?.question.contains("ish") ?? false)
    }
    func testConcurrentMutationsSingleActor() async throws {
        let (e,_) = try make()
        try await withThrowingTaskGroup(of:Void.self) { group in
            for i in 0..<30 { group.addTask { _ = try await e.record(.init(category:.project,subject:"project",predicate:"fact-\(i)",value:"value-\(i)",source:.init(kind:.user,event:UUID())),confirmedByUser:true) } }
            try await group.waitForAll()
        }
        let facts = await e.list(); XCTAssertEqual(facts.count,30)
    }
    func testUzbekAndUntrustedImport() async throws {
        let proposal = ExplicitLearning.propose(userMessage:"Men dasturchi bo‘lib ishlayman",event:UUID())
        // U+2018 is supported below in the normalization pass.
        XCTAssertEqual(proposal?.input.value,"dasturchi")
        let (e,_) = try make()
        let data = try await e.exportLocal()
        do { try await e.restore(data,confirmedReplace:false); XCTFail() } catch { XCTAssertEqual(error as? MemoryError,.invalid) }
    }
}
