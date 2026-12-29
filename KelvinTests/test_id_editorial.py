"""Offline content and privacy regressions, not an iOS UI test."""
from pathlib import Path
import subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[1]
ROOT_SOURCE = (ROOT/'Kelvin/App/KelvinRoot.swift').read_text()
IDENTITY = (ROOT/'Kelvin/App/KelvinIdentity.swift').read_text()
class EditorialTests(unittest.TestCase):
    def test_navigation_and_content(self):
        for route in ('KelvinEditorialAboutPage()', 'KelvinEditorialBlogPage()', 'KelvinLegalHistoryPage(accountID: state.session.account.id)'):
            self.assertIn(route, ROOT_SOURCE)
        content = ROOT_SOURCE.split('private enum KelvinEditorialArticle:',1)[1].split('private struct KelvinLegalHistoryPage:',1)[0]
        for kind in ('wallet', 'iCloud', 'sessions', 'privateChat'):
            self.assertIn('case .'+kind, content)
        for forbidden in ('URLSession', 'KelvinCloudAPI', 'PassSIWCAccount', 'protectedValues', 'revealVault', 'session.token'):
            self.assertNotIn(forbidden, content)
        self.assertIn('ForEach(KelvinEditorialArticle.allCases)', content)
        self.assertIn('KelvinEditorialLanguagePicker', content)
        self.assertNotIn('No blog posts are available in this version.',ROOT_SOURCE)
    def test_revision_documents_match(self):
        for kind in ('privacy','terms'):
            for lang in ('en','ru'):
                base = (ROOT/'docs/legal'/f'{kind}.{lang}.md').read_text()
                draft = (ROOT/'docs/legal'/f'{kind}.1.1-draft.{lang}.md').read_text()
                self.assertGreater(len(draft),len(base))
                for line in draft.splitlines():
                    if line.startswith('## '): self.assertIn(line[3:], IDENTITY)
                    elif line and not line.startswith(('#','Version','Версия')): self.assertIn(line,IDENTITY)
        self.assertIn('static let version = "1.0"', IDENTITY)
        self.assertIn('var revision: KelvinLegalRevision = .bundled', IDENTITY)
        self.assertIn('revision == .proposed', IDENTITY)
        self.assertIn('kelvin.legal.acceptance." + accountID', ROOT_SOURCE)
    def test_revision_and_receipt_runtime(self):
        core = IDENTITY.split('enum KelvinLegalDocument:',1)[1].split('struct KelvinLegalLinks:',1)[0]
        source = 'import Foundation\nenum KelvinLegalDocument:' + core + '''
@main struct Checks {
    static func main() {
        let name = "kelvin.fixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        for document in KelvinLegalDocument.allCases {
            for russian in [false, true] {
                let current = KelvinLegalRevision.bundled.sections(document, russian: russian)
                let next = KelvinLegalRevision.proposed.sections(document, russian: russian)
                precondition(next.count > current.count)
                precondition(zip(current, next).allSatisfy { a, b in a.0 == b.0 && a.1 == b.1 })
            }
        }
        precondition(KelvinLegalRevision.proposed.version == "1.1")
        KelvinLegalDocument.recordAcceptance(account: "fixture", defaults: defaults, date: Date(timeIntervalSince1970: 0))
        let receipt = defaults.dictionary(forKey: "kelvin.legal.acceptance.fixture") as! [String:String]
        precondition(receipt["termsVersion"] == "1.0" && receipt["privacyVersion"] == "1.0")
        precondition(receipt["acceptedAt"] == "1970-01-01T00:00:00Z")
    }
}
'''
        with tempfile.TemporaryDirectory() as t:
            f=Path(t)/'check.swift'; f.write_text(source)
            exe=Path(t)/'check'
            subprocess.run(['swiftc','-swift-version','5','-parse-as-library',str(f),'-o',str(exe)],check=True,timeout=60)
            subprocess.run([str(exe)],check=True,timeout=10)
    def test_file_sync_authorization_between_chunks(self):
        for operation in ('upload(_ bytes:', 'download(ref:'):
            block=IDENTITY.split('private func '+operation,1)[1].split('\n    private func ',1)[0].split('\n    func ',1)[0]
            self.assertIn('for part in 0..<ref.parts {\n            try await check()', block)
            self.assertGreaterEqual(block.count('try await check()'),2)
        self.assertIn('db: db, check: check)', IDENTITY)
    def test_session_failure_disables_stale_actions(self):
        source=ROOT_SOURCE.split('@MainActor private struct KelvinAccountSessionsPage:',1)[1].split('private enum KelvinWalletMode',1)[0]
        clear = source.split('private func clearSessions()', 1)[1].split('private func choose(', 1)[0]
        refresh = source.split('private func refresh() async', 1)[1].split('private func revoke(', 1)[0].split('} catch {', 1)[1]
        revoke = source.split('private func revoke(', 1)[1].split('// Shared document actions', 1)[0].rsplit('} catch {', 1)[1]
        for path in (clear, refresh, revoke):
            for reset in ('loaded = false', 'list = SessionList()', 'selected = nil', 'editing = false'):
                self.assertIn(reset, path)
        self.assertIn('sessionRequest = UUID()', clear)
        self.assertIn('confirmation = false; allConfirmation = false', clear)
        self.assertIn('withAnimation(KelvinMotion.selection(reduceMotion))',source)
        motion=(ROOT/'Kelvin/App/KelvinDesign.swift').read_text().split('static func selection(_ reduced: Bool)',1)[1].split('static func presentation',1)[0]
        self.assertIn('KelvinInteractionMotion.selection.animation(reduced: reduced)',motion)
if __name__ == '__main__': unittest.main()
