import unittest, plistlib, re
from pathlib import Path
root = Path(__file__).resolve().parents[1]
def plist(name):
    return plistlib.loads((root/'Kelvin'/name).read_bytes())
class DeviceLoginIntegration(unittest.TestCase):
    def test_group(self):
        e = plist('AutoFill/Provider.entitlements')
        self.assertTrue(e['com.apple.developer.authentication-services.autofill-credential-provider'])
        self.assertEqual(e['com.apple.security.application-groups'], ['group.com.kelvin.ac.autofill'])
        self.assertEqual(e['com.apple.developer.icloud-services'],['CloudKit'])
        self.assertEqual(e['com.apple.developer.icloud-container-identifiers'],['iCloud.com.kelvin.ac'])
        self.assertEqual(len(e),4)
        for key,value in e.items(): self.assertEqual(plist('KelvinCloud.entitlements')[key],value)
    def test_exchange(self):
        self.assertIn('ASCredentialExchangeActivityType',plist('Info.plist')['NSUserActivityTypes'])
        ext = plist('AutoFill/Info.plist')['NSExtension']
        self.assertEqual(ext['NSExtensionPrincipalClass'],'$(PRODUCT_MODULE_NAME).Provider')
        caps=ext['NSExtensionAttributes']['ASCredentialProviderExtensionCapabilities']
        self.assertEqual(caps['SupportedCredentialExchangeVersions'],['1.0'])
        self.assertTrue(plist('Info.plist')['ASCredentialProviderExtensionCapabilities']['ProvidesPasskeys'])
        for k in ('SupportsSavePasswordCredentials','ProvidesPasswords','ProvidesPasskeys','SupportsCredentialExchange'): self.assertIs(caps[k],True)
    def test_target_membership(self):
        project=(root/'Kelvin.xcodeproj/project.pbxproj').read_text()
        phases=re.findall(r'isa = PBXSourcesBuildPhase; .*?files = \(([^)]+)\);',project)
        for path,expected in [('AutoFill/Provider.swift',[0,0,0,1]),('AutoFill/DeviceLogins.swift',[1,0,0,1]),('AutoFill/Passkey.swift',[1,0,0,1]),('AutoFill/PasskeyBackup.swift',[1,0,0,1]),('App/KelvinLogins.swift',[1,0,0,0])]:
            ref,=re.findall(r'([A-F0-9]{24}) = \{ isa = PBXFileReference; [^\n]+path = "Kelvin/'+re.escape(path)+'";',project)
            builds = re.findall(r'([A-F0-9]{24}) = \{ isa = PBXBuildFile; fileRef = '+ref+';',project)
            self.assertEqual([sum(phase.count(i) for i in builds) for phase in phases], expected)
        self.assertEqual(project.count('CODE_SIGN_ENTITLEMENTS = Kelvin/AutoFill/Provider.entitlements;'),2)
    def test_local_only(self):
        for f in (root/'Kelvin/AutoFill').glob('*.swift'):
            content=f.read_text()
            if f.name != 'PasskeyBackup.swift':
                self.assertNotIn('CloudKit',content)
                self.assertNotIn('CKContainer',content)
            else:
                self.assertIn('privateCloudDatabase',content)
                self.assertIn('row.password == nil',content)
                self.assertNotIn('publicCloudDatabase',content)
                self.assertNotIn('sharedCloudDatabase',content)
            for term in ('URLSession','UIPasteboard','UserDefaults','print(','NSLog('):
                self.assertNotIn(term,content)
if __name__=='__main__': unittest.main()
