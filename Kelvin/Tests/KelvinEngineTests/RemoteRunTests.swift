import Foundation
import XCTest
@testable import KelvinEngine

private struct RemoteTestCipher: DataCipher { func seal(_ data:Data) throws -> Data { Data(data.map{$0 ^ 0xC7}) }; func open(_ data:Data) throws -> Data { try seal(data) } }
final class RemoteRunTests:XCTestCase {
    private func prepared() throws -> RemoteRun { try RemoteRun(workspace:UUID(),origin:"wss://gateway.example",prompt:"Inspect approved repository") }
    private func running() throws -> RemoteRun { var run = try prepared(); try run.markSubmitting(); try run.acknowledge("actual-run"); return run }
    private func frame(_ value:[String:Any]) throws -> Data { try JSONSerialization.data(withJSONObject:value) }
    func testSubmissionUsesDurableIDAndOnlyPrompt() throws {
        var run = try prepared(); XCTAssertThrowsError(try RemoteWire.submit(run,requestID:"request")); try run.markSubmitting()
        let f = try RemoteWire.object(RemoteWire.submit(run,requestID:"request")), p = try XCTUnwrap(f["params"] as? [String:Any])
        XCTAssertEqual(Set(p.keys),["sessionKey","message","idempotencyKey","deliver"]); XCTAssertEqual(p["message"] as? String,run.prompt); XCTAssertEqual(p["sessionKey"] as? String,run.sessionKey); XCTAssertEqual(p["idempotencyKey"] as? String,run.submissionID); XCTAssertEqual(p["deliver"] as? Bool,false)
        run.connectionLost(); XCTAssertThrowsError(try run.markSubmitting()); XCTAssertThrowsError(try RemoteWire.submit(run,requestID:"request"))
    }
    func testScopesRejectBroadGrants() throws {
        let response = try frame(["type":"res","id":"x","ok":true,"payload":["type":"hello-ok","protocol":GatewayContract.protocolVersion,"auth":["role":"operator","scopes":[RemoteWire.scope]],"server":["version":"test"]]])
        XCTAssertEqual(try GatewayContract.verifyHello(response,requestID:"x",scope:RemoteWire.scope),"test"); XCTAssertThrowsError(try GatewayContract.verifyHello(response,requestID:"x"))
        let broad = try frame(["type":"res","id":"x","ok":true,"payload":["type":"hello-ok","protocol":GatewayContract.protocolVersion,"auth":["role":"operator","scopes":[RemoteWire.scope,"operator.admin"]],"server":["version":"test"]]])
        XCTAssertThrowsError(try GatewayContract.verifyHello(broad,requestID:"x",scope:RemoteWire.scope))
        XCTAssertThrowsError(try GatewayContract.signingBytes(deviceID:"id",token:"token",challenge:.init(nonce:"n",timestamp:1),scope:"operator.admin"))
    }
    func testStopTargetsAcknowledgedIDAndNeverClaimsSuccessFromAck() throws {
        var run = try running(); try run.requestStop()
        let f = try RemoteWire.object(RemoteWire.stop(run,requestID:"s")), p = try XCTUnwrap(f["params"] as? [String:Any]); XCTAssertEqual(p["runId"] as? String,"actual-run"); XCTAssertEqual(p["sessionKey"] as? String,run.sessionKey)
        XCTAssertEqual(try RemoteWire.stopAcknowledged(frame(["type":"res","id":"s","ok":true,"payload":["aborted":true,"runIds":["other"]]]),requestID:"s",runID:"actual-run"),false)
        XCTAssertEqual(try RemoteWire.stopAcknowledged(frame(["type":"res","id":"s","ok":true,"payload":["aborted":true,"runIds":["actual-run"]]]),requestID:"s",runID:"actual-run"),true)
        XCTAssertEqual(run.phase,.stopping); run.connectionLost(); XCTAssertEqual(run.phase,.uncertain)
        try run.apply(.init(sessionKey:run.sessionKey,runID:"actual-run",state:.aborted,text:nil)); XCTAssertEqual(run.phase,.aborted)
    }
    func testRejectForeignRunAndSessionAndStaleTerminal() throws {
        var run = try running(); XCTAssertThrowsError(try run.apply(.init(sessionKey:"agent:main:other",runID:"actual-run",state:.final,text:"foreign"))); XCTAssertThrowsError(try run.apply(.init(sessionKey:run.sessionKey,runID:"wrong",state:.final,text:"foreign")))
        try run.apply(.init(sessionKey:run.sessionKey,runID:"actual-run",state:.delta,text:"partial")); XCTAssertNil(run.reply); XCTAssertEqual(run.phase,.running)
        try run.apply(.init(sessionKey:run.sessionKey,runID:"actual-run",state:.final,text:"result")); XCTAssertEqual(run.phase,.replyReceived); XCTAssertEqual(run.reply,"result"); XCTAssertThrowsError(try run.apply(.init(sessionKey:run.sessionKey,runID:"actual-run",state:.error,text:nil)))
    }
    func testParsingIgnoresToolDataAndUnknownEvents() throws {
        let run = try running(), data = try frame(["type":"event","event":"chat","payload":["runId":"actual-run","sessionKey":run.sessionKey,"state":"final","message":["role":"assistant","content":[["type":"text","text":"answer"],["type":"toolCall","text":"hidden tool arguments"]]]]])
        XCTAssertEqual(try RemoteWire.event(data)?.text,"answer")
        XCTAssertNil(try RemoteWire.event(frame(["type":"event","event":"tick"])))
        XCTAssertNil(try RemoteWire.acknowledgment(frame(["type":"res","id":"other","ok":true]),requestID:"mine"))
        XCTAssertThrowsError(try RemoteWire.acknowledgment(frame(["type":"res","id":"mine","ok":true]),requestID:"mine"))
    }
    func testEncryptedJournalRecoveryAndCAS() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); defer {try? FileManager.default.removeItem(at:dir)}
        let file = dir.appendingPathComponent("db"), store = try MemoryStore(file:file,cipher:RemoteTestCipher()), a = try await store.createWorkspace("A"), b = try await store.createWorkspace("B")
        let original = try RemoteRun(workspace:a.id,origin:"wss://gateway.example",prompt:"private sentinel")
        do { try await store.createRemoteRun(original,workspace:b.id); XCTFail("cross workspace") } catch {}
        try await store.createRemoteRun(original,workspace:a.id); var sent = original; try sent.markSubmitting(); try await store.updateRemoteRun(previous:original,next:sent)
        do { try await store.updateRemoteRun(previous:original,next:sent); XCTFail("stale") } catch {}
        let other = try await store.remoteRuns(workspace:b.id); XCTAssertTrue(other.isEmpty); XCTAssertNil(try Data(contentsOf:file).range(of:Data(original.prompt.utf8)))
        let reopened = try MemoryStore(file:file,cipher:RemoteTestCipher()); try await reopened.recoverRemoteRuns(); let saved = try await reopened.remoteRuns(workspace:a.id); XCTAssertEqual(saved.first?.phase,.uncertain); XCTAssertEqual(saved.first?.submissionID,original.submissionID)
    }
    func testRejectsInvalidOriginAndSlashCommands() throws { XCTAssertThrowsError(try RemoteRun(workspace:UUID(),origin:"ws://gateway.example",prompt:"hi")); XCTAssertThrowsError(try RemoteRun(workspace:UUID(),origin:"wss://gateway.example",prompt:" /config set")); XCTAssertThrowsError(try RemoteRun(workspace:UUID(),origin:"wss://gateway.example",prompt:"")) }
}
extension RemoteRunTests {
    func testPreviewIsBoundToRunAndWithholdsSecretSuffix() throws {
        var run = try RemoteRun(workspace:UUID(),origin:"wss://gateway.example",prompt:"check"); try run.markSubmitting(); try run.acknowledge("run1")
        let event = RemoteEvent(sessionKey:run.sessionKey,runID:"run1",state:.delta,text:"Working SEC")
        XCTAssertEqual(try RemoteWire.preview(event,run:run,protectedValues:["SECRET"]),"Working ")
        XCTAssertNil(try RemoteWire.preview(.init(sessionKey:"other",runID:"run1",state:.delta,text:"other"),run:run,protectedValues:[]))
        XCTAssertNil(try RemoteWire.preview(.init(sessionKey:run.sessionKey,runID:"other",state:.delta,text:"other"),run:run,protectedValues:[]))
        XCTAssertThrowsError(try RemoteWire.preview(.init(sessionKey:run.sessionKey,runID:"run1",state:.delta,text:"SECRET"),run:run,protectedValues:["SECRET"]))
    }
}
