"""Static checks for language selection before authentication; UI requires iOS."""
import unittest
from pathlib import Path
APP = Path(__file__).resolve().parents[1] / 'Kelvin/App'
class LoginLanguage(unittest.TestCase):
    def test_prelogin_picker_uses_shared_preference(self):
        source = (APP/'KelvinIdentity.swift').read_text()
        gate = source.split('struct KelvinIdentityGate: View', 1)[1].split('enum KelvinAttachments', 1)[0]
        self.assertIn('@AppStorage(KelvinLanguage.preferenceKey)', gate)
        self.assertIn('.sheet(isPresented: $languageSheet) { loginLanguagePage }', gate)
        login = gate.split('private var loginContent:', 1)[1]
        self.assertLess(login.index('Image(systemName: "globe")'), login.index('.disabled(!identity.legalConsent || identity.working)'))
        self.assertIn('Button { languageSheet = true }', login)
        self.assertIn('loginLanguageOption(KelvinLanguage.system', login)
        self.assertIn('ForEach(KelvinLanguage.available())', login)
        self.assertIn('language = code', login)
        self.assertNotIn('legalConsent =', login.split('private var loginLanguagePage:',1)[1])
        self.assertIn('KelvinLanguage.resolved(language, preferred: preferredLanguages)', (APP/'KelvinApp.swift').read_text())
    def test_existing_labels_translated(self):
        for resource in APP.glob('*.lproj/Localizable.strings'):
            for key in ('Language','System Default','Close','Language is saved on this device.'):
                self.assertIn(f'"{key}" = ', resource.read_text())
if __name__ == '__main__': unittest.main()
