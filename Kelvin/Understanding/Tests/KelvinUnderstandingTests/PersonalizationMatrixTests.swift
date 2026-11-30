import Foundation
import XCTest
@testable import KelvinUnderstanding

final class PersonalizationMatrixTests: XCTestCase {
    // 200 end-to-end synthetic cases; not a representative free-form language benchmark.
    func testTwoHundredObserveApproveRetrieveCases() async throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:dir)}
        let account=UUID(), session=UnderstandingSession(account:account,directory:dir)
        let preferences=["brief answers","technical detail","structured reports","tables","examples","Russian","English","step-by-step explanations","plain language","no emojis"]
        let prefixes=["I prefer ","Remember: I prefer ","Я предпочитаю ","Запомни: я предпочитаю ","Я ПРЕДПОЧИТАЮ "]
        var count=0
        for prefix in prefixes { for value in preferences { for ending in ["",".","!", "  "] {
            let workspace=UUID(), e=try await session.engine(workspace:workspace)
            let event=UUID()
            guard case .pending(let id)=try await session.observeCommittedUserMessage(prefix+value+ending,messageID:event,workspace:workspace,learningEnabled:true) else {return XCTFail("No proposal \(count)")}
            let fact=try await e.review(id,approve:true)!
            XCTAssertEqual(fact.value,value)
            let profile=try await session.profile(workspace:workspace); XCTAssertEqual(profile.communication,value)
            let privateContext=try await session.modelContext(workspace:workspace,query:value,consent:true); XCTAssertEqual(String(decoding:privateContext,as:UTF8.self),"[]")
            try await e.allowModelSharing(fact.id,allowed:true)
            let context=try await session.modelContext(workspace:workspace,query:value,consent:true)
            XCTAssertTrue(String(decoding:context,as:UTF8.self).contains(value))
            let noConsent=try await session.modelContext(workspace:workspace,query:value,consent:false); XCTAssertEqual(String(decoding:noConsent,as:UTF8.self),"[]")
            count += 1
        } } }
        XCTAssertEqual(count,200)
    }
}
