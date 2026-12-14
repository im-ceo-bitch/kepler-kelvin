"""Source-level checks; device acceptance is required for glass and picker presentation."""
import unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
KIT=ROOT/'Kelvin/NativeComposerKit/Sources/NativeComposerKit'
APP=ROOT/'Kelvin/App'
class CompactChatMenu(unittest.TestCase):
    def test_scope_and_actions(self):
        chat=(APP/'KelvinDirectSIWC.swift').read_text()
        config=chat.split('private var config: ComposerConfiguration',1)[1].split('private var welcome:',1)[0]
        for enabled in ('c.compactAttachmentMenu = true','c.showCamera = secure.fields.isEmpty','c.builtInCamera = true','c.showPhotos = secure.fields.isEmpty','c.showFiles = secure.fields.isEmpty','c.showPassword = attachments.isEmpty','c.showPlugins = false'):
            self.assertIn(enabled,config)
        self.assertNotIn('c.extraActions',config)
        self.assertIn('public var compactAttachmentMenu = false',(KIT/'Configuration.swift').read_text())
    def test_panel_and_pickers(self):
        s=(KIT/'Composer.swift').read_text()
        controls=s.split('private var stableControls:',1)[1].split('private var normalSurface:',1)[0]
        self.assertIn('configuration.compactAttachmentMenu && hosted',controls)
        self.assertIn('anchorPreference(key: PlusAnchor.self',controls)
        actions=s.split('private func menuItems()',1)[1].split('private func toggleMenu()',1)[0]
        self.assertEqual(sorted(x for x in ['camera','photos','files','password'] if f'id: "{x}"' in actions),['camera','files','password','photos'])
        self.assertIn('openCamera()',actions); self.assertIn('photoPicker = true',actions); self.assertIn('filePicker = true',actions); self.assertIn('onPassword()',actions)
    def test_glass_and_dismissal(self):
        s=(KIT/'Presentation.swift').read_text()
        for v in ('content.glassEffect(', 'in: Circle()', 'frame(minHeight: 58)', 'portal.compactMenu', 'clippedRows', 'portal.dismiss()', 'accessibilityAction(.escape)'):
            self.assertIn(v,s)
        composer=(KIT/'Composer.swift').read_text()
        self.assertIn('phase != .active && configuration.compactAttachmentMenu',composer)
        self.assertIn('guard !configuration.inputLocked, !isGenerating, !importing, scenePhase == .active',composer)
    def test_document_access_preserved(self):
        chat=(APP/'KelvinDirectSIWC.swift').read_text()
        self.assertIn('presentDocumentAction(.help)',chat)
        for v in ('choose(.create(.choose))','choose(.open(query: ""))','choose(.exportVault)','choose(.importFile)'):
            self.assertIn(v,chat)
        self.assertIn('KelvinWalletTransferPage', (APP/'KelvinRoot.swift').read_text())
if __name__=='__main__': unittest.main()
