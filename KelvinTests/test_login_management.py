"""Run the production search/import policies against synthetic, in-memory rows."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1] / "Kelvin"
LOGINS = (ROOT / "App/KelvinLogins.swift").read_text()
STORAGE = (ROOT / "AutoFill/DeviceLogins.swift").read_text()


def between(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


def portable_source():
    # Use the same host validation, archive and entries as the iOS target.
    storage = STORAGE[STORAGE.index("enum LoginFailure:"):STORAGE.index("    static func service(")]
    storage += "}\n" + STORAGE[STORAGE.index("struct LoginArchive:"):STORAGE.index("// A save event")]
    policies = between(LOGINS, "// MARK: - Login management policies", "// MARK: - Session and navigation")
    # AuthenticationServices and CryptoKit are checked in the Apple test lane.
    policies = policies[:policies.index("    mutating func merge(")] + "}\n" + policies[policies.index("/// An immutable projection"):]
    return "import Foundation\n" + storage + policies + CHECKS


CHECKS = r'''
@main
struct LoginManagementChecks {
    static func main() async throws {
        func password(_ hosts: [String], _ value: String, user: String = "demo",
                      title: String = "Test") -> DeviceLogin {
            DeviceLogin(user: user, hosts: hosts, title: title, password: value)
        }
        precondition(LoginForm.host(" ExAMPLE.test ") == "example.test")
        precondition(LoginForm.host("https://EXAMPLE.test:443/path#frag") == "example.test")
        for invalid in ["", "http://example.test", "https://u@example.test",
                        "https://example.test:80", "https://", "example..test", "example.test/path"] {
            precondition(LoginForm.host(invalid) == nil)
        }
        let one = password(["example.test", "login.test"], "é")
        let duplicate = password(["login.test", "example.test"], "é")
        let widened = password(["login.test", "example.test", "other.test"], "é")
        let changed = password(["example.test", "login.test"], "e\u{301}")
        let user2 = password(["example.test"], "two", user: "demo2")
        let other = password(["other.test"], "three")
        let bridge = password(["login.test","other.test"], "é")
        let offline = password([], "four", title: "A Example.test")
        let invalid = password(["http://example.test"], "invalid")
        let empty = password(["example.test"], "")
        let pass = DeviceLogin(user: "demo", hosts: ["example.test"], title: "Test",
                               key: Data([1]), credentialID: Data([2]), handle: Data([3]))
        var altered = pass
        altered.key = Data([4])
        var newHandle = pass
        newHandle.handle = Data([5])

        var report = LoginImportReport()
        var archive = LoginArchive()
        var index = try LoginImportIndex(archive.entries)
        for row in [one, duplicate, widened, changed, user2, other, bridge, offline, offline,
                    empty, invalid, pass, pass, altered, newHandle] {
            report.accept(row, index: &index, archive: &archive)
        }
        precondition(archive.entries == [one, user2, other, offline, pass])
        precondition(report.added == 5 && report.keys == 1 && report.passwords == 4)
        precondition(report.unsupported == 2 && report.duplicates == 3 && report.unbound == 1)
        precondition(report.conflicts == 5)
        let replacement = DeviceLogin(id: one.id, user: one.user, hosts: one.hosts, title: one.title, password: "new")
        precondition(!LoginForm.overlaps(replacement, in: archive.entries))
        precondition(LoginForm.overlaps(changed, in: archive.entries))
        precondition(LoginForm.overlaps(bridge, in: archive.entries))
        precondition(!LoginForm.overlaps(pass, in: archive.entries))
        var legacy = LoginArchive(entries: [one, duplicate])
        var legacyIndex = try LoginImportIndex(legacy.entries)
        precondition(legacyIndex.append(duplicate, to: &legacy) == .conflict)
        precondition(legacy.entries == [one, duplicate])

        let search = try LoginSearchIndex(archive)
        let exact = try search.results("EXAMPLE.TEST", filter: .all)
        precondition(exact.count == 4 && exact.last?.id == offline.id)
        let passwords = try search.results("https://example.test/path", filter: .passwords)
        precondition(passwords.map(\.id) == [one.id, user2.id])
        let keys = try search.results(" demo  TEST ", filter: .passkeys)
        precondition(keys.map(\.id) == [pass.id])
        let unbound = try search.results("", filter: .unbound)
        precondition(unbound.map(\.id) == [offline.id])
        let secretQuery = try search.results("three", filter: .all)
        precondition(secretQuery.isEmpty)
        let alias = try search.results("login.test", filter: .passwords)
        precondition(alias.map(\.id) == [one.id])

        let many = (0..<5000).map { password(["s\($0).test"], "synthetic", user: "user\($0)") }
        var bulk = LoginArchive()
        var bulkIndex = try LoginImportIndex([])
        for row in many { precondition(bulkIndex.append(row, to: &bulk) == .added) }
        var repeated = try LoginImportIndex(bulk.entries)
        for row in many.reversed() { precondition(repeated.append(row, to: &bulk) == .duplicate) }
        precondition(bulk.entries.count == many.count)
        let bulkSearch = try LoginSearchIndex(bulk)
        let found = try bulkSearch.results("s3141.test user3141", filter: .passwords)
        precondition(found.count == 1 && found.first?.id == many[3141].id)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try LoginImportIndex(many)
        }
        do { try await task.value; fatalError("Import ignored cancellation") }
        catch is CancellationError {}
        let searchTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try bulkSearch.results("test", filter: .all)
        }
        do { try await searchTask.value; fatalError("Search ignored cancellation") }
        catch is CancellationError {}
    }
}
'''


class LoginManagementTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_production_policies_in_swift(self):
        with tempfile.TemporaryDirectory() as tmp:
            swift = Path(tmp) / "LoginChecks.swift"
            binary = Path(tmp) / "login-checks"
            swift.write_text(portable_source())
            subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6", "-warnings-as-errors",
                            str(swift), "-o", str(binary)], check=True, timeout=120)
            subprocess.run([str(binary)], check=True, cwd=tmp, timeout=60)

    def test_import_preserves_existing_and_reports_after_durable_change(self):
        merge = between(LOGINS, "mutating func merge(", "/// An immutable projection")
        for marker in ("DeviceLogin.host", "case .basicAuthentication", "case .passkey",
                       "DeviceLogin.domain", "P256.Signing.PrivateKey", "default: unsupported += 1"):
            self.assertIn(marker, merge)
        ui = between(LOGINS, "run(importingSelection: true)", "} else if let report")
        order = ["consumed = true", "importer.importCredentials", "KelvinBackground.run",
                 "try summary.merge", "try await commit(next)", "report = summary", "try await refresh()"]
        self.assertEqual([ui.index(k) for k in order], sorted(ui.index(k) for k in order))
        self.assertIn("else { try await verifyRevision() }", ui)
        self.assertIn("if summary.added > 0 { KelvinHaptics.success() }", ui)

    def test_private_data_stays_out_of_search_and_diagnostics(self):
        row = between(LOGINS, "struct Row: Identifiable", "init(_ entry: DeviceLogin)")
        for token in (" password:", " key:", " credentialID:", " handle:", ": DeviceLogin", ": Data"):
            self.assertNotIn(token, row)
        search = between(LOGINS, "private func searchChanged(", "private var credentials:")
        self.assertIn("requested == query", search)
        self.assertIn("KelvinBackground.run", search)
        for token in ("print(", "NSLog(", "UserDefaults", "@AppStorage", "@SceneStorage"):
            self.assertNotIn(token, LOGINS)

    def test_reveal_and_copy_require_an_active_revision(self):
        reveal = between(LOGINS, "private func toggleReveal(", "private func edited(")
        self.assertLess(reveal.index("try await verifyRevision()"), reveal.index("selected = id"))
        copy = between(LOGINS, "private func copy(", "private func deleteEntry(")
        self.assertLess(copy.index("try await verifyRevision()"), copy.index("board.setItems"))
        self.assertIn(".localOnly: true", copy)
        self.assertIn(".expirationDate: Date().addingTimeInterval(30)", copy)
        self.assertIn("Task.sleep(for: .seconds(15))", LOGINS)
        self.assertIn(".accessibilityHidden(true).transition(.identity)", LOGINS)
        lock = between(LOGINS, "private func lock()", "private func run(")
        for marker in ("operation?.cancel()", "index = nil", "results = []", "key = nil", "resetEditor()"):
            self.assertIn(marker, lock)

    def test_restore_and_removal_are_distinct_deliberate_choices(self):
        restore = between(LOGINS, "private func restore()", "private var importSection:")
        self.assertIn("!state.session.isLocal", restore)
        self.assertLess(restore.index("try await commit(result.archive)"), restore.index("recovery = Recovery"))
        self.assertIn("Delete from iPhone only", LOGINS)
        self.assertIn("Delete from iPhone and iCloud", LOGINS)
        remove = between(LOGINS, "private func deleteEntry(", "private func beginAdding()")
        self.assertIn("cloud: Bool = false", remove)
        order = ["if cloud", "!state.session.isLocal", "try await verifyRevision()",
                 "KelvinPasskeyBackup.delete", "removedBackup = id", "try await commit(next)"]
        self.assertEqual([remove.index(k) for k in order], sorted(remove.index(k) for k in order))
        self.assertIn("guard removedBackup == id", remove)
        self.assertIn("cloudAllowed: !state.session.isLocal", LOGINS)


if __name__ == "__main__":
    unittest.main()
