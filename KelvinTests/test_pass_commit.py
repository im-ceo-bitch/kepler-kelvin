"""Run the real Swift actor and SQLite transaction on ephemeral synthetic fixtures."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin' / 'App'
ENGINE = ROOT / 'Kelvin' / 'Sources' / 'KelvinEngine'


class PassCommitTests(unittest.TestCase):
    def test_authorization_boundaries(self):
        app = (APP / 'KelvinStateIntelligence.swift').read_text()
        submit = app.split('func vaultChatReply(', 1)[1].split('func directReply(', 1)[0]
        self.assertLess(submit.index('committedPassAnswer('), submit.index('await onlinePlan('))
        self.assertLess(submit.index('if approvedHistorySince != nil'), submit.index('await onlinePlan('))
        self.assertIn('guard candidates.browseKey == live.key', submit)
        commit = (APP / 'KelvinStateVault.swift').read_text().split('func appendPrivateChat(', 1)[1]
        self.assertLess(commit.index('checkPassConsent(approvedHistorySince)'), commit.index('persistVaultExchange('))
        call = app.split('func directReply(', 1)[1]
        self.assertIn('try checkTransfer(passEpoch)', call)
        self.assertIn('try checkPassConsent(approvedHistorySince)', call)
        self.assertLess(call.index('let latestSecrets = '), call.rindex('try checkScope()', 0, call.index('account.ask(')))
        self.assertGreater(call.rindex('try checkScope()'), call.index('account.ask('))
        provider = (APP / 'PassSIWC.swift').read_text()
        ask = provider.split('func ask(model:', 1)[1].split('func signOut()', 1)[0]
        self.assertLess(ask.index('try await fresh(context)'), ask.index('authorizePrompt: authorizePrompt'))
        request = provider.split('private func response(', 1)[1].split('func verify(', 1)[0]
        self.assertLess(request.index('try authorizePrompt?()'), request.index('PassSIWCInferenceTransport.execute'))
        self.assertIn('document.excludesOnlineContext = true', (APP / 'KelvinStateDocuments.swift').read_text())
        self.assertIn('item.excludesOnlineContext = true', (APP / 'KelvinStateVault.swift').read_text())

    def test_sqlite_replay_and_cancellation(self):
        source = r"""
import Foundation

// Test-only reversible fixture. Cancel inside a SQL transaction, after BEGIN.
private final class Fixture: DataCipher, @unchecked Sendable {
    private let lock = NSLock()
    private var interrupt = false
    func arm() { lock.lock(); interrupt = true; lock.unlock() }
    func seal(_ data: Data) throws -> Data {
        lock.lock()
        let cancel = interrupt
        interrupt = false
        lock.unlock()
        if cancel { withUnsafeCurrentTask { $0?.cancel() } }
        return try open(data)
    }
    func open(_ data: Data) throws -> Data { Data(data.map { $0 ^ 0xA5 }) }
}

@main struct PassCommitChecks {
    static func write(_ store: MemoryStore, _ workspace: UUID, _ user: Message, receipt: Bool = false) async throws {
        var reply = Message(role: .assistant, text: "Synthetic answer")
        reply.replyToID = user.id
        if receipt { reply.passOperation = .savedCard }
        _ = try await store.appendVaultExchange(user: user, assistant: reply, conversation: nil,
            workspace: workspace, privateChat: true, separatePrivateThread: true)
    }
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("memory")
        let cipher = Fixture()
        let store = try MemoryStore(file: file, cipher: cipher)
        let w = try await store.createWorkspace("One")
        let other = try await store.createWorkspace("Two")
        let message = Message(role: .user, text: "Synthetic café")
        cipher.arm()
        do {
            try await Task { try await write(store, w.id, message) }.value
            fatalError("cancelled exchange persisted")
        } catch is CancellationError {}
        let rolledBack = try MemoryStore(file: file, cipher: Fixture())
        let before = try await rolledBack.privateTranscript(w.id)
        precondition(before.isEmpty)
        let absent = try await store.committedPassAnswer(requestID: message.id, text: message.text, workspace: w.id)
        precondition(absent == nil)
        let copies = (0..<3).map { _ in
            Task { () throws -> Bool in
                do { try await write(store, w.id, message); return true }
                catch KelvinError.invalidInput { return false }
            }
        }
        var successes = 0
        for copy in copies { if try await copy.value { successes += 1 } }
        precondition(successes == 1)
        let receipt = Message(role: .user, text: "Synthetic receipt")
        try await write(store, w.id, receipt, receipt: true)
        let reopened = try MemoryStore(file: file, cipher: Fixture())
        let rows = try await reopened.privateTranscript(w.id)
        precondition(rows.count == 4 && rows.filter { $0.id == message.id }.count == 1)
        guard let answer = rows.first(where: { $0.replyToID == message.id }) else { fatalError("missing answer") }
        do { try await reopened.updateAnswer(answer.id, workspace: w.id, feedback: 1); fatalError("scope mismatch") }
        catch KelvinError.missingRecord {}
        try await reopened.updateAnswer(answer.id, workspace: w.id, feedback: 1, privateChat: true)
        let refreshed = try await reopened.privateTranscript(w.id)
        precondition(refreshed.first(where: { $0.id == answer.id })?.feedback == 1)
        let replay = try await reopened.committedPassAnswer(requestID: message.id, text: message.text, workspace: w.id)
        precondition(replay == "Synthetic answer")
        for (id, text, workspace) in [(message.id, "Changed request", w.id), (message.id, message.text, other.id),
                                      (message.id, "Synthetic cafe\u{301}", w.id),
                                      (receipt.id, receipt.text, w.id)] {
            do {
                _ = try await reopened.committedPassAnswer(requestID: id, text: text, workspace: workspace)
                fatalError("unrelated request replayed")
            } catch KelvinError.denied {}
        }
        do { try await write(reopened, w.id, message); fatalError("duplicate after reopen") }
        catch KelvinError.invalidInput {}
        var card = try VaultItem(workspace: w.id, kind: .secureNote, title: "Fixture", username: "", secret: "test")
        card.excludesOnlineContext = true
        let decoded = try JSONDecoder().decode(VaultItem.self, from: JSONEncoder().encode(card))
        precondition(VaultItem(relocating: decoded, to: other.id).summary.excludesOnlineContext == true)
        let marked = VaultCloudSnapshot(items: [card], deleted: [])
        var legacy = card
        legacy.excludesOnlineContext = nil
        let old = VaultCloudSnapshot(items: [legacy], deleted: [])
        let preserved = try old.merged(with: marked)
        precondition(preserved == marked)
        legacy.title = "Edited"
        legacy.metadataRevision = 1
        let edited = VaultCloudSnapshot(items: [legacy], deleted: [])
        let merged = try marked.merged(with: edited)
        let reverse = try edited.merged(with: marked)
        precondition(merged == reverse && merged.items.first?.title == "Edited")
        precondition(merged.items.first?.excludesOnlineContext == true)
        var document = try VaultDocument(workspace: w.id, title: "Fixture.txt", mediaType: "text/plain", bytes: Data([1]))
        document.excludesOnlineContext = true
        let copy = try document.copied(to: other.id)
        precondition(copy.summary.excludesOnlineContext == true)
        print("PASS rollback, retry, private segment deduplication, replay isolation and local metadata")
    }
}
"""
        with tempfile.TemporaryDirectory() as temp:
            driver = Path(temp) / 'Commit.swift'
            driver.write_text(source)
            exe = Path(temp) / 'checks'
            core = [ROOT / 'Kelvin/Core' / f'{name}.swift'
                    for name in ('Domain', 'Provider', 'MemoryPackage', 'ExecutionDomain')]
            swift = [ENGINE / f'{name}.swift' for name in ('VaultItem', 'Store', 'EncryptedMemoryDatabase')]
            subprocess.run(['swiftc', '-swift-version', '5', '-parse-as-library', '-I', 'Kelvin/Sources/CSQLite',
                            *core, *swift, driver, '-o', exe], cwd=ROOT, timeout=180, check=True)
            subprocess.run([exe], cwd=ROOT, timeout=20, check=True)


if __name__ == '__main__':
    unittest.main()
