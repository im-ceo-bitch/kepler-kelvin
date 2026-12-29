"""Block 06. Production Vault policies with synthetic platform and I/O boundaries."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "Kelvin" / "App"
STATE = (APP / "KelvinStateVault.swift").read_text()
VIEW = (APP / "KelvinVaultItems.swift").read_text()


def section(source, start, end):
    pos = source.index(start)
    return source[pos:source.index(end, pos)]


class VaultScope06(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Requires Swift")
    def test_scope_cancellation_retry_and_cache(self):
        source = "\n".join([
            "import Foundation",
            section((ROOT / "Kelvin/Core/KelvinBoundedFile.swift").read_text(),
                    "enum KelvinBackground {", "#if os(iOS)"),
            section(STATE, "@MainActor final class KelvinVaultSummaryLoad", "// A vault may"),
            section(STATE, "struct KelvinVaultBrowseSnapshot:", "// Main-actor isolation"),
            section(VIEW, "struct KelvinVaultMatches:", "private struct KelvinVaultOrder:"),
            STUBS,
            section(STATE, "    func vaultSummaryScope(", "    func revealVaultField("),
            section(STATE, "    func vaultBrowseKey(", "    func loadVaultBrowseSnapshot("),
            "}", HARNESS
        ])
        with tempfile.TemporaryDirectory() as folder:
            test = Path(folder) / "VaultScope.swift"
            test.write_text(source)
            binary = Path(folder) / "scope"
            sources = [f"Kelvin/Core/{name}.swift" for name in ("Domain", "Provider", "MemoryPackage", "ExecutionDomain")]
            subprocess.run(["swiftc", "-swift-version", "5", *sources,
                            "Kelvin/Sources/KelvinEngine/VaultItem.swift", "Kelvin/App/KelvinFileIdentity.swift",
                            str(test), "-o", str(binary)], cwd=ROOT, check=True, timeout=180)
            subprocess.run([str(binary)], check=True, timeout=25)

    def test_failed_refresh_hides_superseded_actions(self):
        self.assertIn("if loadFailed && candidate.key != state.vaultBrowseKey(workspace: workspace) { return nil }", VIEW)
        self.assertIn(".disabled(!canUseResults)", VIEW)
        self.assertIn(".accessibilityHidden(!canUseResults)", VIEW)
        self.assertIn(".disabled(state.busy || !canUseResults)", VIEW)
        self.assertIn("selectingFiles && unlocked && canUseResults", VIEW)
        reload = section(VIEW, "private func reload(force:", "private func reconcileSelection")
        self.assertLess(reload.index("try await state.loadVaultBrowseSnapshot"), reload.index("loadFailed = false"))
        self.assertIn("clearFileSelection()", reload)

    def test_view_uses_guarded_asynchronous_lookup(self):
        transcript = section(VIEW, "struct SecureVaultMessageCards:", "struct SecureVaultAttachmentChip:")
        self.assertNotIn("requireInteractiveSession()", transcript)
        self.assertNotIn("KelvinSessionStore", transcript)
        self.assertIn("seen.insert($0).inserted", transcript)
        self.assertLess(transcript.index(".task(id: current)"), transcript.index("await state.vaultCardSummary"))
        self.assertIn("guard !Task.isCancelled, request == current", transcript)
        card = section(VIEW, "struct SecureVaultNativeCard:", "struct SecureVaultCapture:")
        self.assertLess(card.index("forCopy: true"), card.index("UIPasteboard.general.setItems"))


STUBS = r"""
@MainActor final class UIApplication {
    static let shared = UIApplication()
    var isProtectedDataAvailable = true
    enum State { case active, inactive }
    var applicationState = State.active
}
enum KelvinSessionStore { static func read() -> Int { 1 } }
final class SyntheticVault: @unchecked Sendable {
    let item: VaultItemSummary
    let lock = NSLock()
    private var count = 0
    init(item: VaultItemSummary) { self.item = item }
    var reads: Int { lock.withLock { count } }
    func summary(_ id: UUID, workspace: UUID) throws -> VaultItemSummary {
        lock.withLock { count += 1 }
        guard item.id == id, item.workspaceID == workspace else { throw KelvinError.noCredential }
        return item
    }
}
@MainActor final class AppState {
    var workspace: UUID?
    let vault: SyntheticVault
    var vaultSummaryLoad = KelvinVaultSummaryLoad()
    var vaultBrowseSnapshot: KelvinVaultBrowseSnapshot?
    var vaultBrowseFlight: KelvinVaultBrowseFlight?
    var vaultAuthorizationEpoch = UUID()
    var vaultCloudGeneration = 1, vaultDocumentGeneration = 1, vaultRecencyGeneration = 0
    var vaultAuthorized = true, retired = false, sessionExpired = false
    var session = 1
    init(item: VaultItemSummary) { workspace = item.workspaceID; vault = .init(item: item) }
"""

HARNESS = r"""
@main struct Check {
    @MainActor static func main() async throws {
        let w = UUID(), id = UUID()
        func card(_ id: UUID, space: UUID) -> VaultItemSummary {
            .init(id: id, workspaceID: space, kind: .password, title: "Railway", username: "Tester",
                  lastRevealedAt: nil, serviceName: nil, projectName: nil, purpose: nil, fields: [])
        }
        let item = card(id, space: w)
        let state = AppState(item: item)
        let key = state.vaultBrowseKey(workspace: w)
        let scope = state.vaultSummaryScope(workspace: w)!
        let loader = state.vaultSummaryLoad
        let other = UUID()
        var requests = 0
        var resume: CheckedContinuation<Void, Never>?
        let read: @MainActor (VaultItemSummary?) async throws -> VaultItemSummary = { cached in
            requests += 1
            await withCheckedContinuation { resume = $0 }
            return item
        }
        let a = Task { try await loader.resolve(id, scope: scope, read: read) }
        while resume == nil { await Task.yield() }
        let b = Task { try await loader.resolve(id, scope: scope, read: read) }
        a.cancel()
        resume?.resume()
        let aborted = try? await a.value
        let shared = try await b.value
        precondition(aborted == nil && shared == item && requests == 1)
        loader.reset()
        resume = nil
        let stale = Task { try await loader.resolve(id, scope: scope, read: read) }
        while resume == nil { await Task.yield() }
        loader.reset()
        resume?.resume()
        let dropped = try? await stale.value
        precondition(dropped == nil)
        let invalid = try? await loader.resolve(id, scope: scope) { _ in card(id, space: other) }
        precondition(invalid == nil)
        let failed = try? await loader.resolve(id, scope: scope) { _ in throw KelvinError.denied }
        precondition(failed == nil)
        for _ in 0..<3 {
            let cached = try await state.vaultCardSummary(id, workspace: w)
            precondition(cached == item)
        }
        precondition(state.vault.reads == 1)
        state.session = 2
        let denied = try? await state.vaultCardSummary(id, workspace: w)
        precondition(denied == nil)
        state.session = 1
        _ = try await state.vaultCardSummary(id, workspace: w, forCopy: true)
        precondition(state.vault.reads == 2)
        let doc = VaultDocumentSummary(id: other, title: "Railway.pdf", mediaType: "", byteCount: 1, createdAt: Date())
        let snapshot = try KelvinVaultBrowseSnapshot(key: key, items: [item], documents: [doc])
        state.vaultBrowseSnapshot = snapshot
        _ = try await state.vaultCardSummary(id, workspace: w)
        precondition(state.vault.reads == 2 && snapshot.itemsByID[id] == item)
        state.vaultCloudGeneration += 1
        _ = try await state.vaultCardSummary(id, workspace: w)
        precondition(state.vault.reads == 3)
        state.vaultAuthorized = false
        let locked = try? await state.vaultCardSummary(id, workspace: w)
        precondition(locked == nil)
        let duplicate = try? KelvinVaultBrowseSnapshot(key: key, items: [card(other, space: w)], documents: [doc])
        precondition(duplicate == nil)
        let incorrect = try? KelvinVaultMatches(request: .init(revision: UUID(), query: "Railway"), snapshot: snapshot)
        precondition(incorrect == nil)
        let terms = LocalVaultIntelligence.searchTerms("ключ key " + (0...50).map { "row" + String($0) }.joined(separator: " "))
        precondition(terms.count == 24 && terms.first == "key" && terms.last == "row22")
        let attempts = (0..<8).map { _ in Task.detached {
            try KelvinVaultMatches(request: .init(revision: snapshot.revision, query: "Railway"), snapshot: snapshot)
        }}
        for attempt in attempts {
            let result = try await attempt.value
            precondition(result.orderedDocuments == [other] && result.rankedItems == [id])
        }
        snapshot.discardSearchWords()
        let rebuilt = try KelvinVaultMatches(request: .init(revision: snapshot.revision, query: "Railway"), snapshot: snapshot)
        precondition(rebuilt.orderedDocuments == [other] && rebuilt.rankedItems == [id])
    }
}
"""

if __name__ == "__main__":
    unittest.main()
