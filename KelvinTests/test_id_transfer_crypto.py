"""Compile the actual production archive/sync source with real crypto and storage doubles.
Apple platforms use CryptoKit/CommonCrypto; Linux uses an OpenSSL test shim.
This is not an Apple SDK or live CloudKit/Keychain UI integration test.
"""
from pathlib import Path
import platform, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[1]
class TransferCrypto(unittest.TestCase):
    def test_archive_and_file_sync(self):
        source = (ROOT/'Kelvin/App/KelvinIdentity.swift').read_text()
        implementation = source[source.index('// MARK: - Portable wallet encryption'):]
        fixture = (ROOT/'KelvinTests/IDTransferFixture.swift').read_text()
        core = [ROOT/'Kelvin/Core'/name for name in ('Domain.swift','Provider.swift','MemoryPackage.swift','ExecutionDomain.swift','KelvinBoundedFile.swift')]
        core += [ROOT/'Kelvin/Sources/KelvinEngine/VaultItem.swift']
        package = ROOT/'Kelvin/KelvinPassKit'
        subprocess.run(['swift','build','--package-path',str(package),'--jobs','4'],check=True,timeout=180)
        build = Path(subprocess.check_output(['swift','build','--package-path',str(package),'--show-bin-path'],text=True).strip())
        modulemap = build/'CKelvinCrypto.build/module.modulemap'
        objects = sorted((build/'KelvinPassKit.build').glob('*.swift.o')) + sorted((build/'CKelvinCrypto.build').glob('*.o'))
        assert objects and modulemap.is_file()
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp); swift = tmp/'Fixture.swift'; swift.write_text(fixture+'\n'+implementation)
            command = ['swiftc','-swift-version','5','-parse-as-library','-I',str(build/'Modules'),'-Xcc',f'-fmodule-map-file={modulemap}','-Xcc',f'-I{package}/Sources/CKelvinCrypto/include',*map(str,core),str(swift),*map(str,objects)]
            if platform.system() == 'Linux':
                obj = tmp/'crypto.o'
                subprocess.run(['clang','-c',str(ROOT/'KelvinTests/IDTransferCryptoLinux.c'),'-o',str(obj)],check=True,timeout=30)
                command += [str(obj),'-lcrypto','-ldl']
            elif platform.system() != 'Darwin': self.skipTest('Requires Apple crypto or Linux OpenSSL')
            exe=tmp/'fixture'; subprocess.run(command+['-o',str(exe)],check=True,timeout=120)
            subprocess.run([str(exe)],check=True,timeout=90)
if __name__ == '__main__': unittest.main()
