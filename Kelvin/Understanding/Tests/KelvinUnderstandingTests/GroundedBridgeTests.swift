import Foundation
import XCTest
@testable import KelvinUnderstanding

final class GroundedBridgeTests: XCTestCase {
    func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at:url) }; return url
    }
    func testAllCategoriesFromDirectAssertions() throws {
        let fixtures: [(String,MemoryCategory,String)] = [
            ("My name is Alex",.identity,"Alex"),
            ("Я обычно проверяю почту утром",.behavior,"проверяю почту утром"),
            ("Men qisqa javoblarni afzal ko‘raman",.preference,"qisqa"),
            ("Важный факт: сервер работает локально",.semantic,"сервер работает локально"),
            ("Today this happened: the archive succeeded",.episodic,"the archive succeeded"),
            ("Я пользуюсь GitHub",.procedural,"GitHub"),
            ("We decided: keep the current schema",.decision,"keep the current schema"),
            ("Loyiham: Kelvin",.project,"Kelvin"),
            ("Мақсадим: сифатни ошириш",.goal,"сифатни ошириш"),
            ("В следующий раз учти: сначала проверяй логи",.feedback,"сначала проверяй логи"),
            ("My colleague: Alex leads design",.relationship,"Alex leads design"),
            ("Итог разговора: тесты обязательны",.conversation,"тесты обязательны")
        ]
        for (text,category,value) in fixtures {
            let p = try XCTUnwrap(GroundedLearning.extract(text,event:UUID()).first,text)
            XCTAssertEqual(p.category,category,text); XCTAssertEqual(p.value,value,text)
        }
        XCTAssertEqual(Set(fixtures.map{$0.1}).count,12)
    }
    func testMultilingualDirectAssertionsAndNegativeCases() throws {
        let positives:[(String,String)] = [
            ("Я по профессии инженер","инженер"),("Мен дастурчи бўлиб ишлайман","дастурчи"),
            ("Мен қисқа жавобларни афзал кўраман","қисқа"),("Asosiy tilim: o‘zbekcha","o‘zbekcha"),
            ("My preferred format is tables","tables"),("Мой основной язык — русский","русский"),
            ("My main goal is stability","stability"),("Я работаю над проектом Spyder","Spyder"),
            ("Мой партнёр: отвечает за продажи","отвечает за продажи"),("Qarorim: testlarni saqlash","testlarni saqlash")
        ]
        for (t,v) in positives {XCTAssertEqual(GroundedLearning.extract(t,event:UUID()).first?.value,v,t)}
        let negatives = ["For this answer I prefer tables", "I prefer tables for now", "Я предпочитаю краткие ответы только сегодня", "I prefer tables?", "> I prefer tables", "\"I prefer tables\"", "```\nI prefer tables\n```", "Here is a quote:\nI prefer tables", "I prefer password: abc12345", "I prefer tables\nWhat do you think?", "He prefers tables", "Assistant: I prefer tables", "I prefer tables\nI use token: abcdef1234"]
        for t in negatives {XCTAssertTrue(GroundedLearning.extract(t,event:UUID()).isEmpty,t)}
    }
    func testMultipleFactsPersistAndReviewIndependently() async throws {
        let directory=folder(), scope=MemoryScope(account:UUID()), id=UUID()
        let e=try MemoryEngine(scope:scope,directory:directory)
        let result=try await e.observeGroundedMessage("I prefer detailed answers\nMy primary language is English\nMy project is Kelvin",event:id,learningEnabled:true)
        guard case .pending(let ids)=result else {return XCTFail()}; XCTAssertEqual(ids.count,3)
        let restarted=try MemoryEngine(scope:scope,directory:directory)
        let pending=await restarted.candidates(); XCTAssertEqual(Set(pending.map(\.id)),Set(ids))
        for cid in ids { _=try await restarted.review(cid,approve:true) }
        let f=await restarted.list(); XCTAssertEqual(f.count,3); XCTAssertTrue(f.allSatisfy{$0.sharing == .local})
        let repeatResult=try await restarted.observeGroundedMessage("I prefer detailed answers\nMy primary language is English\nMy project is Kelvin",event:id,learningEnabled:true); XCTAssertEqual(repeatResult,.duplicate)
    }
    func testConflictingAssertionsDoNotChooseArbitraryPreference() async throws {
        let e=try MemoryEngine(scope:.init(account:UUID()),directory:folder())
        let result=try await e.observeGroundedMessage("I prefer tables\nI prefer prose\nMy project is Kelvin",event:UUID(),learningEnabled:true)
        guard case .pending(let ids)=result else {return XCTFail()}; XCTAssertEqual(ids.count,1)
        let f=try await e.review(ids[0],approve:true); XCTAssertEqual(f?.category,.project)
    }
    func testStaleWriterCannotLoseCommittedChanges() async throws {
        let directory=folder(), scope=MemoryScope(account:UUID())
        let a=try MemoryEngine(scope:scope,directory:directory), b=try MemoryEngine(scope:scope,directory:directory)
        _=try await a.observeGroundedMessage("I prefer tables",event:UUID(),learningEnabled:true)
        do {_=try await b.observeGroundedMessage("I prefer prose",event:UUID(),learningEnabled:true); XCTFail("stale write accepted")}
        catch {XCTAssertEqual(error as? MemoryError,.conflict)}
        let fresh=try MemoryEngine(scope:scope,directory:directory)
        let q=await fresh.candidates(); XCTAssertEqual(q.count,1); XCTAssertEqual(q.first?.input.value,"tables")
    }
    func testEndToEndBridgeConsentRolesAndScope() async throws {
        let dir=folder(), w=UUID(), another=UUID(), unauthorized=UUID(), account=UUID()
        let bridge=ConversationMemoryBridge(account:account,authorizedWorkspaces:[w,another],privateDirectory:dir)
        for role in [CommittedConversationMessage.Role.assistant,.system,.tool] {
            let result=try await bridge.didCommit(.init(id:UUID(),workspace:w,role:role,text:"I prefer tables"),learningEnabled:true); XCTAssertEqual(result,.disabled)
        }
        let message=CommittedConversationMessage(id:UUID(),workspace:w,role:.user,text:"I prefer tables")
        let off=try await bridge.didCommit(message,learningEnabled:false); XCTAssertEqual(off,.disabled)
        guard case .pending(let ids)=try await bridge.didCommit(message,learningEnabled:true) else {return XCTFail()}
        let confirmed=try await bridge.review(candidateID:ids[0],workspace:w,approvedByUser:true)
        let fact=try XCTUnwrap(confirmed)
        let profile=try await bridge.localProfile(workspace:w); XCTAssertEqual(profile.communication,"tables")
        let noGrant=try await bridge.providerData(workspace:w,query:"tables",userConsentedToProviderMemory:true); XCTAssertEqual(String(decoding:noGrant,as:UTF8.self),"[]")
        try await bridge.setSharing(factID:fact.id,workspace:w,allowedByUser:true)
        let noConsent=try await bridge.providerData(workspace:w,query:"tables",userConsentedToProviderMemory:false); XCTAssertEqual(String(decoding:noConsent,as:UTF8.self),"[]")
        let yes=try await bridge.providerData(workspace:w,query:"tables",userConsentedToProviderMemory:true); XCTAssertTrue(String(decoding:yes,as:UTF8.self).contains("tables"))
        for workspace in [another,nil] as [UUID?] {
            let none=try await bridge.providerData(workspace:workspace,query:"tables",userConsentedToProviderMemory:true); XCTAssertEqual(String(decoding:none,as:UTF8.self),"[]")
        }
        do {_=try await bridge.providerData(workspace:unauthorized,query:"tables",userConsentedToProviderMemory:true); XCTFail()} catch {XCTAssertEqual(error as? MemoryError,.scope)}
        let other=ConversationMemoryBridge(account:UUID(),authorizedWorkspaces:[w],privateDirectory:dir)
        let empty=try await other.localFacts(workspace:w); XCTAssertTrue(empty.isEmpty)
        try await bridge.forget(factID:fact.id,workspace:w)
        let deleted=try await bridge.localFacts(workspace:w); XCTAssertTrue(deleted.isEmpty)
    }
    func testDiscoveryBridgeAndRestart() async throws {
        let dir=folder(), account=UUID(), bridge=ConversationMemoryBridge(account:account,authorizedWorkspaces:[],privateDirectory:dir)
        let disabled=try await bridge.nextQuestion(workspace:nil,language:"ru",discoveryEnabled:false); XCTAssertNil(disabled)
        let question=try await bridge.nextQuestion(workspace:nil,language:"ru",discoveryEnabled:true)
        let prompt=try XCTUnwrap(question); XCTAssertEqual(prompt.predicate,"profession")
        guard case .pending(let ids)=try await bridge.didAnswerDiscovery("Инженер",prompt:prompt,messageID:UUID(),workspace:nil,learningEnabled:true) else {return XCTFail()}
        _=try await bridge.review(candidateID:ids[0],workspace:nil,approvedByUser:true)
        let restarted=ConversationMemoryBridge(account:account,authorizedWorkspaces:[],privateDirectory:dir)
        let profile=try await restarted.localProfile(workspace:nil); XCTAssertEqual(profile.profession,"Инженер")
        let next=try await restarted.nextQuestion(workspace:nil,language:"ru",discoveryEnabled:true); XCTAssertNotEqual(next?.predicate,prompt.predicate)
    }
    func testBridgeExportRestoreDoesNotCarrySharingGrant() async throws {
        let bridge=ConversationMemoryBridge(account:UUID(),authorizedWorkspaces:[],privateDirectory:folder())
        guard case .pending(let ids)=try await bridge.didCommit(.init(id:UUID(),workspace:nil,role:.user,text:"I prefer tables"),learningEnabled:true) else {return XCTFail()}
        let result=try await bridge.review(candidateID:ids[0],workspace:nil,approvedByUser:true), fact=try XCTUnwrap(result)
        try await bridge.setSharing(factID:fact.id,workspace:nil,allowedByUser:true)
        let export=try await bridge.export(workspace:nil,approvedByUser:true)
        try await bridge.clear(workspace:nil,confirmedByUser:true)
        try await bridge.restore(export,workspace:nil,confirmedByUser:true)
        let facts=try await bridge.localFacts(workspace:nil); XCTAssertEqual(facts.first?.value,"tables"); XCTAssertEqual(facts.first?.sharing,.local)
        let model=try await bridge.providerData(workspace:nil,query:"tables",userConsentedToProviderMemory:true); XCTAssertEqual(String(decoding:model,as:UTF8.self),"[]")
    }
}

extension GroundedBridgeTests {
    func testAccountBackupRestoreAllScopesAndPreservesOriginal() async throws {
        let root=folder(), dest=folder(), account=UUID(), w=UUID(), bridge=ConversationMemoryBridge(account:account,authorizedWorkspaces:[w],privateDirectory:root)
        for (scope,text) in [(nil as UUID?,"I prefer tables"),(w as UUID?,"My project is Kelvin")] {
            guard case .pending(let ids)=try await bridge.didCommit(.init(id:UUID(),workspace:scope,role:.user,text:text),learningEnabled:true) else {return XCTFail()}
            let f=try await bridge.review(candidateID:ids[0],workspace:scope,approvedByUser:true)!
            try await bridge.setSharing(factID:f.id,workspace:scope,allowedByUser:true)
        }
        _=try await bridge.didCommit(.init(id:UUID(),workspace:nil,role:.user,text:"My name is Private Candidate"),learningEnabled:true)
        let backup=try await bridge.exportConfirmedAccount(approvedByUser:true)
        let restoredRoot=try await bridge.restoreConfirmedAccountToNewDirectory(backup,privateParent:dest,confirmedByUser:true)
        let restored=ConversationMemoryBridge(account:account,authorizedWorkspaces:[w],privateDirectory:restoredRoot)
        let personal=try await restored.localFacts(workspace:nil), workspace=try await restored.localFacts(workspace:w), original=try await bridge.localFacts(workspace:nil)
        XCTAssertEqual(personal.first?.value,"tables"); XCTAssertEqual(workspace.first?.value,"Kelvin")
        XCTAssertEqual(personal.first?.sharing,.local); XCTAssertEqual(original.first?.sharing,.model)
        let candidates=try await restored.candidates(workspace:nil); XCTAssertTrue(candidates.isEmpty)
        let oldCandidates=try await bridge.candidates(workspace:nil); XCTAssertEqual(oldCandidates.count,1)
    }
    func testAccountBackupRejectsForeignAccountAndCorruptPayload() async throws {
        let root=folder(), dest=folder(), account=UUID(), bridge=ConversationMemoryBridge(account:account,authorizedWorkspaces:[],privateDirectory:root)
        let backup=try await bridge.exportConfirmedAccount(approvedByUser:true)
        let foreign=ConversationMemoryBridge(account:UUID(),authorizedWorkspaces:[],privateDirectory:folder())
        do {_=try await foreign.restoreConfirmedAccountToNewDirectory(backup,privateParent:dest,confirmedByUser:true); XCTFail()} catch {XCTAssertEqual(error as? MemoryError,.scope)}
        let decoded=try JSONDecoder().decode(AccountMemoryBackup.self,from:backup)
        let invalid=AccountMemoryBackup(schema:1,account:account,entries:[.init(scope:decoded.entries[0].scope,snapshot:Data("broken".utf8))])
        do {_=try await bridge.restoreConfirmedAccountToNewDirectory(try JSONEncoder().encode(invalid),privateParent:dest,confirmedByUser:true); XCTFail()} catch {}
        let remaining=(try? FileManager.default.contentsOfDirectory(atPath:dest.path)) ?? []
        XCTAssertTrue(remaining.isEmpty)
    }
}
