"""UI wiring regression checks; rendering requires real iOS."""
import unittest, plistlib, re
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
APP=ROOT/'Kelvin/App'
class UnifiedExperience(unittest.TestCase):
    def test_assistant_clean_and_actions_wired(self):
        chat=(APP/'KelvinDirectSIWC.swift').read_text()
        welcome=chat.split('private var welcome: some View',1)[1].split('private var documentActionsReady',1)[0]
        self.assertNotIn('documentShortcut',welcome)
        config=chat.split('private var config: ComposerConfiguration',1)[1].split('private var welcome:',1)[0]
        self.assertNotIn('c.extraActions',config)
        self.assertIn('c.compactAttachmentMenu = true',config)
        self.assertIn('c.showPlugins = false',config)
        self.assertIn('presentDocumentAction(.help)',chat)
        for intent in ('choose(.create(.choose))','choose(.open(query: ""))','choose(.exportVault)','choose(.importFile)'):
            self.assertIn(intent,chat)
        self.assertIn('.scrollEdgeEffectHidden(true, for: .all)',chat)
        self.assertIn('configuration.extraActions', (ROOT/'Kelvin/NativeComposerKit/Sources/NativeComposerKit/Composer.swift').read_text())
    def test_no_active_root_privacy_overlay(self):
        for p in APP.glob('*.swift'):
            for line in p.read_text().splitlines():
                self.assertFalse('.overlay { if ' in line and '!= .active' in line and 'KelvinPrivacyShield' in line,p.name)
        self.assertIn('state.lockVaultAccess()', (APP/'KelvinRoot.swift').read_text())
    def test_brand_assets(self):
        icon=APP/'Assets.xcassets/KelvinBlack.appiconset/Black.png'
        from struct import unpack
        for suffix in ('Light','Dark','Tinted'):
            p=APP/f'Assets.xcassets/AppIcon.appiconset/AppIcon-{suffix}.png'
            self.assertEqual(unpack('>II',p.read_bytes()[16:24]),(1024,1024))
        launch=(APP/'KelvinLaunchMark.swift').read_text()
        self.assertIn('KelvinBrandWordmark',launch)
        self.assertNotIn('KelvinLockMark',launch)
        self.assertTrue(icon.exists())
    def test_mail_config_and_nav(self):
        p=plistlib.loads((ROOT/'Kelvin/Info.plist').read_bytes())
        client=p['KelvinMailGoogleClientID']
        self.assertTrue(client.endswith('.apps.googleusercontent.com'))
        self.assertIn('.'.join(reversed(client.split('.'))), [x for entry in p['CFBundleURLTypes'] for x in entry['CFBundleURLSchemes']])
        self.assertIn('config.edgeWidth = 24',(APP/'KelvinRoot.swift').read_text())
        self.assertIn('KelvinConnectedMail.swift',(ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text())
    def test_vault_categories_are_real(self):
        s=(APP/'KelvinVaultItems.swift').read_text()
        for value in ('state.select(space.id)','favoriteIDs.contains','state.vaultRecent.recent(in: snapshot.key','fileType = .photos','fileType = .documents','state.loadVaultBrowseSnapshot(workspace: workspace'):
            self.assertIn(value,s)
if __name__=='__main__': unittest.main()
