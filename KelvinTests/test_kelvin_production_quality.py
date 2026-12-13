"""Release wiring regressions; not substitutes for Apple compilation or security audit."""
from kelvin_state_source import state_source, feature
import plistlib
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

class ProductionQuality(unittest.TestCase):
    def test_document_reads_recheck_original_authorization(self):
        app = state_source()
        for name in ('loadPassDocuments', 'loadPassDocument'):
            body = app.split('    func '+name+'(', 1)[1].split('\n    func ', 1)[0]
            self.assertLess(body.index('let epoch = vaultAuthorizationEpoch'), body.index('Task.detached'))
            self.assertLess(body.index('.value'), body.index('try Task.checkCancellation()'))
            self.assertLess(body.index('try checkTransfer(epoch)'), body.index('return '))
            self.assertIn('guard workspace == w', body)
    def test_identity_and_signing_remain_consistent(self):
        project = (ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
        self.assertEqual(project.count('productType = "com.apple.product-type.application"'), 1)
        self.assertEqual(project.count('PRODUCT_BUNDLE_IDENTIFIER = com.kelvin.ac;'), 2)
        self.assertEqual(project.count('CODE_SIGN_ENTITLEMENTS = Kelvin/KelvinCloud.entitlements;'), 2)
        self.assertIn('relativePath = Kelvin/KelvinPassKit;', project)
        self.assertIn('productName = KelvinPassKit;', project)
        self.assertTrue((ROOT/'Kelvin/KelvinPassKit/Package.swift').is_file())
        self.assertNotIn('com.kepler.kelvin', project)
        ent = plistlib.loads((ROOT/'Kelvin/KelvinCloud.entitlements').read_bytes())
        self.assertIn('iCloud.com.kelvin.ac', ent['com.apple.developer.icloud-container-identifiers'])
    def test_preflight_never_deploys(self):
        source = (ROOT/'KelvinTests/verify_kelvin_pass_release.sh').read_text()
        for expected in ('swift test --package-path Kelvin/KelvinPassKit', 'run-native-transfer-checks.sh debug', 'run-native-transfer-checks.sh release', 'unittest discover', 'verify_id_release.sh archive'):
            self.assertIn(expected, source)
        for forbidden in ('altool', 'notarytool', 'git push', 'fastlane', 'xcrun upload'):
            self.assertNotIn(forbidden, source)
        existing = (ROOT/'KelvinTests/verify_id_release.sh').read_text()
        self.assertIn('CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO archive', existing)

if __name__ == '__main__': unittest.main()
