import Foundation
import XCTest
@testable import KelvinEngine
private struct LocalTaskTestCipher: DataCipher { func seal(_ data:Data) throws -> Data { Data(data.map{$0 ^ 0x91}) }; func open(_ data:Data) throws -> Data { try seal(data) } }
final class LocalTaskTests: XCTestCase {
    private let sha = String(repeating:"a",count:40)
    func testApprovalAndBoundedRetry() throws {
        var t = try LocalTask(workspace:UUID(),skill:.githubStatus(owner:"owner",repository:"repo",sha:sha))
        XCTAssertThrowsError(try t.begin()); try t.approve(); try t.begin(); try t.pause(); XCTAssertThrowsError(try t.finish("stale")); try t.resume(); try t.begin(); try t.fail(); try t.resume(); try t.begin(); try t.fail(); XCTAssertThrowsError(try t.resume())
    }
    func testCSVExactDifferences() throws {
        let result = try LocalSkillExecutor.reconcile("id,amount\na,1.10\nb,3\n","id,amount\na,1.1\nc,4\n")
        XCTAssertTrue(result.contains("3 unique IDs; 2 differences")); XCTAssertTrue(result.contains("b: 3 / missing")); XCTAssertTrue(result.contains("c: missing / 4")); XCTAssertThrowsError(try LocalSkillExecutor.csv("id,amount\na,1\na,2"))
    }
    func testCommandValidation() throws {
        XCTAssertEqual(try LocalSkill.command("/github owner/repo \(sha)"),.githubStatus(owner:"owner",repository:"repo",sha:sha)); XCTAssertThrowsError(try LocalSkill.command("/github ../repo \(sha)")); XCTAssertThrowsError(try LocalSkill.command("/github owner/repo main")); XCTAssertTrue(LocalIntelligence.isLocalCommand("/github owner/repo \(sha)"))
    }
    func testGitHubReportIsNotBuildConfirmation() throws {
        let data = try JSONSerialization.data(withJSONObject:["total_count":1,"workflow_runs":[["id":3,"head_sha":sha,"status":"completed","conclusion":"failure"]]])
        XCTAssertTrue(try LocalSkillExecutor.githubReport(data,sha:sha).contains("failure")); XCTAssertThrowsError(try LocalSkillExecutor.githubReport(data,sha:String(repeating:"b",count:40)))
    }
    func testAtomicProposalAndRecovery() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); defer{try? FileManager.default.removeItem(at:dir)}
        let file = dir.appendingPathComponent("db"), store = try MemoryStore(file:file,cipher:LocalTaskTestCipher()), a = try await store.createWorkspace("A"), b = try await store.createWorkspace("B"), c = try await store.createConversation(workspace:a.id,title:"Chat")
        let request = try await store.beginRequest(Message(role:.user,text:"/github owner/repo \(sha)"),conversation:c.id,workspace:a.id)
        let skill = try LocalSkill.command("/github owner/repo \(sha)"), task = try LocalTask(workspace:a.id,skill:skill,id:request.id)
        do {try await store.createLocalTask(task,workspace:b.id); XCTFail("cross workspace")} catch {}
        try await store.finishRequest(request,response:Message(role:.assistant,text:"Prepared"),proposedTask:task)
        do {try await store.finishRequest(request,response:Message(role:.assistant,text:"Again"),proposedTask:task); XCTFail("duplicate")} catch {}
        var queued = task; try queued.approve(); try await store.updateLocalTask(previous:task,next:queued); var running = queued; try running.begin(); try await store.updateLocalTask(previous:queued,next:running)
        let reopened = try MemoryStore(file:file,cipher:LocalTaskTestCipher()); try await reopened.recoverLocalTasks(); let rows = try await reopened.localTasks(workspace:a.id), other = try await reopened.localTasks(workspace:b.id)
        XCTAssertEqual(rows.first?.phase,.interrupted); XCTAssertTrue(other.isEmpty); try await reopened.removeLocalTask(task.id,workspace:a.id)
        let remaining = try await reopened.localTasks(workspace:a.id); XCTAssertTrue(remaining.isEmpty)
    }
    func testVaultSummaryExcludesSecret() throws { let item = try VaultItem(workspace:UUID(),kind:.password,title:"Site",username:"user",secret:"secret-value"); XCTAssertEqual(item.summary.id,item.id); XCTAssertFalse(String(describing:item.summary).contains(item.secret)); XCTAssertThrowsError(try VaultItem(workspace:UUID(),kind:.password,title:"",username:"",secret:"secret")) }
}
