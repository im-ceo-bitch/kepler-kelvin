"""Portable regression coverage. No substitute for the iPhone UI suite."""
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin' / 'App'


def section(file, begin, end):
    text = (APP/file).read_text()
    start = text.index(begin)
    return text[start:text.index(end, start)]


class NativeExperience(unittest.TestCase):
    def test_host_wiring(self):
        host = (APP/'KelvinRoot.swift').read_text()
        chat = (APP/'KelvinDirectSIWC.swift').read_text()
        self.assertNotIn('.milliseconds(700)', host)
        self.assertNotIn('.milliseconds(80)', host)
        self.assertNotIn('.milliseconds(110)', host)
        self.assertNotIn('Task.sleep', section('KelvinDirectSIWC.swift', 'private func scheduleFollow', 'private func requestLatest'))
        self.assertIn('KelvinDraftDock(buffer: buffer)', chat)
        self.assertIn('!writingNext && (job != nil || state.foregroundBusy)', chat)
        send_gate = section('KelvinDirectSIWC.swift', 'private func canSubmit(_ submission:', 'private var composer:')
        for condition in ('job == nil', '!state.busy', 'state.vaultAuthorized', 'scenePhase == .active'):
            self.assertIn(condition, send_gate)
        self.assertIn('guard generation == id, !Task.isCancelled', chat)
        self.assertIn('if retryTurn == nil || draft == text', chat)
        self.assertIn('onBeginEditing: { searchPresented = true }', host)
        self.assertTrue(plistlib.loads((ROOT/'Kelvin/Info.plist').read_bytes())['CADisableMinimumFrameDurationOnPhone'])

    def test_copy_and_search_boundaries(self):
        copy = section('KelvinStateConversations.swift', 'func answerTextForExport(', 'func setAnswerState(')
        self.assertIn('original.text == message.text', copy)
        self.assertIn('original.passOperation == nil', copy)
        self.assertIn('try checkTransfer(epoch)', copy)
        self.assertIn('TrustEngine.rejectSecrets([message.text, rendered, plainText]', copy)
        self.assertGreater(copy.rindex('try validateOrigin()'), copy.index('try await KelvinBackground.run'))
        history = section('KelvinStatePassHistory.swift', 'func findPassChats(', 'func openPassChat(')
        self.assertNotIn('store.unifiedPass(', history)
        for marker in ('revision == passHistoryRevision', 'epoch == vaultAuthorizationEpoch',
                       'workspace == w', 'try index.search(', '!Task.isCancelled'):
            self.assertIn(marker, history)
        live = section('KelvinRoot.swift', 'final class KelvinLiveReply:', 'struct KelvinLiveReplyRow:')
        for marker in ('guard token == id', 'worker?.cancel()', 'try await KelvinBackground.run',
                       'try Task.checkCancellation()', 'self.token == id', 'visible != previous'):
            self.assertIn(marker, live)

    def test_thumbnail_queue_and_context(self):
        # Compile the production queue and ranking functions against their actual models.
        # No Apple frameworks, transport, simulator or model account are involved.
        source = 'import Foundation\n'
        source += section('KelvinFilePreview.swift', '@MainActor private enum KelvinThumbnailLane', '// Short-lived decoded')
        source += section('KelvinStateVault.swift', 'struct KelvinVaultBrowseSnapshot:', 'struct KelvinVaultBrowseFlight')
        source += '\n@main struct NativeExperienceChecks {\n'
        source += section('KelvinStateIntelligence.swift', 'private struct OnlineCandidates:', 'private func onlineCandidates(')
        source += section('KelvinStateIntelligence.swift', 'nonisolated private static func rankCandidates', 'private func localConversationDate')
        source += r"""
    @MainActor static func main() async throws {
        try await KelvinThumbnailLane.acquire()
        let cancelled = Task { @MainActor () -> Bool in
            do {
                try await KelvinThumbnailLane.acquire()
                defer { KelvinThumbnailLane.release() }
                try Task.checkCancellation()
                return false
            } catch is CancellationError { return true }
              catch { return false }
        }
        await Task.yield()
        cancelled.cancel()
        let dismissed = await cancelled.value
        precondition(dismissed)
        KelvinThumbnailLane.release()
        var inside = 0, count = 0
        let jobs = (0..<100).map { _ in
            Task { @MainActor in
                try await KelvinThumbnailLane.acquire()
                defer { KelvinThumbnailLane.release() }
                inside += 1
                await Task.yield()
                precondition(inside == 1)
                inside -= 1; count += 1
            }
        }
        for job in jobs { try await job.value }
        precondition(count == 100 && inside == 0)

        let scope = UUID()
        let key = KelvinVaultBrowseKey(workspace: scope, epoch: UUID(), itemsRevision: 1,
                                       documentsRevision: 1, recencyRevision: 0)
        let docs = ["Travel", "unsharedXYZ"].map { name in
            VaultDocumentSummary(id: UUID(), title: name, mediaType: "text/plain", byteCount: 20, createdAt: Date())
        }
        let browse = try KelvinVaultBrowseSnapshot(key: key, items: [], documents: docs)
        var turns: [Message] = []
        for i in 0..<48 {
            var message = Message(role: .user, text: i == 46 ? "unsharedXYZ" : "Travel \(i)")
            message.passContextApproved = i != 47
            turns.append(message)
        }
        let snapshot = PassUnifiedSnapshot(messages: turns, topics: [], appendSegment: nil, topicByMessage: [:])
        let ranked = try rankCandidates("Travel", secrets: ["unsharedXYZ"], snapshot: snapshot, browse: browse, records: [])
        precondition(ranked.recent.count == 12 && ranked.relevant.count <= 10)
        precondition(ranked.records.count == 1 && ranked.records[0].id == docs[0].id)
        let shared = (ranked.recent + ranked.relevant).map { $0.text }
        precondition(!shared.contains("Travel 47") && !shared.contains("unsharedXYZ"))
        precondition(Set(shared).count == shared.count)
        print("PASS thumbnail cancellation, single owner, context filtering and limits")
    }
}
"""
        with tempfile.TemporaryDirectory() as temp:
            driver = Path(temp)/'NativeExperienceChecks.swift'
            driver.write_text(source)
            exe = Path(temp)/'checks'
            core = [ROOT/'Kelvin/Core'/f'{x}.swift' for x in ['Domain','Provider','MemoryPackage','ExecutionDomain']]
            subprocess.run(['swiftc','-swift-version','5','-parse-as-library',*core,
                            ROOT/'Kelvin/Sources/KelvinEngine/VaultItem.swift',APP/'SpyderPassChatGPTClient.swift',
                            APP/'KelvinFileIdentity.swift',driver,'-o',exe],cwd=ROOT,timeout=120,check=True)
            subprocess.run([exe],cwd=ROOT,timeout=15,check=True)


if __name__ == '__main__':
    unittest.main()
