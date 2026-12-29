"""Exercise production routing on Swift 6. Fixtures are synthetic and never sent."""
from pathlib import Path
import shutil
import unittest

if __package__:
    from .test_stream_rendering import run_swift
else:
    from test_stream_rendering import run_swift

ROOT = Path(__file__).resolve().parents[1] / 'Kelvin'
CHAT = (ROOT / 'App/KelvinDirectSIWC.swift').read_text()


class PassSubmission(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift is required')
    def test_utf8_local_cloud_and_protected_routes(self):
        src = (ROOT/'Core/ExecutionDomain.swift').read_text()
        declarations = '\n'.join([
            'import Foundation',
            src[src.index('struct VaultCardMetadata:'):src.index('struct VaultChatRoute:')],
            'enum PassLocalDialogue {',
            src[src.index('    static func normalized(',src.index('enum PassLocalDialogue {')):src.index('    static func followUp(',src.index('enum PassLocalDialogue {'))],
            src[src.index('    private static let credentialPattern'):src.index('enum VaultSemanticSelection')],
            src[src.index('enum KelvinPassSubmissionPolicy {'):],
            RUNNER
        ])
        run_swift(declarations)

    def test_local_first_and_separate_buffers(self):
        submit = CHAT.split('private func submitOnline(', 1)[1].split('private func cancelSavingFiles()', 1)[0]
        credential = submit.split('case .credential:', 1)[1].split('case .files:', 1)[0]
        self.assertIn('session.buffer.text = ""', credential)
        self.assertIn('protectedBuffer.text = credential.title', credential)
        self.assertNotIn('classify', credential)
        self.assertNotIn('pendingSubmission =', credential)
        self.assertIn('if !once { enableDirectChat() }', submit)
        self.assertIn('case .files:', submit.split('case .chat:', 1)[0])
        self.assertIn('case .card:', submit.split('case .chat:', 1)[0])
        for name, end in [('saveAttachments', 'unlock'), ('saveProtected', 'send')]:
            save = CHAT.split('private func '+name+'(', 1)[1].split('private func '+end+'(', 1)[0]
            self.assertIn('if classify {', save)
            self.assertLess(save.index('if classify {'), save.index('inferPassAttachmentTopic('))
            self.assertIn('allowContext: false', save)
            self.assertNotIn('allowContext: true', save)
            self.assertIn('topic = nil', save)
            self.assertIn('state.vaultAuthorizationEpoch', save)
            self.assertNotIn('session.buffer.text =', save)

    def test_host_guards(self):
        owner = (ROOT/'App/KelvinRoot.swift').read_text()
        for event in ('state.vaultAuthorizationEpoch','state.session.account.id','state.workspace'):
            self.assertIn('.onChange(of: '+event+') { _, _ in passSession.invalidate()', owner)
        self.assertIn('private func protectedDataUnavailable() {\n        passSession.invalidate()', owner)
        self.assertIn('c.isStopping = session.stopping', CHAT)
        self.assertIn('c.onDocuments =', CHAT)
        self.assertIn('c.onNewTaskDraft =', CHAT)
        self.assertIn('onDismiss: { resumeTool(.consent) }', CHAT)
        self.assertIn('if scrollPolicy.shouldFollowLayout && pendingAnchor == nil', CHAT)
        self.assertIn('if session.running { session.cancel() }', CHAT)
        self.assertNotIn('Task.sleep',CHAT.split('private func scheduleFollow',1)[1].split('private func requestLatest',1)[0])


RUNNER = r"""
@main struct Check {
    typealias P = KelvinPassSubmissionPolicy
    static func main() {
        func route(_ text: String, files: Bool = false, fields: Bool = false, ready: Bool = true,
                   connected: Bool = false, organize: Bool = false) -> P.Route {
            P.resolve(text: text, files: files, fields: fields, ready: ready, connected: connected,
                      organize: organize, credential: P.isCredential(text))
        }
        let short = String(repeating: "я", count: 1249) + "!"
        let exact = String(repeating: "🌿", count: 625)
        let long = " " + exact
        precondition(short.utf8.count == 2499 && exact.utf8.count == 2500 && long.utf8.count == 2501)
        precondition(route(short, connected: true) == .chat && route(exact, connected: true) == .chat)
        precondition(route(long, connected: true) == .blocked && route(long, files: true) == .blocked)
        precondition(route(" \n ", connected: true) == .blocked)
        precondition(route("مرحبا") == .blocked && route("مرحبا", connected: true) == .chat)
        precondition(route("test", ready: false, connected: true) == .blocked)
        for isFile in [true,false] {
            let mode: P.Route = isFile ? .files : .card
            precondition(route("", files: isFile, fields: !isFile) == mode)
            precondition(route("note", files: isFile, fields: !isFile, ready: false) == .blocked)
            precondition(route("", files: isFile, fields: !isFile, connected: true, organize: true) == .blocked)
            precondition(route("note", files: isFile, fields: !isFile, organize: true) == .blocked)
            precondition(route("note", files: isFile, fields: !isFile, connected: true, organize: true) == mode)
        }
        precondition(route("test", files: true, fields: true, connected: true) == .blocked)
        for input in ["сохрани пароль Example: synthetic", " Add API key QA = fixture ", "save password: sample"] {
            precondition(route(input) == .credential && route(input, connected: true) == .credential)
            precondition(route(input, files: true, connected: true, organize: true) == .blocked)
            precondition(route(input, fields: true, connected: true) == .blocked)
            precondition(P.explanation(input, attachment: true, organize: false) != nil)
        }
        precondition(P.explanation("", attachment: true, organize: false) == nil)
        precondition(P.explanation(" ", attachment: true, organize: true) != nil)
        precondition(P.explanation(long, attachment: false, organize: false) != nil)
        let metadata = P.localCard(description: "Example\nSecond line", labels: ["Password"])
        precondition(metadata.title == "Example" && metadata.kind == "password")
        let key = P.localCard(description: exact, labels: ["Password","API Key"])
        precondition(key.title.utf8.count == 160 && key.kind == "apiKey")
        let combining = String(repeating: "a", count: 159) + "e\u{301}"
        precondition(P.title(combining).utf8.count == 159)
    }
}
"""

if __name__ == "__main__":
    unittest.main()
