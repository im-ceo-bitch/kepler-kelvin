"""Static regression checks; device interaction and actual sign-in require iOS."""
import unittest
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin/App'
class LegalAcceptance(unittest.TestCase):
    def test_fresh_login_guards_and_record(self):
        src = (APP/'KelvinIdentity.swift').read_text()
        self.assertIn('@Published var legalConsent = false', src)
        for signature in ('func startLocal() {', 'func google() async {', 'func apple() async {'):
            self.assertIn('guard installationReady, session == nil, !working, legalConsent else', src.split(signature,1)[1].split('\n',2)[1])
        accept = src.split('private func accept(_ value:',1)[1].split('\n',1)[0]
        self.assertIn('session == nil, legalConsent else',accept)
        self.assertLess(accept.index('KelvinSessionStore.save(value)'),accept.index('KelvinLegalDocument.recordAcceptance'))
        self.assertIn('legalConsent = false',accept)
        self.assertIn('importLocal = false; legalConsent = false; session = nil', src)
        self.assertIn('if let existing { activate(existing) }',src)
        self.assertIn('.disabled(!identity.legalConsent || identity.working)',src)
        self.assertIn('Button { identity.legalConsent.toggle() }',src)
        spyder = (APP/'KelvinSpyderIdentity.swift').read_text()
        self.assertIn('guard !working, linking || identity.legalConsent else',spyder)
        self.assertIn('guard identity.legalConsent else { throw KelvinError.denied }',spyder)
    def test_documents_available_without_login_and_in_settings(self):
        src = (APP/'KelvinIdentity.swift').read_text()
        self.assertIn('.sheet(item: $legalDocument)',src)
        self.assertIn('ForEach(KelvinLegalDocument.allCases)',src)
        self.assertIn('Text(verbatim: "English").tag(false)',src)
        self.assertIn('Text(verbatim: "Русский").tag(true)',src)
        self.assertIn('if linking { KelvinLegalLinks() }',(APP/'KelvinSpyderIdentity.swift').read_text())
        self.assertGreaterEqual((APP/'KelvinRoot.swift').read_text().count('KelvinLegalLinks()'),2)
        for kind in ('privacy','terms'):
            for locale in ('en','ru'):
                doc=(ROOT/'docs/legal'/f'{kind}.{locale}.md').read_text()
                self.assertGreater(doc.count('\n## '),5)
                for line in doc.splitlines():
                    if line.startswith('## '): self.assertIn(line[3:],src)
                    elif line and not line.startswith('#') and not line.startswith(('Version','Версия')): self.assertIn(line,src)
if __name__=='__main__': unittest.main()
