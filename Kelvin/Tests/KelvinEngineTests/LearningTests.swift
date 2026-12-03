import Foundation
import XCTest
@testable import KelvinEngine

private struct LearningTestCipher: DataCipher {
    func seal(_ data: Data) throws -> Data { Data(data.map{$0 ^ 0x51}) }
    func open(_ data: Data) throws -> Data { try seal(data) }
}
final class LearningTests: XCTestCase {
    private func location() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("learning-"+UUID().uuidString).appendingPathComponent("memory-v1.enc") }
    private func run(_ store:MemoryStore,_ task:LocalTask, result:String? = nil, fail:Bool = false) async throws -> LocalTask {
        try await store.createLocalTask(task,workspace:task.workspaceID)
        var q = task; try q.approve(); try await store.updateLocalTask(previous:task,next:q)
        var r = q; try r.begin(); try await store.updateLocalTask(previous:q,next:r)
        var done = r
        if fail { try done.fail("fixture failure") }
        else { let value: String; if let result { value = result } else { value = try await LocalSkillExecutor.execute(r.skill) }; try done.finish(value) }
        try await store.updateLocalTask(previous:r,next:done); return done
    }
    func test300IndependentExpectedOutputs() throws {
        var count = 0
        for op in LearningOperation.allCases {
            let plan = try LearningPlan(name:"fixture",operations:[op]); let cases = LearningEvaluation.fixtures(op)
            XCTAssertEqual(cases.count,10)
            for fixture in cases { XCTAssertEqual(try plan.execute(fixture.input),fixture.expected,"\(op): \(fixture.input)"); count += 1 }
        }
        XCTAssertEqual(count,300)
    }
    func testCompositionsOnNewData() throws {
        let p = try LearningPlan(name:"clean-logs",operations:[.normalizeNewlines,.errorLines,.stripTrailingSpace,.uniqueLines,.sortLines])
        XCTAssertEqual(try p.execute("warn\r\nERROR z  \r\nERROR a\r\nERROR z\r\n"),"ERROR a\nERROR z")
        let q = try LearningPlan(name:"deduplicate",operations:[.lower,.wordsToLines,.uniqueLines,.sortLines,.joinLines])
        XCTAssertEqual(try q.execute("BANANA apple Apple pear"),"apple banana pear")
        let r = try LearningPlan(name:"json-record-count",operations:[.jsonCompact,.jsonCount])
        XCTAssertEqual(try r.execute(" [ 1, 2, 3, 4 ] "),"4")
        let pretty = try LearningOperation.jsonPretty.apply("{\"z\":1,\"a\":[2]}")
        XCTAssertEqual(try LearningOperation.jsonCompact.apply(pretty),"{\"a\":[2],\"z\":1}")
    }
    func testUntrustedAndBoundedPlans() throws {
        XCTAssertThrowsError(try LearningPlan(name:"../escape",operations:[.lower]))
        XCTAssertThrowsError(try LearningPlan(name:"x",operations:[]))
        XCTAssertThrowsError(try LearningPlan(name:"x",operations:Array(repeating:.lower,count:9)))
        XCTAssertThrowsError(try LearningPlan.decodePortable(Data(#"{"format":2,"name":"x","operations":["lower"]}"#.utf8)))
        XCTAssertThrowsError(try LearningPlan.decodePortable(Data(#"{"format":1,"name":"x","operations":["shell"]}"#.utf8)))
        XCTAssertThrowsError(try LearningCommand.parse("/learn test curl\nsecret"))
        XCTAssertThrowsError(try LearningCommand.parse("/learn test lower|\na"))
        XCTAssertThrowsError(try LearningCommand.parse("/skill test"))
        XCTAssertThrowsError(try LearningCommand.parse(""))
        XCTAssertThrowsError(try LearningOperation.lower.apply(String(repeating:"a",count:100_001)))
        XCTAssertThrowsError(try LearningOperation.csvTotal.apply("id,amount\na,1\na,2"))
        XCTAssertThrowsError(try LearningOperation.jsonKeys.apply("[]"))
        XCTAssertThrowsError(try LearningOperation.jsonCount.apply("1"))
        XCTAssertEqual(try LearningOperation.csvTotal.apply("id,amount\na,0.1\nb,0.2\nc,-0.01"),"0.29")
        XCTAssertEqual(try LearningOperation.errorLines.apply("terror\nno errors\nERROR: build"),"ERROR: build")
    }
    func testPortablePlanAndCommands() throws {
        let plan = try LearningPlan(name:"x",operations:[.trim,.lower]); let data = try plan.portableData()
        XCTAssertEqual(try LearningPlan.decodePortable(data),plan)
        XCTAssertEqual(try LearningCommand.parse("/learn x trim|lower\n A \n B "),.teach(plan," A \n B "))
        XCTAssertEqual(try LearningCommand.parse("/skill x\nB"),.reuse("x","B"))
        XCTAssertEqual(try LearningCommand.parse("/skills"),.list)
        XCTAssertEqual(try LearningCommand.parse("/skill-catalog"),.catalog)
        XCTAssertTrue(LocalIntelligence.isLocalCommand("/learn x trim\nA"))
        XCTAssertFalse(LearningCommand.recognizes("Tell me /learn"))
        XCTAssertThrowsError(try LocalIntelligence.execute("/skill x\na",workspace:UUID(),records:[]))
    }
    func testAcquisitionReuseVersioningPersistenceAndIsolation() async throws {
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let store = try MemoryStore(file:url,cipher:LearningTestCipher()), w = try await store.createWorkspace("one"), other = try await store.createWorkspace("two")
        let plan = try LearningPlan(name:"clean",operations:[.trim,.lower])
        func task(_ plan:LearningPlan,_ input:String) throws -> LocalTask { try .init(workspace:w.id,skill:.learning(plan:plan,input:input,revision:nil)) }
        let first = try await run(store,task(plan," PRIVATE FIRST "))
        var ledger = try await store.learningLedger(workspace:w.id)
        XCTAssertEqual(ledger.revisions.count,1); let v1 = try XCTUnwrap(ledger.revisions.first)
        XCTAssertEqual(v1.status,.candidate); XCTAssertEqual(v1.evidence,[first.id]); XCTAssertEqual(v1.fixtureCount,20)
        do { try await store.changeLearnedRevision(v1.id,workspace:w.id,activate:true); XCTFail("one sample") } catch {}
        _ = try await run(store,task(plan," PRIVATE FIRST "))
        ledger = try await store.learningLedger(workspace:w.id); XCTAssertEqual(ledger.revisions[0].evidence.count,1)
        _ = try await run(store,task(plan," PRIVATE SECOND "))
        try await store.changeLearnedRevision(v1.id,workspace:w.id,activate:true)
        let replay = try await store.learnedTask(name:"clean",input:" THIRD ",workspace:w.id)
        let done = try await run(store,replay); XCTAssertEqual(done.result,"third")
        ledger = try await store.learningLedger(workspace:w.id); XCTAssertEqual(ledger.revisions[0].replayCount,1)
        let encoded = String(decoding:try JSONEncoder().encode(ledger),as:UTF8.self); XCTAssertFalse(encoded.contains("PRIVATE")); XCTAssertFalse(encoded.contains("THIRD"))
        let empty = try await store.learningLedger(workspace:other.id); XCTAssertTrue(empty.revisions.isEmpty)
        do { _ = try await store.learnedTask(name:"clean",input:"data",workspace:other.id); XCTFail("cross workspace") } catch {}
        let v2Plan = try LearningPlan(name:"clean",operations:[.trim,.upper])
        _ = try await run(store,task(v2Plan,"one")); _ = try await run(store,task(v2Plan,"two"))
        ledger = try await store.learningLedger(workspace:w.id); let v2 = try XCTUnwrap(ledger.revisions.last); XCTAssertEqual(v2.version,2)
        try await store.changeLearnedRevision(v2.id,workspace:w.id,activate:true)
        let pending = try await store.learnedTask(name:"clean",input:"will cancel",workspace:w.id); try await store.createLocalTask(pending,workspace:w.id)
        try await store.changeLearnedRevision(v1.id,workspace:w.id,activate:true)
        let rows = try await store.localTasks(workspace:w.id); XCTAssertEqual(rows.first{$0.id == pending.id}?.phase,.cancelled)
        try await store.changeLearnedRevision(v2.id,workspace:w.id,activate:false)
        do { try await store.changeLearnedRevision(v2.id,workspace:w.id,activate:true); XCTFail("revoked") } catch {}
        let reopened = try MemoryStore(file:url,cipher:LearningTestCipher()), restored = try await reopened.learningLedger(workspace:w.id)
        XCTAssertEqual(restored.revisions.map(\.status),[.active,.revoked]); XCTAssertEqual(restored.completedRuns,6)
        let newTask = try await reopened.learnedTask(name:"clean",input:" FINAL ",workspace:w.id)
        let final = try await run(reopened,newTask); XCTAssertEqual(final.result,"final")
    }
    func testPersonalBackupRestoresSkillsAsInertDrafts() async throws {
        let url = location(), targetURL = location()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()); try? FileManager.default.removeItem(at: targetURL.deletingLastPathComponent()) }
        let source = try MemoryStore(file: url, cipher: LearningTestCipher())
        let w = try await source.createWorkspace("Test")
        let plan = try LearningPlan(name: "clean", operations: [.trim,.lower])
        for sample in [" TEST A ", " TEST B "] {
            _ = try await run(source, LocalTask(workspace: w.id, skill: .learning(plan: plan, input: sample, revision: nil)))
        }
        let ledger = try await source.learningLedger(workspace: w.id)
        let revision = try XCTUnwrap(ledger.revisions.first)
        try await source.changeLearnedRevision(revision.id, workspace: w.id, activate: true)
        let conversation = try await source.createConversation(workspace: w.id, title: "Private chat")
        try await source.append(.init(role: .user, text: "Private fixture"), conversation: conversation.id, workspace: w.id)
        let bytes = try await source.exportPersonalMemory()
        let bundle = try PersonalMemoryBundle.read(bytes)
        XCTAssertEqual(bundle.version, 2)
        XCTAssertEqual(bundle.skillDrafts?.first?.plans, [plan])
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("TEST A"))
        let target = try MemoryStore(file: targetURL, cipher: LearningTestCipher())
        do { _ = try await target.importPersonalMemory(bytes, protectedValues: ["clean"]); XCTFail("protected skill name accepted") } catch {}
        let empty = await target.workspaces(); XCTAssertTrue(empty.isEmpty)
        _ = try await target.importPersonalMemory(bytes, protectedValues: [])
        let restored = try await target.learningLedger(workspace: w.id)
        XCTAssertEqual(restored.recoveryDrafts, [plan]); XCTAssertTrue(restored.revisions.isEmpty); XCTAssertTrue(restored.learnedIntents.isEmpty)
        let tasks = try await target.localTasks(workspace: w.id); XCTAssertTrue(tasks.isEmpty)
        let chats = try await target.conversations(w.id); XCTAssertEqual(chats.first?.localOnly, true)
        do { _ = try await target.learnedTask(name: "clean", input: "sample", workspace: w.id); XCTFail("restored draft executed") } catch {}
        let reopened = try MemoryStore(file: targetURL, cipher: LearningTestCipher())
        let persisted = try await reopened.learningLedger(workspace: w.id); XCTAssertEqual(persisted.recoveryDrafts, [plan])
        let reexport = try await reopened.exportPersonalMemory(); XCTAssertEqual(try PersonalMemoryBundle.read(reexport).skillDrafts?.first?.plans, [plan])
    }
    func testPersonalBackupRejectsInvalidDraftMappings() async throws {
        let url = location(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try MemoryStore(file: url, cipher: LearningTestCipher())
        let w = Workspace(name: "Imported")
        let archive = MemoryArchive(version: 1, workspace: w, records: [], conversations: [])
        let plan = try LearningPlan(name: "clean", operations: [.trim])
        for drafts in [[PersonalMemoryBundle.SkillDrafts(workspaceID: UUID(), plans: [plan])], [.init(workspaceID: w.id, plans: [plan, plan])], [.init(workspaceID: w.id, plans: [])]] {
            let bytes = try JSONEncoder().encode(PersonalMemoryBundle(archives: [archive], skillDrafts: drafts))
            do { _ = try await store.importPersonalMemory(bytes, protectedValues: []); XCTFail("bad mapping accepted") } catch {}
            let workspaces = await store.workspaces(); XCTAssertTrue(workspaces.isEmpty)
        }
    }
    func testNoAcquisitionFromFailureOrFabricatedSuccess() async throws {
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let store = try MemoryStore(file:url,cipher:LearningTestCipher()), w = try await store.createWorkspace("one"), plan = try LearningPlan(name:"x",operations:[.upper])
        let t = try LocalTask(workspace:w.id,skill:.learning(plan:plan,input:"abc",revision:nil))
        _ = try await run(store,t,fail:true)
        let fake = try LocalTask(workspace:w.id,skill:.learning(plan:plan,input:"abc",revision:nil))
        do { _ = try await run(store,fake,result:"FABRICATED"); XCTFail("fabricated") } catch {}
        let ledger = try await store.learningLedger(workspace:w.id); XCTAssertTrue(ledger.revisions.isEmpty); XCTAssertEqual(ledger.failedRuns,1); XCTAssertEqual(ledger.completedRuns,0)
        let reopen = try MemoryStore(file:url,cipher:LearningTestCipher()); try await reopen.recoverLocalTasks(); let rows = try await reopen.localTasks(workspace:w.id); XCTAssertEqual(rows.first{$0.id == fake.id}?.phase,.interrupted)
    }
    func testConversationProposalIsDurableAndLocal() async throws {
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let s = try MemoryStore(file:url,cipher:LearningTestCipher()), w = try await s.createWorkspace("w"), c = try await s.createConversation(workspace:w.id,title:"local")
        let text = "/learn clean trim|lower\n NEW INPUT "; try await s.markConversationLocal(c.id,workspace:w.id)
        let request = try await s.beginRequest(.init(role:.user,text:text),conversation:c.id,workspace:w.id,learningEnabled:false)
        guard case .teach(let plan,let input) = try LearningCommand.parse(text) else { return XCTFail() }
        let task = try LocalTask(workspace:w.id,skill:.learning(plan:plan,input:input,revision:nil),id:request.id)
        try await s.finishRequest(request,response:.init(role:.assistant,text:"Prepared"),proposedTask:task)
        let rows = try await s.localTasks(workspace:w.id), snapshot = try await s.snapshot(w.id)
        XCTAssertEqual(rows,[task]); XCTAssertEqual(snapshot.conversations.first?.localOnly,true)
        let ledger = try await s.learningLedger(workspace:w.id); XCTAssertTrue(ledger.revisions.isEmpty)
    }
    func testCancellation() async throws {
        let plan = try LearningPlan(name:"x",operations:[.sortLines,.upper])
        let task = Task { try await Task.sleep(nanoseconds:10_000_000); return try plan.execute("x") }; task.cancel()
        do { _ = try await task.value; XCTFail("cancelled") } catch is CancellationError {}
    }
}

extension LearningTests {
    func testInferenceFromExamplesAndHeldOutData() throws {
        let samples: [LearningInference.Example] = [.init(input:"  A B  ",expected:"a b"),.init(input:"  X Y  ",expected:"x y")]
        let check = LearningInference.Example(input:"  Z Q  ",expected:"z q")
        let plans = try LearningInference.candidates(name:"infer",training:samples,holdout:check)
        XCTAssertFalse(plans.isEmpty); XCTAssertTrue(plans.allSatisfy{$0.operations.count == 2})
        XCTAssertTrue(plans.contains{$0.operations == [.trim,.lower] || $0.operations == [.lower,.trim]})
        for plan in plans { XCTAssertEqual(try plan.execute("  F G  "),"f g") }
        let noMatch = try LearningInference.candidates(name:"infer",training:samples,holdout:.init(input:"other",expected:"a wholly unrelated result!")); XCTAssertTrue(noMatch.isEmpty)
        XCTAssertThrowsError(try LearningInference.candidates(name:"infer",training:samples,holdout:samples[0]))
        XCTAssertThrowsError(try LearningInference.candidates(name:"infer",training:[.init(input:"x",expected:"x"),.init(input:"y",expected:"y")],holdout:.init(input:"z",expected:"z")))
    }
    func test30WorkflowPresetsOn300IndependentInputs() throws {
        XCTAssertEqual(Set(LearningCatalog.presets.map(\.id)).count,30)
        var count = 0
        for preset in LearningCatalog.presets {
            let plan = try XCTUnwrap(preset.plan)
            for n in 11...20 {
                let a = "a\(n)", b = "b\(n)", csv = "id,amount\n\(b),\(n+2)\n\(a),\(n)"
                let input: String, expected: String
                switch preset.id {
                case "clean-text": input = " \t\(a) \n \(b) "; expected = "\(a) \(b)"
                case "lowercase-text": input = " A\(n) "; expected = a
                case "uppercase-text": input = " \(a) "; expected = "A\(n)"
                case "normalize-log": input = "\(a) \r\n\(b)\t\r"; expected = "\(a)\n\(b)\n"
                case "remove-empty-lines": input = "\n\(a)\r\n\n\(b)\n"; expected = "\(a)\n\(b)"
                case "sorted-lines": input = "\(b)\n\(a)\n"; expected = "\(a)\n\(b)"
                case "unique-sorted-lines": input = "\(b)\n\(a)\n\(b)\n"; expected = "\(a)\n\(b)"
                case "reverse-line-order": input = "\(a)\n\(b)\n"; expected = "\(b)\n\(a)"
                case "nonempty-line-count": input = "\n"+Array(repeating:a,count:n).joined(separator:"\n\n")+"\n"; expected = String(n)
                case "word-count": input = Array(repeating:a,count:n).joined(separator:" \t"); expected = String(n)
                case "trimmed-character-count": input = " "+String(repeating:"Ж",count:n)+"\n"; expected = String(n)
                case "utf8-byte-count": input = String(repeating:"Ж",count:n); expected = String(n*2)
                case "single-line-text": input = " \(a)\r\n\(b) "; expected = "\(a) \(b)"
                case "word-list": input = "\(b) \t\(a)"; expected = "\(b)\n\(a)"
                case "sorted-word-list": input = "B\(n) \(a)"; expected = "\(a)\n\(b)"
                case "unique-word-list": input = "B\(n) \(a) \(b)"; expected = "\(a)\n\(b)"
                case "unique-word-count": input = Array(repeating:"B\(n) \(a) \(b)",count:n).joined(separator:" "); expected = "2"
                case "reverse-text": input = "x"+String(repeating:"é",count:n); expected = String(repeating:"é",count:n)+"x"
                case "compact-json": input = "{ \"b\":\(n),\"a\":0 }"; expected = "{\"a\":0,\"b\":\(n)}"
                case "format-json": input = "\(n)"; expected = "\(n)"
                case "json-object-keys": input = "{\"\(b)\":0,\"\(a)\":1}"; expected = "[\"\(a)\",\"\(b)\"]"
                case "json-record-count": input = "["+Array(repeating:"1",count:n).joined(separator:",")+"]"; expected = String(n)
                case "csv-record-ids": input = csv; expected = "\(a)\n\(b)"
                case "csv-total-amount": input = csv; expected = String(n*2+2)
                case "csv-record-count": input = "id,amount\n"+(1...n).map{"id\($0),0.2"}.joined(separator:"\n"); expected = String(n)
                case "csv-minimum-amount": input = csv; expected = String(n)
                case "csv-maximum-amount": input = csv; expected = String(n+2)
                case "unique-build-errors": input = "WARNING x\nERROR \(b) \nERROR \(a)\nERROR \(b)"; expected = "ERROR \(a)\nERROR \(b)"
                case "unique-build-warnings": input = "ERROR x\nWARNING \(b) \nWARNING \(a)\nWARNING \(b)"; expected = "WARNING \(a)\nWARNING \(b)"
                case "build-error-line-count": input = Array(repeating:"ERROR \(a)",count:n).joined(separator:"\n")+"\nWARNING \(b)"; expected = String(n)
                default: XCTFail("missing preset fixture \(preset.id)"); continue
                }
                XCTAssertEqual(try plan.execute(input),expected,preset.id); count += 1
            }
        }
        XCTAssertEqual(count,300)
    }
}

private final class FailingLearningCipher: DataCipher, @unchecked Sendable {
    private let lock = NSLock()
    private var denied = false
    func rejectWrites(_ value:Bool) { lock.lock(); defer {lock.unlock()}; denied = value }
    func seal(_ data:Data) throws -> Data { lock.lock(); defer {lock.unlock()}; guard !denied else { throw KelvinError.denied }; return Data(data.map{$0 ^ 0x51}) }
    func open(_ data:Data) throws -> Data { Data(data.map{$0 ^ 0x51}) }
}
extension LearningTests {
    func testAtomicExperienceAndTaskCommitFailure() async throws {
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let cipher = FailingLearningCipher(), s = try MemoryStore(file:url,cipher:cipher), w = try await s.createWorkspace("w"), plan = try LearningPlan(name:"atomic",operations:[.lower])
        let task = try LocalTask(workspace:w.id,skill:.learning(plan:plan,input:"USER SENTINEL",revision:nil)); try await s.createLocalTask(task,workspace:w.id)
        var queued = task; try queued.approve(); try await s.updateLocalTask(previous:task,next:queued)
        var running = queued; try running.begin(); try await s.updateLocalTask(previous:queued,next:running)
        var finished = running; try finished.finish("user sentinel")
        cipher.rejectWrites(true)
        do {try await s.updateLocalTask(previous:running,next:finished); XCTFail("write must fail")} catch {}
        cipher.rejectWrites(false)
        let original = try await s.learningLedger(workspace:w.id); XCTAssertTrue(original.revisions.isEmpty); XCTAssertTrue(original.experiences.isEmpty)
        let rows = try await s.localTasks(workspace:w.id); XCTAssertEqual(rows,[running])
        try await s.updateLocalTask(previous:running,next:finished)
        let reopened = try MemoryStore(file:url,cipher:cipher), persisted = try await reopened.learningLedger(workspace:w.id)
        XCTAssertEqual(persisted.completedRuns,1); XCTAssertEqual(persisted.experiences.count,1); XCTAssertEqual(persisted.revisions.count,1)
        XCTAssertFalse(String(decoding:try JSONEncoder().encode(persisted),as:UTF8.self).localizedCaseInsensitiveContains("USER SENTINEL"))
        let disk = try Data(contentsOf:url); XCTAssertNil(disk.range(of:Data("USER SENTINEL".utf8)))
        do { try await s.updateLocalTask(previous:running,next:finished); XCTFail("replayed completion") } catch {}
    }
    func testRevocationBlocksRunningReplayAndTracksCancellation() async throws {
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let s = try MemoryStore(file:url,cipher:LearningTestCipher()), w = try await s.createWorkspace("w"), plan = try LearningPlan(name:"revoke",operations:[.lower])
        for input in ["A","B"] { _ = try await run(s,LocalTask(workspace:w.id,skill:.learning(plan:plan,input:input,revision:nil))) }
        let candidate = try await s.learningLedger(workspace:w.id); let id = candidate.revisions[0].id
        try await s.changeLearnedRevision(id,workspace:w.id,activate:true)
        let task = try await s.learnedTask(name:"revoke",input:"C",workspace:w.id); try await s.createLocalTask(task,workspace:w.id)
        var q = task; try q.approve(); try await s.updateLocalTask(previous:task,next:q)
        var r = q; try r.begin(); try await s.updateLocalTask(previous:q,next:r)
        try await s.changeLearnedRevision(id,workspace:w.id,activate:false)
        var completed = r; try completed.finish("c")
        do { try await s.updateLocalTask(previous:r,next:completed); XCTFail("revoked run") } catch {}
        let final = try await s.learningLedger(workspace:w.id); XCTAssertEqual(final.experiences.last?.outcome,.cancelled); XCTAssertEqual(final.revisions[0].status,.revoked); XCTAssertEqual(final.completedRuns,2)
        do { _ = try await s.learnedTask(name:"revoke",input:"D",workspace:w.id); XCTFail("revoked skill") } catch {}
        XCTAssertThrowsError(try LearningPlan(name:"bad\n",operations:[.trim]))
    }
    func testNativeExecutionIsExperienceNotAcquiredSkill() async throws {
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let s = try MemoryStore(file:url,cipher:LearningTestCipher()), w = try await s.createWorkspace("w")
        let task = try LocalTask(workspace:w.id,skill:.reconcile(left:"id,amount\na,1",right:"id,amount\na,2"))
        let result = try await run(s,task); XCTAssertTrue(result.result?.contains("1 differences") == true)
        let ledger = try await s.learningLedger(workspace:w.id); XCTAssertEqual(ledger.experiences.first?.kind,.csvReconciliation); XCTAssertEqual(ledger.completedRuns,0); XCTAssertTrue(ledger.revisions.isEmpty)
        try await s.removeLocalTask(task.id,workspace:w.id)
        let events = try await s.learningLedger(workspace:w.id); XCTAssertEqual(events.experiences.count,1)
    }
}


extension LearningTests {
    func testEvolutionProposesOnlyAfterVerifiedRunsAndActivation() async throws {
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let store = try MemoryStore(file:url,cipher:LearningTestCipher())
        let w = try await store.createWorkspace("one"), other = try await store.createWorkspace("two")
        let p = try LearningPlan(name:"clean",operations:[.trim,.trim,.normalizeSpace,.normalizeSpace,.lower])
        func train(_ plan:LearningPlan,_ value:String) throws -> LocalTask { try .init(workspace:w.id,skill:.learning(plan:plan,input:value,revision:nil)) }
        _ = try await run(store,train(p," A    B "))
        _ = try await run(store,train(p," C    D "))
        var report = try await store.evolutionReport(workspace:w.id)
        XCTAssertEqual(report.readyCandidates,1); XCTAssertTrue(report.suggestions.isEmpty)
        let ledger = try await store.learningLedger(workspace:w.id)
        let original = try XCTUnwrap(ledger.revisions.first)
        try await store.changeLearnedRevision(original.id,workspace:w.id,activate:true)
        report = try await store.evolutionReport(workspace:w.id)
        let proposal = try XCTUnwrap(report.suggestions.first)
        XCTAssertEqual(proposal.plan.operations,[.trim,.normalizeSpace,.lower]); XCTAssertEqual(proposal.verifiedSamples,2); XCTAssertEqual(proposal.removedSteps,2)
        XCTAssertEqual(report.successfulOfflineAttempts,2); XCTAssertFalse(report.summary.contains(" A    B "))
        let isolated = try await store.evolutionReport(workspace:other.id)
        XCTAssertEqual(isolated.activeSkills,0); XCTAssertTrue(isolated.suggestions.isEmpty)
        let unchanged = try await store.learningLedger(workspace:w.id)
        XCTAssertEqual(unchanged.revisions.count,1); XCTAssertEqual(unchanged.revisions.first?.id,original.id)
        _ = try await run(store,train(proposal.plan," E   F "))
        _ = try await run(store,train(proposal.plan," G   H "))
        let versions = try await store.learningLedger(workspace:w.id)
        let upgraded = try XCTUnwrap(versions.revisions.last)
        XCTAssertEqual(upgraded.status,.candidate)
        try await store.changeLearnedRevision(upgraded.id,workspace:w.id,activate:true)
        let newRun = try await store.learnedTask(name:"clean",input:" J  K ",workspace:w.id)
        let done = try await run(store,newRun); XCTAssertEqual(done.result,"j k")
        try await store.changeLearnedRevision(original.id,workspace:w.id,activate:true)
        let reverted = try await store.learnedTask(name:"clean",input:" Z  W ",workspace:w.id)
        guard case .learning(let old,_,let id) = reverted.skill else { return XCTFail() }
        XCTAssertEqual(old,p); XCTAssertEqual(id,original.id)
        let reopened = try MemoryStore(file:url,cipher:LearningTestCipher())
        let persisted = try await reopened.evolutionReport(workspace:w.id)
        XCTAssertEqual(persisted.activeSkills,1); XCTAssertEqual(persisted.successfulOfflineAttempts,5)
    }
    func testEvolutionConservativeSimplificationAndUnicode() throws {
        for op in LearningOperation.allCases {
            let original = try LearningPlan(name:"test",operations:[op,op])
            let proposal = try EvolutionEngine.simplify(original)
            if [.trim,.normalizeSpace,.normalizeNewlines,.stripTrailingSpace].contains(op) {
                let optimized = try XCTUnwrap(proposal)
                for sample in ["", " ", "  hello   world ", "a\r\nb\r", "Ж  عربى ", "e\u{301}  👩‍💻 ", "a\t\n", "\u{00a0}a\u{2003}", "\u{301}  ", "a\u{301}\t "] {
                    XCTAssertEqual(Data(try original.execute(sample).utf8),Data(try optimized.execute(sample).utf8))
                }
            } else { XCTAssertNil(proposal,"unsafe rewrite of \(op)") }
        }
        XCTAssertEqual(try LearningCommand.parse("/evolution"),.evolution)
        XCTAssertTrue(LocalIntelligence.isLocalCommand("/evolution"))
        XCTAssertThrowsError(try LearningCommand.parse("/evolution\nsecret"))
    }
    func testEvolutionDoesNotUseFailedOrForeignOrDuplicateSamples() throws {
        let w = UUID(), other = UUID()
        let plan = try LearningPlan(name:"clean",operations:[.trim,.trim])
        var ledger = LearningLedger(workspaceID:w)
        func done(_ value:String,_ workspace:UUID,fail:Bool = false,wrong:Bool = false) throws -> LocalTask {
            var t = try LocalTask(workspace:workspace,skill:.learning(plan:plan,input:value,revision:nil)); try t.approve(); try t.begin()
            if fail { try t.fail() } else { try t.finish(wrong ? "bad" : plan.execute(value)) }; return t
        }
        let one = try done(" x ",w), two = try done(" y ",w)
        try ledger.observe(one,journal:[]); try ledger.observe(two,journal:[one]); try ledger.activate(ledger.revisions[0].id)
        let duplicate = try done(" x ",w), foreign = try done(" z ",other), failed = try done(" y ",w,fail:true)
        XCTAssertTrue(EvolutionEngine.report(ledger:ledger,tasks:[one,duplicate,foreign,failed]).suggestions.isEmpty)
        XCTAssertTrue(EvolutionEngine.report(ledger:ledger,tasks:[one,two,try done(" third ",w,wrong:true)]).suggestions.isEmpty)
        XCTAssertEqual(EvolutionEngine.report(ledger:ledger,tasks:[one,two]).suggestions.count,1)
        try ledger.revoke(ledger.revisions[0].id)
        XCTAssertTrue(EvolutionEngine.report(ledger:ledger,tasks:[one,two]).suggestions.isEmpty)
    }
}


extension LearningTests {
    func testEvolutionInfersUniqueShorterPlanWithWithheldReplay() async throws {
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let store = try MemoryStore(file:url,cipher:LearningTestCipher()), w = try await store.createWorkspace("one")
        let plan = try LearningPlan(name:"clean",operations:[.trim,.normalizeSpace])
        func train(_ value:String) throws -> LocalTask { try .init(workspace:w.id,skill:.learning(plan:plan,input:value,revision:nil)) }
        _ = try await run(store,train("  b  a b   "))
        _ = try await run(store,train(" B\n a  C "))
        let ledger = try await store.learningLedger(workspace:w.id)
        try await store.changeLearnedRevision(try XCTUnwrap(ledger.revisions.first).id,workspace:w.id,activate:true)
        let before = try await store.evolutionReport(workspace:w.id); XCTAssertTrue(before.suggestions.isEmpty)
        _ = try await run(store,try await store.learnedTask(name:"clean",input:" x\t z ",workspace:w.id))
        _ = try await run(store,try await store.learnedTask(name:"clean",input:" y   X   y ",workspace:w.id))
        let after = try await store.evolutionReport(workspace:w.id)
        let proposal = try XCTUnwrap(after.suggestions.first)
        XCTAssertTrue(proposal.sampleInferred); XCTAssertEqual(proposal.plan.operations,[.normalizeSpace]); XCTAssertEqual(proposal.verifiedSamples,4)
        let stored = try await store.learningLedger(workspace:w.id); XCTAssertEqual(stored.revisions.count,1)
    }
}

extension LearningTests {
    func testIntentBindingRoutingPersistenceAndRevocation() async throws {
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let s = try MemoryStore(file:url,cipher:LearningTestCipher())
        let w = try await s.createWorkspace("one"), other = try await s.createWorkspace("two")
        let p = try LearningPlan(name:"clean",operations:[.trim,.lower])
        for input in [" FIRST "," SECOND "] { _ = try await run(s,LocalTask(workspace:w.id,skill:.learning(plan:p,input:input,revision:nil))) }
        let ledger = try await s.learningLedger(workspace:w.id), revision = try XCTUnwrap(ledger.revisions.first)
        try await s.changeLearnedRevision(revision.id,workspace:w.id,activate:true)
        let c = try await s.createConversation(workspace:w.id,title:"training")
        let binding = try await s.beginRequest(.init(role:.user,text:"/bind clean\nОчисти текст"),conversation:c.id,workspace:w.id)
        try await s.finishRequest(binding,response:.init(role:.assistant,text:"saved",voiceTone:.confident),applyIntentEdit:true)
        let routed = try await s.routedTask(phrase:"  ОЧИСТИ  ТЕКСТ ",input:" THIRD ",workspace:w.id)
        XCTAssertEqual(routed.phase,.awaitingApproval)
        let done = try await run(s,routed); XCTAssertEqual(done.result,"third")
        do { _ = try await s.routedTask(phrase:"Очисти",input:"a",workspace:w.id); XCTFail("partial match") } catch {}
        do { _ = try await s.routedTask(phrase:"Очисти текст",input:"a",workspace:other.id); XCTFail("cross workspace") } catch {}
        let reopened = try MemoryStore(file:url,cipher:LearningTestCipher())
        let persisted = try await reopened.learningLedger(workspace:w.id); XCTAssertEqual(persisted.learnedIntents.first?.revisionID,revision.id)
        XCTAssertEqual(persisted.matchTaughtRequest("ОЧИСТИ ТЕКСТ\n DATA ")?.input," DATA ")
        XCTAssertNil(persisted.matchTaughtRequest("Очисти\n DATA "))
        XCTAssertNil(persisted.matchTaughtRequest("Очисти текст"))
        try await reopened.changeLearnedRevision(revision.id,workspace:w.id,activate:false)
        do { _ = try await reopened.routedTask(phrase:"очисти текст",input:"a",workspace:w.id); XCTFail("revoked binding") } catch {}
        let report = try await reopened.evolutionReport(workspace:w.id); XCTAssertEqual(report.learnedIntentCount,1); XCTAssertEqual(report.usableIntentCount,0)
    }
    func testIntentCommandsAndAtomicity() async throws {
        XCTAssertEqual(try LearningCommand.parse("/route\nclean data\n A \nB"),.route("clean data"," A \nB"))
        XCTAssertEqual(try LearningCommand.parse("/bind clean\nClean data"),.bind("clean","clean data"))
        XCTAssertEqual(try LearningCommand.parse("/unbind\nClean data"),.unbind("clean data"))
        XCTAssertEqual(try LearningCommand.parse("/intents"),.intents)
        XCTAssertThrowsError(try LearningCommand.parse("/route\nunknown"))
        XCTAssertThrowsError(try LearningCommand.parse("/bind clean\n/execute"))
        XCTAssertThrowsError(try LearnedIntent.normalize("a\u{0000}b"))
        XCTAssertThrowsError(try LearnedIntent.normalize(String(repeating:"a",count:241)))
        for command in ["/bind","/route","/unbind","/intents"] { XCTAssertTrue(LocalIntelligence.isLocalCommand(command)) }
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let s = try MemoryStore(file:url,cipher:LearningTestCipher()), w = try await s.createWorkspace("w")
        let c = try await s.createConversation(workspace:w.id,title:"training")
        let p = try LearningPlan(name:"one",operations:[.lower]); let q = try LearningPlan(name:"two",operations:[.upper])
        for plan in [p,q] { for input in ["aA","bB"] { _ = try await run(s,LocalTask(workspace:w.id,skill:.learning(plan:plan,input:input,revision:nil))) } }
        let ledger = try await s.learningLedger(workspace:w.id)
        for revision in ledger.revisions { try await s.changeLearnedRevision(revision.id,workspace:w.id,activate:true) }
        func bind(_ name:String,_ phrase:String) async throws {
            let request = try await s.beginRequest(.init(role:.user,text:"/bind \(name)\n\(phrase)"),conversation:c.id,workspace:w.id)
            do { try await s.finishRequest(request,response:.init(role:.assistant,text:"saved",voiceTone:.confident),applyIntentEdit:true) } catch { try await s.failRequest(request,cancelled:false); throw error }
        }
        try await bind("one","Clean data"); try await bind("one","clean data")
        let voiceHistory = try await s.conversations(w.id)
        XCTAssertEqual(voiceHistory.first?.messages.last?.voiceTone,.confident)
        let voiceMessage = try XCTUnwrap(voiceHistory.first?.messages.last)
        let voiceBranch = try await s.branchConversation(c.id,through:voiceMessage.id,workspace:w.id)
        XCTAssertEqual(voiceBranch.messages.last?.voiceTone,.confident)
        do { try await bind("two","clean data"); XCTFail("conflicting binding") } catch {}
        let current = try await s.learningLedger(workspace:w.id); XCTAssertEqual(current.learnedIntents.count,1); XCTAssertEqual(current.learnedIntents.first?.revisionID,ledger.revisions[0].id)
        let cancelled = try await s.beginRequest(.init(role:.user,text:"/unbind\nclean data"),conversation:c.id,workspace:w.id)
        try await s.failRequest(cancelled,cancelled:true)
        do { try await s.finishRequest(cancelled,response:.init(role:.assistant,text:"removed"),applyIntentEdit:true); XCTFail("stale completion") } catch {}
        let unbind = try await s.beginRequest(.init(role:.user,text:"/unbind\nclean data"),conversation:c.id,workspace:w.id)
        try await s.finishRequest(unbind,response:.init(role:.assistant,text:"removed"),applyIntentEdit:true)
        try await bind("two","clean data")
        let final = try await s.learningLedger(workspace:w.id); XCTAssertEqual(final.learnedIntents.first?.revisionID,ledger.revisions[1].id)
    }
    func testRemoteOutcomeReviewIsSeparateFromReplyAndIsolated() async throws {
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let s = try MemoryStore(file:url,cipher:LearningTestCipher()), w = try await s.createWorkspace("w"), other = try await s.createWorkspace("other")
        let prepared = try RemoteRun(workspace:w.id,origin:"wss://example.org",prompt:"Check result")
        try await s.createRemoteRun(prepared,workspace:w.id)
        do { try await s.reviewRemoteOutcome(prepared,workspace:w.id,value:.achieved); XCTFail("unsubmitted result") } catch {}
        var submitting = prepared; try submitting.markSubmitting(); try await s.updateRemoteRun(previous:prepared,next:submitting)
        var running = submitting; try running.acknowledge("run-1"); try await s.updateRemoteRun(previous:submitting,next:running)
        var reply = running; try reply.apply(.init(sessionKey:running.sessionKey,runID:"run-1",state:.final,text:"Everything done")); try await s.updateRemoteRun(previous:running,next:reply)
        var report = try await s.evolutionReport(workspace:w.id); XCTAssertEqual(report.remoteRepliesUnverified,1); XCTAssertEqual(report.remoteOutcomesUserConfirmed,0); XCTAssertEqual(report.activeSkills,0)
        do { try await s.reviewRemoteOutcome(reply,workspace:other.id,value:.achieved); XCTFail("cross workspace") } catch {}
        var forged = reply; try forged.reviewOutcome(.achieved)
        do { try await s.updateRemoteRun(previous:reply,next:forged); XCTFail("remote callback cannot attest") } catch {}
        try await s.reviewRemoteOutcome(reply,workspace:w.id,value:.notAchieved)
        report = try await s.evolutionReport(workspace:w.id); XCTAssertEqual(report.remoteRepliesUnverified,0); XCTAssertEqual(report.remoteOutcomesUserRejected,1); XCTAssertEqual(report.activeSkills,0)
        do { try await s.reviewRemoteOutcome(reply,workspace:w.id,value:.achieved); XCTFail("stale review") } catch {}
        let reopened = try MemoryStore(file:url,cipher:LearningTestCipher()); let rows = try await reopened.remoteRuns(workspace:w.id)
        let reviewed = try XCTUnwrap(rows.first); XCTAssertEqual(reviewed.outcomeReview,.notAchieved); XCTAssertNotNil(reviewed.reviewedAt)
        try await reopened.reviewRemoteOutcome(reviewed,workspace:w.id,value:.achieved)
        report = try await reopened.evolutionReport(workspace:w.id); XCTAssertEqual(report.remoteOutcomesUserConfirmed,1); XCTAssertEqual(report.remoteOutcomesUserRejected,0)
        let isolated = try await reopened.evolutionReport(workspace:other.id); XCTAssertEqual(isolated.remoteOutcomesUserConfirmed,0)
        XCTAssertFalse(report.summary.contains("Everything done"))
    }
    func testOldLedgerAndRemoteRunDecodeWithNoNewOptionalFields() throws {
        let workspace = UUID(); let old = LearningLedger(workspaceID:workspace)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(old)) as? [String:Any]); object.removeValue(forKey:"intents")
        let restored = try JSONDecoder().decode(LearningLedger.self,from:JSONSerialization.data(withJSONObject:object)); XCTAssertEqual(restored.learnedIntents,[]); try restored.validate()
        let remote = try RemoteRun(workspace:workspace,origin:"wss://example.org",prompt:"check")
        var remoteObject = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(remote)) as? [String:Any]); remoteObject.removeValue(forKey:"outcomeReview"); remoteObject.removeValue(forKey:"reviewedAt")
        let restoredRemote = try JSONDecoder().decode(RemoteRun.self,from:JSONSerialization.data(withJSONObject:remoteObject)); XCTAssertNil(restoredRemote.outcomeReview); XCTAssertNil(restoredRemote.reviewedAt)
    }
}

extension LearningTests {
    func testIncorrectFeedbackBlocksLearnedStrategyAndCancelsPendingRun() async throws {
        let url = location(); defer {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let s = try MemoryStore(file:url,cipher:LearningTestCipher()), w = try await s.createWorkspace("w")
        let p = try LearningPlan(name:"clean",operations:[.trim,.trim,.lower])
        let a = try await run(s,LocalTask(workspace:w.id,skill:.learning(plan:p,input:" A ",revision:nil)))
        _ = try await run(s,LocalTask(workspace:w.id,skill:.learning(plan:p,input:" B ",revision:nil)))
        let ledger = try await s.learningLedger(workspace:w.id), revision = try XCTUnwrap(ledger.revisions.first)
        try await s.reviewLocalResult(a,workspace:w.id,value:.incorrect)
        do { try await s.changeLearnedRevision(revision.id,workspace:w.id,activate:true); XCTFail("rejected training") } catch {}
        let rows = try await s.localTasks(workspace:w.id); let revised = try XCTUnwrap(rows.first{$0.id == a.id})
        try await s.reviewLocalResult(revised,workspace:w.id,value:.correct)
        try await s.changeLearnedRevision(revision.id,workspace:w.id,activate:true)
        let c = try await s.createConversation(workspace:w.id,title:"training")
        let req = try await s.beginRequest(.init(role:.user,text:"/bind clean\nclean it"),conversation:c.id,workspace:w.id)
        try await s.finishRequest(req,response:.init(role:.assistant,text:"saved",voiceTone:.confident),applyIntentEdit:true)
        let learned = try await s.learnedTask(name:"clean",input:" C ",workspace:w.id)
        let done = try await run(s,learned)
        let pending = try await s.routedTask(phrase:"clean it",input:" D ",workspace:w.id); try await s.createLocalTask(pending,workspace:w.id)
        try await s.reviewLocalResult(done,workspace:w.id,value:.incorrect)
        let updated = try await s.localTasks(workspace:w.id); XCTAssertEqual(updated.first{$0.id == pending.id}?.phase,.cancelled)
        do { _ = try await s.routedTask(phrase:"clean it",input:"E",workspace:w.id); XCTFail("rejected route") } catch {}
        do { _ = try await s.learnedTask(name:"clean",input:"E",workspace:w.id); XCTFail("rejected skill") } catch {}
        let report = try await s.evolutionReport(workspace:w.id); XCTAssertEqual(report.userRejectedLocalResults,1); XCTAssertEqual(report.usableIntentCount,0); XCTAssertTrue(report.suggestions.isEmpty)
        let reopened = try MemoryStore(file:url,cipher:LearningTestCipher())
        let persisted = try await reopened.localTasks(workspace:w.id); XCTAssertEqual(persisted.first{$0.id == done.id}?.resultReview,.incorrect)
        try await reopened.removeLocalTask(done.id,workspace:w.id)
        let afterDeletion = try await reopened.learningLedger(workspace:w.id); XCTAssertTrue(afterDeletion.learnedIntents.isEmpty)
    }
}
