"""Block 05. Compile production policies with synthetic metadata only.

No iOS UI, Keychain, clipboard, LA, network or cloud account is used.
"""
from pathlib import Path
import shutil
import sys
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "Kelvin" / "App"
ID = (APP / "KelvinRoot.swift").read_text()
VAULT = (APP / "KelvinVaultItems.swift").read_text()
STATE = (APP / "KelvinStateVault.swift").read_text()


def section(source, start, end):
    index = source.index(start)
    return source[index:source.index(end, index)]


class VaultIDPolicy(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Requires Swift compiler")
    def test_authorization_history_search_context_and_session_integrity(self):
        driver = "\n".join([
            "import Foundation\nimport Observation",
            section(STATE, "@MainActor @Observable final class KelvinVaultRecency", "struct KelvinVaultBrowseFlight"),
            section(VAULT, "struct KelvinVaultMatches:", "private struct KelvinVaultOrder:"),
            section(ID, "enum KelvinPersonalContext {", "    static func preferenceKey") + "}",
            section(ID, "private struct KelvinAccountSessionRow:", "    var iconColor:") + "}",
            section(ID, "private struct KelvinAccountSessionsResponse:", "@MainActor private struct KelvinAccountSessionsPage:"),
            HARNESS
        ])
        # Linux's Swift runtime may not link Observation. Keep the actor and
        # exact policy implementation, excluding only UI change tracking.
        if sys.platform.startswith("linux"):
            driver = driver.replace("import Observation", "").replace("@Observable ", "")
        with tempfile.TemporaryDirectory() as folder:
            test = Path(folder) / "ID05.swift"
            test.write_text(driver)
            binary = Path(folder) / "scoped"
            sources = [f"Kelvin/Core/{part}.swift" for part in ("Domain", "Provider", "MemoryPackage", "ExecutionDomain")]
            subprocess.run(["swiftc", "-swift-version", "5", *sources,
                            "Kelvin/Sources/KelvinEngine/VaultItem.swift", "Kelvin/App/KelvinFileIdentity.swift",
                            str(test), "-o", str(binary)], cwd=ROOT, check=True, timeout=120)
            subprocess.run([str(binary)], check=True, timeout=20)

    @unittest.skipUnless(shutil.which("swiftc"), "Requires Swift compiler")
    def test_signout_blocks_switch_and_retries_after_unlock(self):
        source = (APP / "KelvinIdentity.swift").read_text()
        methods = section(source, "    static let pendingSignoutKey", "    static let pendingDeletionKey")
        setup = section(source, "    func prepareInstallation()", "    func validateSession()")
        self.assertLess(setup.index("try KelvinSessionStore.prepareAutoFill(for: existing)"),
                        setup.index("installationReady = true"))
        self.assertIn("guard UserDefaults.standard.string(forKey: pendingSignoutKey) == nil", source)
        self.assertIn("try prepareAutoFill(for: nil)", source)
        self.assertIn("KelvinPersonalContext.preferenceKey(account: account)", source)
        self.assertIn("KelvinSessionStore.recordExpiry(session)", (APP / "KelvinState.swift").read_text())
        with tempfile.TemporaryDirectory() as folder:
            swift = Path(folder) / "Expiry.swift"
            # Only the isolated defaults namespace and device I/O are replaced.
            swift.write_text(EXPIRY.replace("// METHODS", methods.replace("UserDefaults.standard", "testDefaults")))
            binary = Path(folder) / "expiry"
            subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", str(swift), "-o", str(binary)],
                           check=True, timeout=60)
            subprocess.run([str(binary)], check=True, timeout=15)

    def test_no_disclosure_before_authorized_copy(self):
        card = section(VAULT, "struct SecureVaultNativeCard:", "struct SecureVaultCapture:")
        self.assertEqual(card.count("UIPasteboard.general.setItems"), 1)
        self.assertIn("current.username == value", card)
        self.assertIn("window.permits(field)", card)
        self.assertIn("guard UIPasteboard.general.changeCount != previous", card)
        self.assertIn("Date().addingTimeInterval(30)", card)
        self.assertIn(".localOnly: true", card)
        self.assertNotIn("lastRevealedAt", VAULT)
        self.assertIn("case .delete, .move: forgetItems(completed)", VAULT)
        self.assertIn("state.vaultRecent.reset()", ID)
        self.assertNotIn("UserDefaults", section(STATE, "class KelvinVaultRecency", "struct KelvinVaultBrowseSnapshot"))

    def test_selected_context_must_survive_validation(self):
        self.assertNotIn('caseInsensitiveCompare("Personal")', ID)
        self.assertIn("DeviceLogins.scope(account)", ID)
        context = section(ID, "struct KelvinNewContextPage:", "struct KelvinMemoryPage:")
        self.assertIn("try await state.saveVaultWorkspace(name)", context)
        memory = (APP / "KelvinStateMemory.swift").read_text()
        self.assertIn("chats.allSatisfy({ $0.workspaceID == context })", memory)
        analyze = section(memory, "func analyzeImportedChats(", "func memoryRecords(in context:")
        self.assertIn("passEpoch: epoch", analyze)
        before, after = analyze.split("let answer = try await directReply(")
        for block in [before, after]:
            self.assertIn("workspace == context, KelvinPreferences.read().useMemory", block)
            self.assertIn("try checkTransfer(epoch)", block)
        self.assertIn("LabeledContent(\"Memory context\", value: context.name)", ID)

    def test_revocation_and_scope_boundaries(self):
        sessions = section(ID, "struct KelvinAccountSessionsPage:", "// Shared document actions")
        self.assertIn("guard result.isUnambiguous", sessions)
        self.assertIn("guard id == selected?.id", sessions)
        self.assertIn("if next == .background { clearSessions() }", sessions)
        self.assertIn("try await state.awaitActiveAfterAuthentication(epoch)", sessions)
        for reply in ('KelvinCloudAPI.request("sessions"', 'KelvinCloudAPI.post("sessions/revoke-others"'):
            tail = sessions.split(reply, 1)[1]
            self.assertLess(tail.index("guard sessionRequest == request"), tail.index("try state.checkTransfer(epoch)"))
        self.assertIn("Wallet export and Kelvin sync exclude AutoFill.", ID)
        self.assertIn(".sheet(isPresented: $managingAutoFill) { KelvinLogins(state: state) }", ID)
        self.assertIn("Deleting your account also erases the recovery keys", ID)


EXPIRY = r"""
import Foundation

let domain = "test.kelvin." + UUID().uuidString
let testDefaults = UserDefaults(suiteName: domain)!
struct Account: Equatable { let id: String }
struct KelvinSession: Equatable { let account: Account; let isLocal: Bool; let token: String }
enum KelvinError: Error { case denied }
enum DeviceLogins {
    static var scopeValue = ""
    static var canDisable = true
    static var attempts = 0
    static func active() throws -> Data { Data([1]) }
    static func owner(_ lease: Data) throws -> String { scopeValue }
    static func scope(_ account: String) -> String { account }
    static func disable() -> Bool { attempts += 1; return canDisable }
}
enum Store {
    static var current: KelvinSession?
    static func read() -> KelvinSession? { current }
    static func clearProviderCredentials(account: String) throws {}
    static func clear() throws { current = nil }
// METHODS
}

@main struct Expiry {
    static func main() throws {
        defer { testDefaults.removePersistentDomain(forName: domain) }
        let a = Account(id: UUID().uuidString), b = Account(id: UUID().uuidString)
        let previous = KelvinSession(account: a, isLocal: false, token: "old")
        let restored = KelvinSession(account: a, isLocal: false, token: "current")
        let next = KelvinSession(account: b, isLocal: false, token: "other")
        Store.current = restored
        DeviceLogins.scopeValue = a.id
        DeviceLogins.canDisable = false
        testDefaults.set(a.id, forKey: "kelvin.identity.scope")
        try Store.prepareAutoFill(for: restored)
        Store.recordExpiry(previous)
        Store.recordExpiry(next)
        precondition(DeviceLogins.attempts == 0 && Store.current == restored)
        do { try Store.prepareAutoFill(for: next); fatalError("cross-account switch") } catch KelvinError.denied {}
        Store.recordExpiry(restored)
        precondition(testDefaults.string(forKey: "kelvin.identity.scope") == nil)
        precondition(testDefaults.string(forKey: Store.pendingSignoutKey) == a.id)
        do { try Store.completePendingSignout(); fatalError("failed cleanup") } catch KelvinError.denied {}
        DeviceLogins.canDisable = true
        try Store.completePendingSignout()
        precondition(Store.current == nil && testDefaults.string(forKey: Store.pendingSignoutKey) == nil)
        let attempts = DeviceLogins.attempts
        try Store.completePendingSignout()
        precondition(DeviceLogins.attempts == attempts)
    }
}
"""

HARNESS = r"""
@main struct Review {
    @MainActor static func main() throws {
        let a = UUID(), b = UUID(), unlocked = UUID()
        let spaces = [Workspace(id: a, name: "Personal"), Workspace(id: b, name: "Личное")]
        precondition(KelvinPersonalContext.resolve("", in: spaces) == nil)
        precondition(KelvinPersonalContext.resolve("Personal", in: spaces) == nil)
        precondition(KelvinPersonalContext.resolve(b.uuidString, in: spaces)?.id == b)
        let renamed = [spaces[0], Workspace(id: b, name: "Work")]
        precondition(KelvinPersonalContext.resolve(b.uuidString, in: renamed)?.name == "Work")
        precondition(KelvinPersonalContext.resolve(b.uuidString, in: [spaces[0]]) == nil)

        func key(_ space: UUID, _ epoch: UUID) -> KelvinVaultBrowseKey {
            .init(workspace: space, epoch: epoch, itemsRevision: 1, documentsRevision: 1, recencyRevision: 1)
        }
        let history = KelvinVaultRecency(), ids = (0..<55).map { _ in UUID() }, all = Set(ids)
        precondition(history.recent(in: key(a, unlocked), available: all).isEmpty)
        for id in ids { history.record(id, workspace: a, epoch: unlocked) }
        precondition(history.recent(in: key(a, unlocked), available: all) == Array(ids.suffix(50).reversed()))
        for _ in 0..<2 { history.record(ids[6], workspace: a, epoch: unlocked) }
        precondition(history.recent(in: key(a, unlocked), available: [ids[6], ids[32]]) == [ids[6], ids[32]])
        precondition(history.recent(in: key(b, unlocked), available: all).isEmpty)
        precondition(history.recent(in: key(a, UUID()), available: all).isEmpty)
        history.record(ids[6], workspace: b, epoch: unlocked)
        history.forget([ids[6]], workspace: a, epoch: unlocked)
        precondition(history.recent(in: key(a, unlocked), available: [ids[6]]).isEmpty)
        precondition(history.recent(in: key(b, unlocked), available: all) == [ids[6]])
        history.record(ids[9], workspace: b, epoch: UUID())
        precondition(history.recent(in: key(a, unlocked), available: all).isEmpty)
        history.reset()

        func card(_ title: String, _ name: String) -> VaultItemSummary {
            .init(id: UUID(), workspaceID: a, kind: .password, title: title, username: name, lastRevealedAt: nil,
                  serviceName: nil, projectName: nil, purpose: nil, fields: [])
        }
        let cards = [card("Railway archive", "member"), card("Railway", "orchard"), card("Railway list", "reader")]
        let snapshot = try KelvinVaultBrowseSnapshot(key: key(a, unlocked), items: cards, documents: [])
        func search(_ query: String) throws -> [UUID] {
            try KelvinVaultMatches(request: .init(revision: snapshot.revision, query: query), snapshot: snapshot).rankedItems
        }
        let exact = try search("railway"), name = try search("ORCHARD"), prefix = try search("orch")
        precondition(exact == [cards[1].id, cards[0].id, cards[2].id])
        precondition(name == [cards[1].id] && prefix == name)
        let absent = try search("absent-code")
        precondition(absent.isEmpty)

        func session(_ id: String, current: Bool = false) -> KelvinAccountSessionRow {
            .init(id: id, method: "test", issued_at: 0, expires: nil, device_key: nil, current: current,
                  device_model: nil, platform: nil, app_version: nil, last_seen_at: nil)
        }
        let primary = session("first", current: true), secondary = session("second")
        precondition(KelvinAccountSessionsResponse(sessions: [primary, secondary]).isUnambiguous)
        for bad in [[], [secondary], [primary, session("first")], [primary, session("  ")],
                    [primary, session("second", current: true)]] {
            precondition(!KelvinAccountSessionsResponse(sessions: bad).isUnambiguous)
        }
    }
}
"""

if __name__ == "__main__":
    unittest.main()
