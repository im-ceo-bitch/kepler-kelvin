"""Run the production snapshot inbox and main-actor renderer on a portable Swift toolchain."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1] / "Kelvin"
APP = ROOT / "App"
SOURCE = (APP / "KelvinRoot.swift").read_text(encoding="utf-8")


def section(source, beginning, end):
    offset = source.index(beginning)
    return source[offset:source.index(end, offset)]


class StreamRendering(unittest.TestCase):
    def test_private_export_requires_live_origin_and_acknowledgement(self):
        action = section(SOURCE, "private enum KelvinSelectionCopy", "struct KelvinAnswerActions")
        verify = action.index("try await state.answerTextForExport")
        write = action.index("board.setItems")
        self.assertIn("try Task.checkCancellation()", action[verify:write])
        self.assertIn("state.workspace == scope", action[verify:write])
        self.assertIn("state.vaultAuthorizationEpoch == authorization", action[verify:write])
        self.assertIn("UIApplication.shared.isProtectedDataAvailable", action[verify:write])
        self.assertLess(write, action.index("board.changeCount != before"))
        self.assertLess(action.index("board.changeCount != before"), action.index("KelvinHaptics.soft()"))
        self.assertIn("[.localOnly: true]", action)
        sheet = section(SOURCE, "private func exportSheet(", "private var toolbar:")
        self.assertIn("if authorized && payload.selection", sheet)
        self.assertIn("blocks: [.paragraph([.text(payload.text)])]", sheet)
        self.assertIn("await KelvinSelectionCopy.perform", sheet)
        self.assertNotIn(".textSelection(.enabled)", sheet)

    @unittest.skipUnless(shutil.which("swiftc"), "A Swift toolchain is needed")
    def test_production_plain_text_export(self):
        directory = ROOT / "RichResponses/Sources/KelvinRichResponses"
        model = (directory / "MarkdownDocumentModel.swift").read_text(encoding="utf-8")
        card = (directory / "InteractiveResponse.swift").read_text(encoding="utf-8")
        # Provide the parsed tree directly. Use the actual export and card parser
        # without needing to download Swift Markdown on a Linux test runner.
        run_swift("\n".join([
            card.split("#if os(iOS)", 1)[0],
            section(model, "public struct MarkdownDocumentModel:", "    public init(source: String)"),
            section(model, "    public var plainText: String", "    static func convert(_ node:"),
            "}", EXPORT_CHECKS
        ]))

    @unittest.skipUnless(shutil.which("swiftc"), "A Swift toolchain is needed")
    def test_production_inbox_and_renderer(self):
        run_swift(renderer_fixture() + "\n" + CHECKS)


def renderer_fixture():
    bounded = (ROOT / "Core/KelvinBoundedFile.swift").read_text(encoding="utf-8")
    domain = (ROOT / "Core/ExecutionDomain.swift").read_text(encoding="utf-8")
    contract = (APP / "PassSIWCContract.swift").read_text(encoding="utf-8")
    model = (ROOT / "RichResponses/Sources/KelvinRichResponses/MarkdownDocumentModel.swift").read_text(encoding="utf-8")
    implementation = section(SOURCE, "private final class KelvinReplyInbox", "@MainActor struct KelvinLiveReplyRow")
    # Keep the production actor, cancellation, parser input and clock logic. Only
    # the Apple view transaction, ObservableObject and Markdown AST are stand-ins.
    implementation = implementation.replace(": ObservableObject", "").replace("@Published ", "")
    return "\n".join([
        "import Foundation",
        section(bounded, "enum KelvinBackground {", "#if os(iOS)"),
        section(domain, "enum KelvinMarkdownStream {", "/// A Vault browse snapshot"),
        "struct PassResponseInfo: Sendable {}",
        next(line for line in contract.splitlines() if line.startswith("enum PassResponseEvent:")),
        section(SOURCE, "private struct KelvinAnswerSource:", "struct KelvinAnswer: View"),
        "enum Link {", section(model, "static func externalURL", "var presentationURL:"), "}",
        SUPPORT, implementation
    ])


def run_swift(swift):
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory)
        (path / "test.swift").write_text(swift, encoding="utf-8")
        subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors",
                        "-parse-as-library", "test.swift", "-o", "check"], check=True, cwd=path, timeout=90)
        subprocess.run([str(path / "check")], check=True, cwd=path, timeout=20)


SUPPORT = r"""
// Simulate a parser still running when a new render session starts.
final class Gate: @unchecked Sendable {
    static let shared = Gate()
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var arrived = false
    var waiting: Bool { lock.withLock { arrived } }
    func waitForReplacement() {
        lock.withLock { arrived = true }
        precondition(release.wait(timeout: .now() + 5) == .success)
    }
}
struct MarkdownDocumentModel: Sendable {
    let source: String
    init(source: String) {
        if source == "Blocked" { Gate.shared.waitForReplacement() }
        self.source = source
    }
}
final class KelvinMarkdownCache: Sendable {
    static let shared = KelvinMarkdownCache()
    func cachedDocument(_ text: String) -> MarkdownDocumentModel? { nil }
}
struct Transaction { var disablesAnimations = false }
func withTransaction(_ transaction: Transaction, _ update: () -> Void) { update() }
"""

CHECKS = r"""
@main @MainActor struct Checks {
    static func until(_ done: @MainActor () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while !done(), clock.now < deadline { await Task.yield() }
        precondition(done())
    }

    static func main() async {
        precondition(Link.externalURL("https://example.invalid/doc")?.host == "example.invalid")
        for link in ["file:///local", "https://user@example.invalid", "javascript:alert(0)",
                     "chatgpt-markdown://presentation/image", "https://example.invalid/\npath"] {
            precondition(Link.externalURL(link) == nil)
        }
        let inbox = KelvinReplyInbox()
        var wakes = 0
        for index in 0..<1_000 {
            if inbox.offer(.text(String(index))) { wakes += 1 }
        }
        precondition(wakes == 1)
        precondition(!inbox.offer(.thinking))
        precondition(!inbox.offer(.completed(.init())))
        precondition(!inbox.offer(.text("ignored")))
        guard case .text("999")? = inbox.drain() else { fatalError("last snapshot lost") }
        precondition(inbox.drain() == nil)

        let phases = KelvinReplyInbox()
        precondition(phases.offer(.thinking))
        precondition(!phases.offer(.webSearch))
        guard case .webSearch? = phases.drain() else { fatalError("progress stale") }
        precondition(!phases.offer(.text("")))
        precondition(phases.offer(.text("Sample")))
        phases.invalidate()
        precondition(phases.drain() == nil)
        precondition(!phases.offer(.text("Stale")))

        let live = KelvinLiveReply()
        let id = UUID()
        live.begin(id)
        let push = live.receiver(for: id)
        push(.text("Old source"))
        live.reset()
        live.begin(id)
        let active = live.receiver(for: id)
        push(.text("Earlier session"))
        active(.text("First"))
        active(.text("Complete"))
        active(.completed(.init()))
        active(.text("Late"))
        await until { live.document?.source == "Complete" }
        live.begin(id)
        let old = live.receiver(for: id)
        old(.text("Blocked"))
        await until { Gate.shared.waiting }
        live.begin(id)
        let fresh = live.receiver(for: id)
        old(.text("Stale"))
        fresh(.text("Visible\n~~~kelvin-card\n{\"content\":"))
        Gate.shared.release.signal()
        await until { live.document?.source == "Visible" }
        let ordinary = "Visible\n~~~swift\nlet x = 1"
        fresh(.text(ordinary))
        await until { live.document?.source == ordinary }
        let composed = "caf\u{E9}"
        let decomposed = "cafe\u{301}"
        precondition(composed == decomposed)
        precondition(KelvinAnswerSource(text: composed) != KelvinAnswerSource(text: decomposed))
        fresh(.text(composed))
        await until { live.document?.source.utf8.elementsEqual(composed.utf8) == true }
        fresh(.text(decomposed))
        fresh(.completed(.init()))
        await until { live.document?.source.utf8.elementsEqual(decomposed.utf8) == true }
        live.reset()
        precondition(live.document == nil)
    }
}
"""



EXPORT_CHECKS = r"""
@main struct ExportChecks {
    static func main() {
        let card = #"{"version":1,"kind":"checklist","title":"Plan","items":[{"label":"Second","checked":false}]}"#
        let doc = MarkdownDocumentModel(source: "fixture", blocks: [
            .quote([.list(start: nil, items: [
                .init(checked: true, blocks: [.paragraph([.text("First")])])
            ])]),
            .code(language: "kelvin-card", content: card),
            .code(language: "swift", content: "\tlet café = 1\n")
        ])
        let saved = ["0.0.0.99999": false, "1.0": true]
        precondition(doc.exportText(checklistState: saved) == "☐ First\n\nPlan\n☑ Second\n\n\tlet café = 1\n")
        precondition(doc.plainText == "☑ First\n\nPlan\n☐ Second\n\n\tlet café = 1\n")
        precondition(doc.source == "fixture")
    }
}
"""


if __name__ == "__main__":
    unittest.main()
