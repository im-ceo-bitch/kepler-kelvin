"""Static wiring checks; OS association, SwiftUI rendering and signing require Apple devices."""
import json, plistlib, re, unittest, struct
from pathlib import Path
from html.parser import HTMLParser
ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin/App'
class LinkParser(HTMLParser):
    def __init__(self): super().__init__(); self.links=[]; self.ids=set(); self.scripts=0
    def handle_starttag(self, tag, attrs):
        a=dict(attrs)
        if 'id' in a: self.ids.add(a['id'])
        if tag in ('a','link','img'):
            self.links.extend(a[k] for k in ('href','src') if k in a)
        if tag in ('script','form','iframe'): self.scripts+=1
class SystemIntegration(unittest.TestCase):
    def test_exported_type_and_association(self):
        p=plistlib.loads((ROOT/'Kelvin/Info.plist').read_bytes()); uti='com.kelvin.ac.kelvinpass'
        types={x['UTTypeIdentifier']:x for x in p['UTExportedTypeDeclarations']}
        self.assertEqual(types[uti]['UTTypeTagSpecification']['public.filename-extension'],['kelvinpass'])
        self.assertEqual(types[uti]['UTTypeTagSpecification']['public.mime-type'],'application/vnd.kelvin.pass')
        self.assertEqual(types[uti]['UTTypeConformsTo'],['public.data'])
        self.assertIn('com.kelvin.ac.pass',types)
        handlers=[x for x in p['CFBundleDocumentTypes'] if uti in x['LSItemContentTypes']]
        self.assertEqual(len(handlers),1); self.assertEqual(handlers[0]['CFBundleTypeRole'],'Viewer')
        self.assertEqual(handlers[0]['LSHandlerRank'],'Owner'); self.assertTrue(p['LSSupportsOpeningDocumentsInPlace'])
        self.assertEqual(handlers[0]['CFBundleTypeIconFiles'],types[uti]['UTTypeIconFiles'])
        self.assertNotIn('com.kelvin.ac.pass',handlers[0]['LSItemContentTypes'])
    def test_resources_are_packaged(self):
        proj=(ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
        phase=re.search(r'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = \(([^)]+)\)',proj).group(1)
        for size in (320,640):
            name=f'KelvinPassIcon{size}.png'; f=APP/'DocumentIcons'/name
            b=f.read_bytes(); self.assertEqual(b[:8],b'\x89PNG\r\n\x1a\n'); self.assertEqual(struct.unpack('>II',b[16:24]),(size,size))
            ref=re.search(r'([A-F0-9]{24}) = \{ isa = PBXFileReference; lastKnownFileType = image.png; path = "Kelvin/App/DocumentIcons/'+name,proj).group(1)
            build=re.search(r'([A-F0-9]{24}) = \{ isa = PBXBuildFile; fileRef = '+ref,proj).group(1)
            self.assertIn(build,phase)
        asset=APP/'Assets.xcassets/KelvinPassDocumentMark.imageset'; config=json.loads((asset/'Contents.json').read_text())
        self.assertTrue((asset/config['images'][0]['filename']).is_file())
    def test_gate_is_file_only_and_transient(self):
        s=(APP/'KelvinIdentity.swift').read_text(); gate=s.split('struct KelvinIdentityGate: View {',1)[1].split('private var loginContent:',1)[0]
        self.assertIn('.onOpenURL { url in receiveExternalDocument(url) }',gate)
        for token in ['url.isFileURL','startAccessingSecurityScopedResource','stopAccessingSecurityScopedResource','KelvinVaultFileReader.read','KelvinExternalPass(filename:','Task.checkCancellation()','incomingGeneration == generation','previous != nil && previous != next','clearIncomingDocument()','protectedDataWillBecomeUnavailableNotification']:
            self.assertIn(token,gate)
        self.assertNotIn('importWallet(',gate); self.assertNotIn('URLSession',gate)
    def test_handoff_reuses_locked_viewer(self):
        root=(APP/'KelvinRoot.swift').read_text(); sheet=root.split('struct KelvinExternalDocumentSheet: View {',1)[1].split('// Sidebar owns paging',1)[0]
        self.assertIn('.fullScreenCover(item: $incomingDocument)',root)
        self.assertIn('KelvinVaultProtectedPassViewer(state: state, document: viewer)',sheet)
        self.assertLess(sheet.index('try await state.authorizeVaultAccess()'),sheet.index('viewer = try VaultDocument'))
        for token in ('state.workspace == workspace','state.kelvinDocumentAuthorizationToken','phase == .active','Task.checkCancellation()','protectedDataWillBecomeUnavailableNotification','state.sessionExpired'):
            self.assertIn(token,sheet)
        for forbidden in ('importWallet(', 'commitKelvinImport(', 'savePassDocument(', 'URLSession', 'UserDefaults', 'KelvinPassSecurityEngine.open('): self.assertNotIn(forbidden,sheet)
    def test_brand_site_is_static_and_local(self):
        web=ROOT/'docs/kelvin-technologies'
        for name in ('index.html','ru.html'):
            p=LinkParser(); p.feed((web/name).read_text()); self.assertEqual(p.scripts,0)
            for target in p.links:
                if target.startswith('#'): self.assertIn(target[1:],p.ids)
                else: self.assertTrue((web/target).is_file(),target)
        self.assertEqual((web/'kelvinpass.png').read_bytes(),(APP/'DocumentIcons/KelvinPassIcon640.png').read_bytes())
if __name__=='__main__': unittest.main()
