"""Portable execution of actual bounded I/O and source wiring checks; not an iOS performance benchmark."""
from pathlib import Path
import re, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[1]
class PerformanceReliability(unittest.TestCase):
    def test_bounded_file_runtime(self):
        with tempfile.TemporaryDirectory() as temp:
            exe = Path(temp)/'checks'
            sources = [ROOT/'Kelvin/Core'/f'{name}.swift' for name in ('Domain','Provider','MemoryPackage','ExecutionDomain','KelvinBoundedFile')]
            subprocess.run(['swiftc','-swift-version','5',*map(str,sources),str(ROOT/'KelvinTests/PerformanceFileChecks.swift'),'-o',str(exe)], check=True, timeout=90)
            subprocess.run([str(exe)],check=True,timeout=30)
    def test_target_wiring(self):
        project=(ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
        ref=re.search(r'(\w{24}) = \{ isa = PBXFileReference;[^\n]*path = "Kelvin/Core/KelvinBoundedFile.swift";',project).group(1)
        build=re.search(r'(\w{24}) = \{ isa = PBXBuildFile; fileRef = '+ref+r';',project).group(1)
        phase=re.search(r'isa = PBXSourcesBuildPhase;.*?files = \((.*?)\);',project).group(1)
        self.assertIn(build,phase)
    def test_background_paths(self):
        app=ROOT/'Kelvin/App'
        attachments=(app/'KelvinIdentity.swift').read_text().split('enum KelvinAttachments {',1)[1].split('struct KelvinAttachmentRow',1)[0]
        self.assertIn('hash.update(data: $0)',attachments)
        self.assertIn('expectedDigest: item.sha256',attachments)
        self.assertNotIn('Data(contentsOf:',attachments)
        root=(app/'KelvinRoot.swift').read_text()
        wallet=root.split('struct KelvinWalletTransferPage:',1)[1].split('struct KelvinPrivateFileSyncPage:',1)[0]
        for value in ('KelvinBackground.run','cancelFileRead()','generation == importGeneration','KelvinBoundedFile.read'):
            self.assertIn(value,wallet)
        self.assertIn('UIApplication.didReceiveMemoryWarningNotification',root)
        vault=(app/'KelvinVaultItems.swift').read_text()
        self.assertIn('List {',vault)
        self.assertIn('ForEach(visibleDocuments) { document in nativeFileRow(document) }',vault)
        self.assertIn('try await state.listVaultDocuments',vault)
        self.assertIn('reloadGeneration == reloadID',vault)
if __name__=='__main__': unittest.main()
