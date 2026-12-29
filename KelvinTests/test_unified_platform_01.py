"""Structural guards. The separate Swift drivers and iOS smoke test exercise behavior."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin/App'
SHELL = (APP / 'KelvinRoot.swift').read_text()
VIEW = (APP / 'KelvinActivity.swift').read_text()
STATE = (APP / 'KelvinState.swift').read_text()
DESIGN = (APP / 'KelvinDesign.swift').read_text()
CHAT = (APP / 'KelvinDirectSIWC.swift').read_text()
LEDGER = (APP / 'KelvinOperationLedger.swift').read_text()
STORE = (ROOT / 'Kelvin/Sources/KelvinEngine/Store.swift').read_text().split('struct KelvinTaskDraft:', 1)[1]


class UnifiedPlatform(unittest.TestCase):
    def test_tab_order_and_drawer(self):
        tabs = SHELL.split('TabView(selection: selectedTab)',1)[1].split('}',1)[0]
        self.assertEqual(tabs.split('{',1)[1].split(), ['chatTab','vaultTab','identityTab'])
        self.assertEqual(re.findall(r'\.tabItem \{ Label\("([^"]+)"', SHELL), ['Kelvin Pass','Vault','Kelvin ID'])
        self.assertIn('Button(action: onAccount)', SHELL)
        self.assertIn('kelvin.sidebar.id', SHELL)
        for key in ['Kelvin Pass','Activity','Vault']:
            self.assertIn(f'OverlaySidebarRow("{key}"',SHELL)
        self.assertIn('page != .chat || !passNavigationBlocked', SHELL)
        self.assertIn('newTaskDraft: beginDraft', SHELL)
        self.assertIn('self.newTaskDraft = newTaskDraft', CHAT)
        self.assertIn('link("Wallet", "wallet.pass", route: .transfer)', SHELL)
        self.assertIn('KelvinChatHeader(title: "Kelvin"', CHAT)

    def test_target_isolation(self):
        p = (ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
        ref, = re.findall(r'([A-F0-9]{24}) = \{ isa = PBXFileReference; [^\n]+path = "Kelvin/App/KelvinActivity.swift";', p)
        build, = re.findall(r'([A-F0-9]{24}) = \{ isa = PBXBuildFile; fileRef = '+ref+r';', p)
        phases = re.findall(r'isa = PBXSourcesBuildPhase; .*?files = \(([^)]+)\);',p)
        self.assertEqual([f.count(build) for f in phases], [1,0,0,0])

    def test_activity_reads_real_operations_and_does_not_execute_drafts(self):
        for token in ['state.runningLocalOperations','state.queuedLocalOperations','state.kelvinTransferHistory',
                      'state.localHistory','store.activityDrafts(', 'store.saveActivityDraft(', 'store.deleteActivityDraft(']:
            self.assertIn(token,VIEW)
        for token in ['URLSession','UIPasteboard','UserDefaults','PassSIWCAccount','ChatContext','CloudKit','state.send(','print(']:
            self.assertNotIn(token,VIEW)
        self.assertIn('case nil: return ("Ended", "stop.circle", .secondary)', VIEW)
        self.assertIn('outcome: nil', LEDGER)
        self.assertIn('next.endSync(flight, outcome: outcome)', STATE)
        self.assertIn('history.count > 50', LEDGER)

    def test_scope_and_access_gates(self):
        for token in ('state.vaultAuthorized','state.vaultAuthorizationEpoch == scope.epoch',
                      'state.workspace == scope.workspace','state.store === store','phase == .active',
                      'try state.requireInteractiveSession()', '.privacySensitive()', 'state.authorizeVaultAccess()'):
            self.assertIn(token, VIEW)
        self.assertIn('phase == .background { closeActivity(); resetVaultSearch()', SHELL)
        close = SHELL.split('private func closeActivity()',1)[1].split('}',1)[0]
        for token in ['draftRoute = nil', 'activityPresented = false', 'activityPending = false']:
            self.assertIn(token, close)
        self.assertIn('onChange(of: state.vaultAuthorizationEpoch)',SHELL)
        self.assertIn('operationLedger.resetActivityScope()',STATE)
        self.assertNotIn('let text:', VIEW.split('struct KelvinActivityDraftRoute:',1)[1].split('private struct KelvinActivityScope:',1)[0])

    def test_local_draft_file_constraints(self):
        self.assertIn('try check(workspace)', STORE)
        self.assertIn('box.workspace == workspace', STORE)
        self.assertIn('try checkpointCipher.seal(plaintext)', STORE)
        self.assertIn('sealed.write(to: url, options: [.atomic, .completeFileProtection])', STORE)
        self.assertIn('values.isExcludedFromBackup = true', STORE)
        self.assertIn('expectedRevision == drafts[index].revision', STORE)
        self.assertIn('drafts[index].revision == expectedRevision', STORE)
        self.assertIn('text.count <= 2000', STORE)
        self.assertIn('drafts.count < 100', STORE)
        for token in ('UserDefaults','URLSession','saveCloudCheckpoint','plaintext.write','print('):
            self.assertNotIn(token, STORE)
        self.assertNotIn('KelvinTaskDraft',(ROOT/'Kelvin/Core/Domain.swift').read_text())

    def test_color_history_and_contrast(self):
        def lum(rgb):
            channels = [((rgb >> shift) & 255) / 255 for shift in (16,8,0)]
            values = [v / 12.92 if v <= .04045 else ((v + .055)/1.055) ** 2.4 for v in channels]
            return sum(a*b for a,b in zip(values,[.2126,.7152,.0722]))
        def ratio(a,b):
            a,b = sorted([lum(a),lum(b)])
            return (b+.05)/(a+.05)
        palette = {n: [int(i,16) for i in (f,l,d)] for n,f,l,d in re.findall(
            r'\("([A-Za-z]+)",\s+0x([0-9A-F]+), 0x([0-9A-F]+), 0x([0-9A-F]+)\)', DESIGN)}
        self.assertEqual(set(palette),set('Amethyst Black Blue Cyan Green Lime Yellow Orange Pink Magenta Purple Red'.split()))
        self.assertEqual(palette['Amethyst'][0],0x7948C5)
        self.assertNotIn('accent == "Magenta"',SHELL)
        self.assertIn('KelvinDesign.accentFill(option.0)',SHELL)
        for name,(fill,light,dark) in palette.items():
            for base,ink in [(0xffffff,light),(0xf5f5f7,light),(0x101010,dark),(0x232323,dark)]:
                self.assertGreaterEqual(ratio(base,ink),4.5,name)
            self.assertGreaterEqual(ratio(fill,0 if lum(fill)>.179 else 0xffffff),4.5,name)

    def test_every_panel_and_status_localized(self):
        table = (APP/'en.lproj/Localizable.strings').read_text()
        dynamic = re.findall(r'return \("([^"]+)",',VIEW)
        dynamic += ['Drafts','Live','History','New draft','Edit draft','Amethyst','Couldn’t save draft',
                    'Couldn’t delete draft','Draft changed. Reopen it to continue.','Draft limit reached']
        for key in dynamic:
            self.assertIn('"'+key+'" = ',table)


if __name__ == '__main__':
    unittest.main()
