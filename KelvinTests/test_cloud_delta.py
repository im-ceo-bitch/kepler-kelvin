"""Compile actual delta implementation with real domain models and portable preferences adapter."""
from pathlib import Path
import subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[1]
class CloudDeltaChecks(unittest.TestCase):
    def run_checks(self, flow=False):
        source = (ROOT/'Kelvin/App/KelvinIdentity.swift').read_text()
        snapshot = source[source.index('struct KelvinCloudSnapshot:'):source.index('struct KelvinRemoteSnapshot:')]
        prefs = source[source.index('struct KelvinPreferences:'):source.index('    static var defaults: Self')]
        prefs += '    static var defaults: Self { .init(language: "en", accent: "Black", appearance: "System", useMemory: false, useHistory: true) }\n    static func read() -> Self { defaults }\n    func apply() {}\n}\n'
        with tempfile.TemporaryDirectory() as tmp:
            temp = Path(tmp); adapter = temp/'Snapshot.swift'; adapter.write_text('import Foundation\n'+prefs+snapshot+source[source.index('struct KelvinRemoteSnapshot:'):source.index('func kelvinBase64(')])
            adapter.write_text(adapter.read_text()+"""
func kelvinCanonical<T: Encodable>(_ value:T) throws -> Data { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]; return try e.encode(value) }
func kelvinDigest(_ data:Data) -> String { data.base64EncodedString() } // deterministic fixture only
""")
            sources = [ROOT/'Kelvin/Core'/f'{name}.swift' for name in ('Domain','Provider','MemoryPackage','ExecutionDomain')]
            sources += [ROOT/'Kelvin/Sources/KelvinEngine'/f'{name}.swift' for name in ('Store','EncryptedMemoryDatabase')]
            sources += [adapter, ROOT/'Kelvin/App/KelvinCloudDelta.swift']
            if flow:
                cloud = (ROOT/'Kelvin/App/KelvinStateCloud.swift').read_text()
                cloud = cloud[cloud.index('extension AppState {'):cloud.index('    // File selection')]
                a,b=cloud.index('    @discardableResult func reloadSelection('),cloud.index('    func syncCloud()')
                cloud=cloud[:a]+cloud[b:]
                part=temp/'CloudFlow.swift';part.write_text('import Foundation\n'+cloud+'}\n')
                sources += [part, ROOT/'Kelvin/App/KelvinOperationLedger.swift', ROOT/'KelvinTests/CloudSyncFlowFixture.swift']
            else:
                sources += [ROOT/'KelvinTests/CloudDeltaChecks.swift']
            exe = temp/'test'
            subprocess.run(['swiftc','-swift-version','5','-I',str(ROOT/'Kelvin/Sources/CSQLite'),*map(str,sources),'-o',str(exe)],check=True,timeout=90)
            subprocess.run([str(exe)],check=True,timeout=20)
    def test_delta(self): self.run_checks()
    def test_client_flow(self): self.run_checks(flow=True)
if __name__=='__main__': unittest.main()
