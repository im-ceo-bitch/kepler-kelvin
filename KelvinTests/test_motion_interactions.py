"""Executable policies and production integration seams for the iOS interaction layer."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "Kelvin" / "App"
PACKAGE = ROOT / "Kelvin" / "NativeComposerKit" / "Sources" / "NativeComposerKit"


def source(name):
    return (APP / ("Kelvin" + name + ".swift")).read_text()


def section(text, start, end):
    return text.split(start, 1)[1].split(end, 1)[0]


def run_checks(folder, name, *paths):
    target = str(folder / name)
    subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors", "-parse-as-library",
                    *map(str, paths), "-o", target], cwd=ROOT, check=True)
    subprocess.run([target], cwd=folder, check=True, timeout=30)


class MotionInteractions(unittest.TestCase):
    def test_feedback_and_focus_state_machines(self):
        production = section(source("Design"), "// MARK: - Portable interaction policies",
                             "// MARK: - Device feedback")
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            checks = folder / "InteractionChecks.swift"
            checks.write_text("import Foundation\n" + production + """
@main struct Checks {
    static func main() {
        var h = KelvinFeedbackGate()
        precondition(!h.accept(.impact, at: .nan, active: true))
        precondition(!h.accept(.selection, at: 0, active: false))
        precondition(h.accept(.impact, at: 0, active: true))
        precondition(!h.accept(.selection, at: 0.04, active: true))
        precondition(h.accept(.selection, at: 0.08, active: true))
        precondition(h.accept(.success, at: 0.20, active: true))
        precondition(!h.accept(.success, at: 0.33, active: true))
        precondition(h.accept(.error, at: 0.34, active: true))
        precondition(!h.accept(.error, at: 0.72, active: true))
        precondition(h.accept(.error, at: 0.75, active: true))
        precondition(!h.accept(.selection, at: 0.76, active: false))
        let w = UUID(), epoch = UUID()
        var f = KelvinFocusReturn()
        for surface: KelvinFocusReturn.Surface in [.draft, .activity, .drawer, .search, .connection] {
            f.capture(surface, focused: false, workspace: w, epoch: epoch)
            precondition(!f.consume(surface, workspace: w, epoch: epoch, permitted: true))
            f.capture(surface, focused: true, workspace: w, epoch: epoch)
            precondition(f.consume(surface, workspace: w, epoch: epoch, permitted: true))
            precondition(!f.consume(surface, workspace: w, epoch: epoch, permitted: true))
            f.capture(surface, focused: true, workspace: w, epoch: epoch)
            precondition(!f.consume(surface, workspace: UUID(), epoch: epoch, permitted: true))
            f.capture(surface, focused: true, workspace: w, epoch: epoch)
            precondition(!f.consume(surface, workspace: w, epoch: UUID(), permitted: true))
            f.capture(surface, focused: true, workspace: w, epoch: epoch)
            precondition(!f.consume(surface, workspace: w, epoch: epoch, permitted: false))
            precondition(!f.consume(surface, workspace: w, epoch: epoch, permitted: true))
            f.capture(surface, focused: true, workspace: w, epoch: epoch)
            f.cancel()
            precondition(!f.consume(surface, workspace: w, epoch: epoch, permitted: true))
        }
        f.capture(.drawer, focused: true, workspace: w, epoch: epoch)
        f.transfer(.drawer, to: .activity)
        precondition(!f.consume(.drawer, workspace: w, epoch: epoch, permitted: true))
        precondition(f.consume(.activity, workspace: w, epoch: epoch, permitted: true))
    }
}
""")
            run_checks(folder, "interactions", checks)

    def test_drawer_runtime(self):
        with tempfile.TemporaryDirectory() as directory:
            run_checks(Path(directory), "drawer", APP / "SpyderPassChatGPTClient.swift",
                       APP / "KelvinDrawerPhysics.swift", ROOT / "KelvinTests" / "NativeUI7Checks.swift")

    def test_vault_retry_and_late_completion(self):
        # Run the actual Swift methods. Substitute only the UI, storage and
        # haptic endpoints so we can suspend the save at a reproducible point.
        vault = source("VaultItems")
        editor = "private var canSaveEntry:" + section(
            vault, "private var canSaveEntry:", "private var vaultPresentation:")
        perform = "private func perform(refresh:" + section(
            vault, "private func perform(refresh:", "private func clearFileExport()")
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            checks = folder / "VaultRetryChecks.swift"
            checks.write_text("""
import Foundation
enum Failure: Error { case offline }
@MainActor enum KelvinHaptics {
    static var successes = 0, errors = 0
    static func success() { successes += 1 }
    static func error() { errors += 1 }
}
@MainActor final class Storage {
    var vaultAuthorizationEpoch = UUID(), busy = false, live = true, attempts = 0
    var complete: CheckedContinuation<Void, Error>?
    func requireInteractiveSession() throws { if !live { throw Failure.offline } }
    func addVaultItem(workspace: UUID, kind: Int, title: String, username: String, secret: String) async throws {
        attempts += 1
        try await withCheckedThrowingContinuation { complete = $0 }
    }
}
// Reproduce the shared, nonmutating storage semantics of State in a View.
@propertyWrapper final class Box<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
@main @MainActor struct Editor {
    let state = Storage(), workspace = UUID(), kind = 0
    @Box var entryGeneration = UUID()
    @Box var adding = true
    @Box var unlocked = true
    @Box var busy = false
    @Box var title = "Test"
    @Box var username = ""
    @Box var secret = "synthetic"
    @Box var notice = ""
    @Box var entryFocus: Int? = nil
    func reload() async {}
""" + editor + perform + """
    func start() async {
        saveEntry()
        saveEntry()
        while state.complete == nil { await Task.yield() }
        precondition(busy)
    }
    func finish(_ outcome: Result<Void, Error>) async {
        let pending = state.complete!
        state.complete = nil
        pending.resume(with: outcome)
        while busy { await Task.yield() }
    }
    static func main() async {
        let editor = Editor()
        await editor.start()
        await editor.finish(.failure(Failure.offline))
        precondition(editor.adding && editor.secret == "synthetic" && !editor.notice.isEmpty)
        precondition(editor.state.attempts == 1 && KelvinHaptics.errors == 1 && KelvinHaptics.successes == 0)
        await editor.start()
        await editor.finish(.success(()))
        precondition(!editor.adding && editor.secret.isEmpty && editor.title.isEmpty)
        precondition(editor.state.attempts == 2 && KelvinHaptics.successes == 1)
        for scenario in 0...6 {
            let other = Editor()
            await other.start()
            switch scenario {
            case 0: other.unlocked = false
            case 1: other.state.vaultAuthorizationEpoch = UUID()
            case 2: other.state.live = false
            case 3: other.adding = false
            case 4: break
            default: other.entryGeneration = UUID(); other.secret = "new entry"
            }
            let outcome: Result<Void, Error> = scenario == 6 ? .success(()) :
                (scenario == 4 ? .failure(CancellationError()) : .failure(Failure.offline))
            await other.finish(outcome)
            if scenario < 5 { precondition(other.secret.isEmpty) }
            else { precondition(other.secret == "new entry" && other.adding && other.notice.isEmpty) }
            precondition(KelvinHaptics.successes == 1)
        }
    }
}
""")
            run_checks(folder, "retry", checks)

    def test_menus_and_inflight_private_edits(self):
        vault = source("VaultItems")
        for marker in ["state.vaultRevealOwner == nil { fileActions(document)",
                       "if choosingAddAction || state.vaultRevealOwner != nil",
                       "kelvin.vault.conceal", "if phase == .interacting { concealCards() }"]:
            self.assertIn(marker, vault)
        self.assertIn("if choosingSettings || selected != nil", source("Logins"))
        self.assertIn("capturePanel.disabled(job != nil)", source("AmbientExperience"))
        self.assertIn("locked: !enabled", (PACKAGE / "PrivateField.swift").read_text())
        composer = (PACKAGE / "Composer.swift").read_text()
        self.assertNotIn("self.error = error.localizedDescription", composer)
        self.assertIn("NSUserCancelledError", composer)

    def test_keyboard_and_draft_handoff(self):
        root = source("Root")
        chat = source("DirectSIWC")
        self.assertNotIn("keyboardWillHideNotification", root)
        self.assertIn(".kelvinDockedKeyboardChanged", root)
        self.assertIn("if !docked { finishKeyboardDismissal() }", root)
        self.assertIn("window.keyboardLayoutGuide.layoutFrame", (PACKAGE / "KeyboardObserver.swift").read_text())
        draft = section(root, "private func beginDraft()", "private func requestActivity()")
        self.assertLess(draft.index("focusReturn.capture"), draft.index("focused = false"))
        self.assertIn("Button { newTaskDraft() }", chat)
        self.assertIn("focusReturn.transfer(.drawer, to: .activity)", root)
        for surface in ["search", "connection"]:
            self.assertIn("resumeTool(." + surface + ")", chat)
        resume = section(chat, "private func resumeTool(", "private var passSearchSurface:")
        self.assertIn("state.vaultAuthorizationEpoch", resume)
        self.assertIn("secure.fields.isEmpty", resume)

    def test_pending_intent_is_not_consumed_behind_a_modal(self):
        root = source("Root")
        receive = section(root, "private func receiveQuickAccess()", "private func openQuickAccess(")
        for guard in ["!passNavigationBlocked", "!presentingActivity", "quickMode == nil",
                      "incomingDocument == nil", "if menu", "!state.sessionExpired"]:
            self.assertLess(receive.index(guard), receive.index("quickRouter.consume"))
        self.assertIn("onChange(of: quickMode == nil && !passNavigationBlocked)", root)

    def test_redaction_before_movement(self):
        root = source("Root")
        self.assertIn("onOpening: revokeVisibleSecret", root)
        switch = section(root, "private func changeSection(", "private func revokeVisibleSecret()")
        self.assertLess(switch.index("revokeVisibleSecret()"), switch.index("page = destination"))
        self.assertIn("KelvinMotion.conceal { state.revokeVaultReveal() }", root)
        self.assertIn("KelvinMotion.conceal { quickMode = nil }", root)
        self.assertIn("transaction.disablesAnimations = true", source("Design"))
        shell = source("DrawerShell")
        self.assertLess(shell.rindex("onOpening()"), shell.rindex("driver.beginDrag("))

    def test_acknowledgement_follows_commit(self):
        save = section(source("AmbientExperience"), "private func save()", "private func cancelWork()")
        self.assertLess(save.index("try await state.saveVaultCard"), save.index("receipt = true"))
        self.assertLess(save.index("state.vaultAuthorizationEpoch == epoch"), save.index("KelvinHaptics.success()"))
        copy = section(source("Root"), "let pasteboard = UIPasteboard.general", "case .speech:")
        self.assertLess(copy.index("changeCount != before"), copy.index("copied = true"))
        self.assertIn("copySequence == sequence", source("Root"))

    def test_motion_is_scoped_to_outgoing_rows(self):
        chat = source("DirectSIWC")
        transition = section(chat, "private func outgoingTransition(", "private func transcriptTracking(")
        for marker in ["!reduceMotion", "turn.id == stagedTurn?.id", "stagedAttachments.isEmpty",
                       "turn.protectedAttachmentCount == nil", "removal: .identity"]:
            self.assertIn(marker, transition)
        self.assertNotIn(".animation(", section(chat, "ForEach(entries.dropFirst", "private func outgoingTransition("))
        self.assertIn("active && !reduceMotion && voiceLevel != level", source("AmbientExperience"))


if __name__ == "__main__":
    unittest.main()
