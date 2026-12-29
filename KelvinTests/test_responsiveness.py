"""Run production subset selection and AutoFill generation checks without customer data."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "KelvinTests"))
from benchmark_autofill import policies

SWIFT = ROOT / "Kelvin"
STORAGE = (SWIFT / "AutoFill/DeviceLogins.swift").read_text()
LOGINS = (SWIFT / "App/KelvinLogins.swift").read_text()
INTEL = (SWIFT / "App/KelvinStateIntelligence.swift").read_text()
ROOT_UI = (SWIFT / "App/KelvinRoot.swift").read_text()


def slice_of(source, start, end):
    a = source.index(start)
    return source[a:source.index(end, a)]


def executable():
    domain = (SWIFT / "Core/ExecutionDomain.swift").read_text()
    swift = policies(ROOT)
    swift += slice_of(STORAGE, "struct LoginIndexReceipt:", "enum DeviceLogins {")
    swift += "\n" + slice_of(domain, "enum PassOnlineContract {", "    static func clean(")
    swift += slice_of(domain, "    static func prompt(_ input: Input, planning:", "\n}\n") + "\n}\n"
    swift += "\n" + INTEL[INTEL.index("enum KelvinPromptFit {"):]
    swift += r'''
enum KelvinError: Error { case budgetExceeded, denied }
struct PassTopic: Sendable { let title: String }
struct PassOnlineReference: Sendable { let description: String }
typealias KelvinVaultBrowseKey = UUID
'''
    swift += slice_of(INTEL, "    private struct OnlineCandidates:", "    private func onlineCandidates(").replace("private struct", "struct")
    plan = slice_of(INTEL, "            let limit = initial.relevant", "\n        }\n        try checkTransfer(epoch)")
    answer = slice_of(INTEL, "                let limit = candidates.relevant", "\n            }\n            try checkTransfer(epoch)")
    return swift + CHECKS.replace("__PLAN__", plan).replace("__ANSWER__", answer)


CHECKS = r'''
@main struct ResponsivenessChecks {
    static let date = "2001-01-01", mode = "chat", text = "Вопрос 🌍", remembered = "ملاحظة"
    static let descriptions = ["Record 0"]
    static func planning(_ initial: OnlineCandidates, _ budget: Int) throws -> (OnlineCandidates, String) {
__PLAN__
    }
    static func reply(_ candidates: OnlineCandidates, _ budget: Int) throws -> String {
        let remembered: String? = Self.remembered
__ANSWER__
    }
    static func legacy(_ original: OnlineCandidates, planning: Bool) throws -> [(Int, [String: Any])] {
        var c = original
        var values: [(Int, [String: Any])] = []
        while true {
            let input = PassOnlineContract.Input(request: text, localDate: date, topics: planning ? c.topics.map(\.title) : [],
                availableRecords: planning ? c.records.map(\.description) : descriptions,
                recent: c.recent, relevant: c.relevant, rememberedFacts: planning ? c.facts : [remembered] + c.facts,
                mode: planning ? mode : "remember")
            let prompt = try PassOnlineContract.prompt(input, planning: planning, budget: Int.max)
            values.append((prompt.utf8.count, try content(prompt)))
            if !c.relevant.isEmpty { c.relevant.removeLast() }
            else if c.recent.count > (planning ? 2 : 0) { c.recent.removeFirst() }
            else if planning && c.records.count > 1 { c.records.removeLast() }
            else if !c.facts.isEmpty { c.facts.removeLast() }
            else if planning && !c.topics.isEmpty { c.topics.removeLast() }
            else { return values }
        }
    }
    static func content(_ prompt: String) throws -> [String: Any] {
        let data = Data(prompt.split(separator: "\n").last!.utf8)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    static func main() async throws {
        let first = DeviceLogin(user: "demo", hosts: ["site.test"], title: "A", password: "synthetic")
        let last = DeviceLogin(user: "demo2", hosts: ["test.test"], title: "B", password: "test-only")
        var a = LoginArchive(entries: [first, last], sourceToken: Data(repeating: 3, count: 32))
        let index = try LoginSearchIndex(a)
        precondition(index.position(last.id, in: a) == 1 && index.position(UUID(), in: a) == nil)
        a.entries.swapAt(0, 1)
        precondition(index.position(last.id, in: a) == nil)
        a.entries = [first, first]
        do { _ = try LoginSearchIndex(a); fatalError("ambiguous ID") } catch LoginFailure.changed {}
        a.entries = [first, last]
        let grant = Data(repeating: 4, count: 101), now = ContinuousClock.now
        let receipt = LoginIndexReceipt(a, grant: grant, now: now)!
        precondition(receipt.matches(a, grant: grant, force: false, now: now.advanced(by: .seconds(299))))
        precondition(!receipt.matches(a, grant: grant, force: false, now: now.advanced(by: .seconds(300))))
        precondition(!receipt.matches(a, grant: grant, force: true))
        precondition(!receipt.matches(a, grant: Data(repeating: 5, count: 101), force: false))
        var b = a
        b.sourceToken = Data(repeating: 0, count: 32)
        precondition(!receipt.matches(b, grant: grant, force: false))
        b.sourceToken = nil
        precondition(LoginIndexReceipt(b, grant: grant) == nil)
        a.revision = UUID()
        precondition(!receipt.matches(a, grant: grant, force: false) && index.position(first.id, in: a) == nil)

        let turns = (0..<9).map { PassOnlineContract.Turn(role: "user", text: "テスト/\($0)\n\"مرحبا\"") }
        let rows = OnlineCandidates(topics: (0..<6).map { PassTopic(title: "topic \($0)") },
            records: (0..<7).map { PassOnlineReference(description: "record \($0)") },
            recent: turns, relevant: turns, facts: ["synthetic", "🎶", "ёлка", ""])
        var tests = 0
        for planning in [true, false] {
            let reference = try legacy(rows, planning: planning)
            for threshold in reference.map({ $0.0 }) {
                for limit in [threshold, threshold - 1] {
                    let expected = reference.first { $0.0 <= limit }
                    do {
                        let actual: String
                        if planning {
                            let (c, prompt) = try Self.planning(rows, limit)
                            actual = prompt
                            let data = try content(prompt)
                            precondition(data["availableRecords"] as? [String] == c.records.map(\.description))
                            precondition(data["topics"] as? [String] == c.topics.map(\.title))
                        } else { actual = try reply(rows, limit) }
                        let parsed = try content(actual)
                        precondition(expected != nil && NSDictionary(dictionary: parsed).isEqual(to: expected!.1))
                    } catch KelvinError.budgetExceeded { precondition(expected == nil) }
                    tests += 1
                }
            }
        }
        var probes = 0
        let drop = try KelvinPromptFit.fit(limit: 1024) { value in
            probes += 1
            if value != 1024 { throw KelvinError.budgetExceeded }
            return value
        }
        precondition(drop == 1024 && probes <= 12)
        do {
            let _: Int = try KelvinPromptFit.fit(limit: 4) { _ in throw KelvinError.denied }
            fatalError("unrelated error ignored")
        } catch KelvinError.denied {}
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try KelvinPromptFit.fit(limit: 1) { _ in 0 }
        }
        do { _ = try await cancelled.value; fatalError("cancelled") } catch is CancellationError {}
        print("JSON boundary cases: \(tests), probes at 1024 removals: \(probes)")
    }
}
'''


class Responsiveness(unittest.TestCase):
    def test_executable_policies(self):
        with tempfile.TemporaryDirectory() as d:
            src = Path(d) / "Policies.swift"
            out = Path(d) / "checks"
            src.write_text(executable())
            subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", str(src), "-o", str(out)], check=True)
            subprocess.run([str(out)], check=True, timeout=20)

    def test_resume_is_owned(self):
        self.assertEqual(ROOT_UI.count("            scheduleResume()"), 2)
        self.assertEqual(ROOT_UI.count("await resumeHost()"), 1)
        self.assertIn("guard resumeJob == nil", ROOT_UI)
        self.assertIn("resumeTicket == ticket", ROOT_UI)
        self.assertGreaterEqual(ROOT_UI.count("cancelResume()"), 5)
        self.assertIn("resumeJob?.cancel()", ROOT_UI)

    def test_system_index_cannot_acknowledge_a_failure(self):
        publish = slice_of(STORAGE, "static func refreshIndex(", "    // Keep a valid grant")
        order = ("indexLock()", "try await current(", "state.receipt?.matches", "state.receipt = nil",
                 "replaceCredentialIdentities(", "do { try await current(", "state.foreground == foreground",
                 "state.receipt = LoginIndexReceipt(")
        self.assertEqual([publish.index(i) for i in order], sorted(publish.index(i) for i in order))
        self.assertGreaterEqual(ROOT_UI.count("DeviceLogins.forgetIndexReceipt()"), 2)
        self.assertIn("try await refresh(force: true)", LOGINS)
        self.assertIn("try await DeviceLogins.checkVersion(archive, scope: scope)", LOGINS)
        self.assertIn("results.prefix(visibleLimit)", LOGINS)
        self.assertIn("renderedQuery == query && results.count > visibleLimit", LOGINS)

    def test_devices_refresh_and_lock(self):
        devices = slice_of(ROOT_UI, "struct KelvinAccountSessionsPage:", "// Shared document actions")
        self.assertIn(".task(id: refreshRevision)", devices)
        self.assertIn("!opening && !loading", devices)
        self.assertNotIn("Task { await refresh()", devices)
        self.assertIn("state.sessionExpired || state.retired", devices)
        self.assertIn("list = SessionList(result.sessions)", devices)
        self.assertEqual(devices.count("rows.filter"), 1)
        self.assertIn("if !typeSize.isAccessibilitySize", devices)
        self.assertIn(".accessibilityElement(children: .combine)", devices)
        self.assertIn("discardSearchWords()", ROOT_UI)

    def test_reply_revalidates_after_cpu_work(self):
        body = slice_of(INTEL, "func vaultChatReply(", "func checkPassConsent(")
        self.assertEqual(body.count("force: true"), 1)
        self.assertLess(body.index("if !selected.isEmpty"), body.index("force: true"))
        final = body.split("prompt = try await KelvinBackground.run", 1)[1].split("let answer = try await directReply", 1)[0]
        for marker in ["try checkPassConsent(", "candidates.browseKey == vaultBrowseKey", "try checkTransfer(epoch)"]:
            self.assertIn(marker, final)


if __name__ == "__main__":
    unittest.main()
