"""Integrate the real session, inbox, renderer and timeline with a suspended synthetic transport."""
import shutil
import unittest

if __package__:
    from .test_stream_rendering import APP, ROOT, renderer_fixture, run_swift, section
else:
    from test_stream_rendering import APP, ROOT, renderer_fixture, run_swift, section


class PassSession(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "A Swift toolchain is needed")
    def test_session_stream_retry_and_authorization_boundaries(self):
        direct = (APP / "KelvinDirectSIWC.swift").read_text(encoding="utf-8")
        domain = (ROOT / "Core/ExecutionDomain.swift").read_text(encoding="utf-8")
        session = "\n".join([
            section(direct, "@MainActor fileprivate final class KelvinPassDraft", "@MainActor private struct KelvinDraftDock"),
            section(direct, "@MainActor final class KelvinPassSession", "@MainActor struct KelvinVaultChat"),
            section(domain, "enum KelvinChatRowIdentity {", "/// Immutable, in-memory index"),
            section(direct, "private enum TimelineEntry: Identifiable", "private var timeline: Timeline")
        ]).replace(": ObservableObject", "").replace("@Published ", "")
        run_swift("\n".join([renderer_fixture(), TRANSPORT, session, CHECKS]))


TRANSPORT = r"""
struct KelvinDirectSIWCFailure: Error {
    struct Detail { let code: String }
    let error: Detail
}
struct Message {
    enum Role { case user, assistant }
    let id: UUID
    let role: Role
    let text: String
    var alternativeOfID: UUID?
    var replyToID: UUID?
}
struct KelvinTranscriptIndex {
    var rowIDs: [String] = []
    var messagesByID: [UUID: Int] = [:]
}
@MainActor final class AppState {
    struct Attempt {
        let id: UUID
        let scope: UUID
        let since: Date?
    }
    enum Finish { case success, networkFailure }
    var workspace: UUID? = UUID()
    var vaultAuthorized = true
    var vaultAuthorizationEpoch = UUID()
    var retired = false
    var sessionExpired = false
    var passIndex = KelvinTranscriptIndex()
    private(set) var attempts: [Attempt] = []
    private var pending: CheckedContinuation<Finish, Never>?
    var busy: Bool { pending != nil }

    func vaultChatReply(_ text: String, model: String, workspace: UUID, requestID: UUID,
                        onEvent: @Sendable (PassResponseEvent) -> Void,
                        approvedHistorySince: Date?) async throws -> String {
        precondition(pending == nil)
        attempts.append(.init(id: requestID, scope: workspace, since: approvedHistorySince))
        for index in 0..<1_000 { onEvent(.text(String(index))) }
        onEvent(.completed(.init()))
        let result = await withCheckedContinuation { pending = $0 }
        try Task.checkCancellation()
        switch result {
        case .networkFailure: throw KelvinDirectSIWCFailure(error: .init(code: "NETWORK_FAILURE"))
        case .success:
            passIndex.messagesByID[requestID] = 0
            return "999"
        }
    }
    func complete(_ result: Finish) {
        guard let continuation = pending else { fatalError("No in-flight attempt") }
        pending = nil
        continuation.resume(returning: result)
    }
}
"""

CHECKS = r"""
@main @MainActor struct SessionChecks {
    static func until(_ ready: @MainActor () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        while !ready(), clock.now < deadline { await Task.yield() }
        precondition(ready())
    }

    static func main() async {
        let pass = KelvinPassSession()
        let state = AppState()
        let approved = Date(timeIntervalSince1970: 1_700_000_000)
        func submit(_ text: String, model: String = "A", since: Date? = nil, retry: Bool = false) -> Bool {
            pass.start(text, state: state, model: model, historySince: since, retry: retry)
        }
        func finish(_ result: AppState.Finish) async {
            await until { state.busy }
            state.complete(result)
            await until { !pass.running }
            precondition(!pass.stopping && pass.live.document == nil)
        }

        // Only the initial request should reach the service. A retry after a
        // one-shot grant cannot silently include history or a different model.
        precondition(submit("first"))
        precondition(!submit("duplicate"))
        await until { pass.live.document?.source == "999" && state.busy }
        guard let staged = pass.stagedTurn else { fatalError("Missing outgoing turn") }
        let transient = Timeline(messages: [], index: .init(),
            tail: [.message(staged, KelvinChatRowIdentity.message(staged)), .live(staged.id)])
        let assistant = Message(id: UUID(), role: .assistant, text: "999", replyToID: staged.id)
        let records = [staged, assistant]
        let stored = Timeline(messages: records,
            index: .init(rowIDs: records.map(KelvinChatRowIdentity.message)), tail: [])
        precondition(transient.map(\.id) == stored.map(\.id))
        await finish(.networkFailure)
        precondition(state.attempts.count == 1 && state.attempts[0].since == nil)
        precondition(pass.buffer.text == "first" && pass.interruption?.reason == "Connection unavailable")
        precondition(!submit("first", model: "B", retry: true))
        precondition(!submit("first", since: approved, retry: true))
        precondition(!submit("different", retry: true))
        pass.buffer.text = "next draft"
        precondition(submit("first", retry: true))
        await finish(.success)
        precondition(state.attempts.count == 2 && state.attempts.last?.id == staged.id)
        precondition(state.attempts.last?.since == nil)
        precondition(pass.buffer.text == "next draft" && pass.interruption == nil)

        // A new draft with the same letters as the interrupted turn belongs to
        // the user. Retrying an old turn must not consume this queued draft.
        precondition(submit("same", since: approved))
        pass.buffer.text = "same"
        await finish(.networkFailure)
        let originalID = state.attempts.last?.id
        precondition(pass.interruption?.restoredRevision == nil)
        precondition(!submit("same", since: nil, retry: true))
        precondition(submit("same", since: approved, retry: true))
        await finish(.success)
        precondition(pass.buffer.text == "same" && state.attempts.last?.id == originalID)
        precondition(submit("same", since: approved))
        await finish(.success)
        precondition(state.attempts.last?.id != originalID && state.attempts.last?.since == approved)

        // Cancellation returns an unanswered turn to the draft. A committed
        // receipt suppresses restoration if cancellation raced the final refresh.
        precondition(submit("stopped"))
        await until { state.busy }
        pass.cancel()
        pass.cancel()
        precondition(pass.stopping && pass.live.document == nil)
        await finish(.success)
        precondition(pass.interruption?.reason == "Reply stopped" && pass.buffer.text == "stopped")
        let stoppedID = state.attempts.last?.id
        precondition(submit("stopped"))
        await until { state.busy }
        guard let attempt = state.attempts.last else { fatalError("Retry not received") }
        precondition(attempt.id == stoppedID)
        state.passIndex.messagesByID[attempt.id] = 0
        pass.cancel()
        await finish(.success)
        precondition(pass.interruption == nil && pass.buffer.text.isEmpty)

        // Simulate the interval before the SwiftUI host's onChange can run.
        for rotateWorkspace in [false, true] {
            precondition(submit("old scope"))
            await finish(.networkFailure)
            let count = state.attempts.count
            if rotateWorkspace { state.workspace = UUID() }
            else { state.vaultAuthorizationEpoch = UUID() }
            precondition(!submit("old scope", retry: true))
            precondition(state.attempts.count == count && pass.interruption == nil)
            pass.invalidate()
        }
        precondition(submit("before rotation"))
        let count = state.attempts.count
        state.vaultAuthorizationEpoch = UUID()
        await until { !pass.running }
        precondition(state.attempts.count == count && pass.buffer.text.isEmpty && pass.interruption == nil)
        precondition(submit("old session"))
        await until { state.busy }
        pass.invalidate()
        state.complete(.networkFailure)
        precondition(submit("current session"))
        await finish(.success)
        precondition(pass.interruption == nil && pass.buffer.text.isEmpty)
    }
}
"""


if __name__ == "__main__":
    unittest.main()
