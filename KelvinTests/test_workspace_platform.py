"""Source/target checks; the backend tests execute the actual SQL and API through node:sqlite."""
import re, unittest, xml.etree.ElementTree as ET
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
P=(ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
MAC=(ROOT/'Kelvin/Mac/KelvinMacApp.swift').read_text()
MOBILE=(ROOT/'Kelvin/App/KelvinWorkspaceMobile.swift').read_text()
SHARED=(ROOT/'Kelvin/Shared/KelvinWorkspace.swift').read_text()
BACK=(ROOT/'backend/src/workspace.mjs').read_text()
class WorkspacePlatform(unittest.TestCase):
    def test_native_targets_and_scheme(self):
        app_targets=re.findall(r'isa = PBXNativeTarget;[^\n]+name = (\w+);[^\n]+productType = "com.apple.product-type.application"',P)
        self.assertEqual(set(app_targets),{'Kelvin','KelvinMac'})
        self.assertEqual(P.count('PRODUCT_BUNDLE_IDENTIFIER = com.kelvin.ac;'),4)
        mac_configs = re.findall(r'SDKROOT = macosx; SUPPORTED_PLATFORMS = macosx; [^\n]*?PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);', P)
        self.assertEqual(mac_configs, ['com.kelvin.ac', 'com.kelvin.ac'])
        for path in ('Kelvin/Shared/KelvinWorkspace.swift','Kelvin/Mac/KelvinMacApp.swift','Kelvin/App/KelvinWorkspaceMobile.swift'):
            ref,=re.findall(r'([A-F0-9]{24}) = \{ isa = PBXFileReference;[^\n]+path = "'+re.escape(path)+r'";',P)
            ids=re.findall(r'([A-F0-9]{24}) = \{ isa = PBXBuildFile; fileRef = '+ref+r';',P)
            phases=re.findall(r'isa = PBXSourcesBuildPhase; .*?files = \(([^)]+)\);',P)
            counts=[sum(phase.count(i) for i in ids) for phase in phases]
            self.assertEqual(counts, [1,0,1,0] if 'Shared/' in path else [0,0,1,0] if '/Mac/' in path else [1,0,0,0])
        build=ET.parse(ROOT/'Kelvin.xcodeproj/xcshareddata/xcschemes/KelvinMac.xcscheme').find('.//BuildableReference')
        self.assertEqual(build.attrib['BlueprintName'],'KelvinMac')
        self.assertEqual(build.attrib['BuildableName'],'KelvinMac.app')
        self.assertNotIn('import UIKit',SHARED)
        self.assertNotIn('import UIKit',MAC)
    def test_real_connection_and_scope(self):
        for key in ('SecItemCopyMatching','SecItemUpdate','SecItemAdd','SecItemDelete','MacPending','device/activate','device/heartbeat','device/claim','device/complete','device/submit','device/disconnect'):
            self.assertIn(key,MAC)
        self.assertIn('pending.deviceId == device.id',MAC)
        self.assertIn('credential = secret',MAC)
        self.assertIn('WorkspaceHeartbeat(running: running,protocolVersion:engineReady ? 2 : 1,operatorVersion:KelvinRustBridge.operatorInstalled ? 1 : 0)',MAC)
        self.assertIn('while !Task.isCancelled',MAC)
        self.assertIn('MenuBarExtra',MAC)
        self.assertIn('private(set) var running = false',MAC)
        for key in ('/bin/sh','NSAppleScript','launchctl','print(','UserDefaults'):
            self.assertNotIn(key,MAC)
        for key in ('URLSessionConfiguration.ephemeral','completionHandler(nil)','https://api.kelvin.ac/v1/workspace/','http.url?.host == Self.base.host'):
            self.assertIn(key,SHARED)
        for key in ('state.vaultAuthorized','state.vaultAuthorizationEpoch == epoch','operationTask?.cancel()','phase == .active','draft.revision.uuidString','generation == revision'):
            self.assertIn(key,MOBILE)
        self.assertIn('KelvinWorkspaceMobile(state: state', (ROOT/'Kelvin/App/KelvinActivity.swift').read_text())
    def test_safe_defaults(self):
        self.assertIn("env.KELVIN_WORKSPACE_V1!=='enabled'",BACK)
        self.assertIn("kind==='diagnostic'||mode!=='held'",BACK)
        self.assertIn("kind='diagnostic' AND (state='queued'",BACK)
        self.assertIn("AND worker_running=1",BACK)
        self.assertIn("state IN ('active','pending') AND expires<=?",BACK)
        self.assertIn("state='completed',result='connectivity_verified'",BACK)
        self.assertNotIn('OpenClaw',MAC)
        self.assertIn('p.executableURL=binary',MAC)
        self.assertIn('"remote-task"',MAC)
        self.assertIn('0..<2',MAC)
        self.assertEqual(len(re.findall(r'\("[A-Za-z]+", 0x[0-9A-F]+\)', MAC)),12)
if __name__=='__main__':unittest.main()
