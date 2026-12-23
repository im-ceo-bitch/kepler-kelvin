"""Portable type checks and source wiring; rendering and video decoding require iOS."""
from pathlib import Path
import subprocess
import tempfile
import unittest
ROOT=Path(__file__).resolve().parents[1]
APP=ROOT/'Kelvin/App'
class FileExperience(unittest.TestCase):
    def test_file_identity_runtime(self):
        with tempfile.TemporaryDirectory() as t:
            exe=Path(t)/'file-identity'
            subprocess.run(['swiftc','-swift-version','5',str(APP/'KelvinFileIdentity.swift'),str(ROOT/'KelvinTests/FileIdentityChecks.swift'),'-o',str(exe)],check=True,timeout=60)
            subprocess.run([str(exe)],check=True,timeout=10)
    def test_search_scoped_to_vault(self):
        s=(APP/'KelvinRoot.swift').read_text(); host=s.split('private func menuButton',1)[0]
        self.assertEqual(host.count('.tabItem {'),4)
        self.assertEqual(host.count('.searchToolbarBehavior(.minimize)'),1)
        self.assertIn('search: $vaultSearch, rootDashboard: true',host)
        reset=host.split('private func resetVaultSearch()',1)[1].split('private var tabs:',1)[0]
        self.assertIn('vaultSearchPresented = false', reset)
        self.assertIn('vaultSearch = ""', reset)
        tabs=host.split('private var tabs:',1)[1].split('private var drawerMenu:',1)[0]
        for event in ('page', 'state.workspace', 'state.vaultAuthorized', 'scenePhase'):
            callback=tabs.split('.onChange(of: '+event+')',1)[1].split('.onChange(',1)[0]
            self.assertIn('resetVaultSearch()', callback)
        self.assertIn('resetVaultSearch()', host.split('private func protectedDataUnavailable()',1)[1].split('private var protectedSurface:',1)[0])
    def test_preview_no_plaintext_disk_and_authorization(self):
        s=(APP/'KelvinFilePreview.swift').read_text()
        for value in ('KelvinThumbnailLane.acquire()', 'loadPassDocument(document.id, workspace: workspace, maximumBytes: Self.thumbnailMaximumBytes)', 'thumbnailToken == token', 'state.kelvinDocumentAuthorizationToken(workspace: workspace) == authorization', 'CGImageSourceCreateThumbnailAtIndex', 'AVAssetResourceLoaderDelegate', 'didReceiveMemoryWarningNotification', 'protectedDataWillBecomeUnavailableNotification', '.onDisappear { clear() }'):
            self.assertIn(value,s)
        for value in ('FileManager','temporaryDirectory','.write(to:','URLSession'):
            self.assertNotIn(value,s)
    def test_filter_layout_and_existing_management(self):
        s=(APP/'KelvinVaultItems.swift').read_text()
        for value in ('typeFilter: fileType, categoryFilter: documentCategory?.rawValue', 'LazyVGrid', 'state.select(space.id)', 'action: .delete', 'action: .category(category)', 'share: true', 'action: .rename(name)', 'photoLayout = value', 'fileLayout = value', 'fileType = .photos', 'fileType = .documents'):
            self.assertIn(value,s)
        self.assertNotIn('Picker("Category", selection: $documentCategory)',s)
    def test_new_sources_registered(self):
        p=(ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
        for name,ref,build in [('KelvinFileIdentity','D33100000000000000000001','D33100000000000000000002'),('KelvinFilePreview','D33100000000000000000003','D33100000000000000000004')]:
            self.assertIn(name+'.swift',p)
            self.assertIn(ref, p.split('isa = PBXGroup; children = (',1)[1].split(');',1)[0])
            self.assertIn(build,p.split('isa = PBXSourcesBuildPhase;',1)[1].split(');',1)[0])
if __name__=='__main__': unittest.main()
