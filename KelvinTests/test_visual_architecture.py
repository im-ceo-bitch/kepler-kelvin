"""Block 02 source contracts. The separate smoke runner checks actual views on iOS."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin' / 'App'
def read(name):
    return (APP / ('Kelvin' + name + '.swift')).read_text()
def part(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i + len(start))]

HOST = read('Root')
SMOKE = (ROOT/'KelvinTests/KelvinNavigationSmoke.swift').read_text()


class VisualArchitecture(unittest.TestCase):
    def test_activity_waits_for_drawer_and_preserves_origin(self):
        request = part(HOST, 'private func requestActivity()', 'private func drawerClosed()')
        self.assertLess(request.index('activityPending = true'), request.index('menu = false'))
        self.assertNotIn('activityPresented = true', request)
        transition = part(HOST, 'private func drawerClosed()', 'private func closeActivity()')
        for check in ('activityPending', 'scenePhase == .active', 'incomingDocument == nil', '!state.sessionExpired'):
            self.assertLess(transition.index(check), transition.index('activityPresented = true'))
        self.assertNotIn('page =', request + transition)
        self.assertIn('onClosed: drawerClosed', HOST)
        self.assertIn('testActivityPreservesOrigin()', SMOKE)
        self.assertIn('XCTAssertTrue(origin.isSelected', SMOKE)

    def test_modal_handoff_never_consumes_pending_input(self):
        gate = part(HOST, 'private var availableDocument:', 'private func activityDidDismiss()')
        self.assertIn('presentingActivity ? .constant(nil) : $incomingDocument', gate)
        self.assertNotIn('incomingDocument = nil', gate)
        delivery = part(HOST, 'private func receiveQuickAccess()', 'private func openQuickAccess(')
        self.assertLess(delivery.index('!presentingActivity'), delivery.index('quickRouter.consume'))
        self.assertEqual(HOST.count('onDismiss: activityDidDismiss'), 2)
        self.assertIn('activitySheetOnScreen = false', part(HOST, 'private func activityDidDismiss()', '@State private var draftRoute'))
        self.assertNotIn('closeActivity()',part(HOST, '.onChange(of: incomingDocument != nil)', '.onAppear { receiveQuickAccess()'))

    def test_direct_editor_cannot_display_a_previous_draft(self):
        direct = part(read('Activity'), 'struct KelvinNewTaskSheet:', 'private extension KelvinOperationKind')
        for token in ('state.workspace == request.workspace', 'state.vaultAuthorizationEpoch == request.epoch',
                      'state.vaultAuthorized', '!state.sessionExpired', '!state.retired', 'request.existingID == nil',
                      'UIApplication.shared.isProtectedDataAvailable', 'original: nil'):
            self.assertIn(token, direct)
        self.assertNotIn('activityDrafts(', direct)
        self.assertIn('testNewDraftFromPassAndCancel()', SMOKE)

    def test_login_gate_and_unavailable_services(self):
        first = read('Identity')
        entry = part(first,'if lastEntry == nil && !identity.error.isEmpty', 'private var consentSection:')
        self.assertLess(entry.index('consentSection'), entry.index('entryButton(.apple'))
        self.assertIn('Self.supportsSpyderEntry', entry)
        self.assertIn('string(forKey: "kelvin.legacy.importedBy") == nil', entry)
        self.assertIn('if importLocal && !value.isLocal', first)
        mail = part(read('ConnectedMail'),'func startRefreshAll(', 'private func finishOperation(')
        self.assertLess(mail.index('configuredServices.contains(account.provider)'), mail.index('self.verify('))
        self.assertLess(mail.index('guard !ids.isEmpty'), mail.index('busy = true'))

    def test_autofill_search_is_opt_in_and_locked(self):
        vault = read('VaultItems')
        handoff = part(vault, 'private var deviceLoginsButton:', 'private var workspaceHeading:')
        self.assertLess(handoff.index('guard unlocked'), handoff.index('deviceLogins = true'))
        self.assertIn('KelvinLogins(state: state, initialSearch: searchQuery)', vault)
        self.assertIn('if rootDashboard { deviceLoginsButton }', vault)
        self.assertIn('protectedDataDidBecomeAvailableNotification)) { _ in activateVaultView()', vault)
        self.assertNotIn('DeviceLogins.load(', vault)
        login = read('Logins')
        opener = part(login, 'private func open()', 'private func commit(')
        self.assertLess(opener.index('authorizeVaultAccess()'), opener.index('DeviceLogins.unlock('))
        self.assertLess(opener.index('try await active()'), opener.index('DeviceLogins.load('))
        self.assertIn('if key != nil {\n                    credentials', login)
        self.assertIn('testDeviceLoginsStartsLocked()', SMOKE)

    def test_edited_secret_is_ephemeral(self):
        login = read('Logins')
        for field in ('secret','site','user','search'):
            self.assertIn('edited($'+field+')', login)
        self.assertIn('timer = UUID()', part(login,'private func edited(', 'private func manual('))
        self.assertIn('self.timer == timer', login)
        self.assertIn('if p == .background { lock(); dismiss() }', login)
        self.assertIn('if p == .inactive { selected = nil }', login)
        self.assertIn('protectedDataWillBecomeUnavailableNotification', login)
        clean = part(login,'private func resetEditor()', 'private func run(')
        for item in ('secret = ""', 'key = nil', 'archive = LoginArchive()', 'search = ""', 'resetEditor()'):
            self.assertIn(item, clean)
        report = part(login,'var summary = LoginImportReport()', '} else if let report')
        self.assertLess(report.index('try await commit(next)'), report.index('report = summary'))

    def test_exact_duplicate_cannot_be_reported_as_a_new_password(self):
        save = part(read('Logins'), 'private func savePassword()', 'private func resetEditor()')
        self.assertLess(save.index('guard next.insert('), save.index('try await commit(next)'))
        self.assertIn('already saved', save)
        self.assertLess(save.index('try await commit(next)'), save.index('path.removeLast()'))
        self.assertLess(save.index('try await commit(next)'), save.index('try await refresh()'))

    def test_wallet_review_uses_exported_snapshot_and_actual_completion(self):
        export = part(read('StateTransfer'), 'func exportWallet(', '// Preview and commit')
        self.assertEqual(export.count('localVault.cloudSnapshot()'), 1)
        self.assertIn('items: snapshot.items', export)
        self.assertIn('return (sealed, snapshot.items.count)', export)
        self.assertNotIn('DeviceLogins', export)
        review = part(HOST, 'private func reviewSection(', 'private var historySection:')
        self.assertIn('KelvinLocalizedNumber(number: prepared.count)', review)
        self.assertLess(review.index('try state.checkTransfer(prepared.epoch)'), review.index('exporter = true'))
        self.assertNotIn('recordKelvinTransfer', review)
        done = part(HOST, '.fileExporter(isPresented: $exporter, document: review?.file', '.sheet(item: $viewer)')
        self.assertLess(done.index('case .success:'), done.index('state.recordKelvinTransfer(.export)'))
        self.assertNotIn('recordKelvinTransfer', done.split('case .failure',1)[1])
        self.assertIn('Deleting your account also removes AutoFill passwords and passkeys on this iPhone.',HOST)

    def test_devices_avoid_drafts_and_task_requests(self):
        sessions = part(HOST, 'struct KelvinAccountSessionsPage:', 'struct KelvinPassCenterPage:')
        self.assertIn('drafts: []', sessions)
        self.assertIn('devicesOnly: true', sessions)
        self.assertLess(sessions.index('try state.requireInteractiveSession()'), sessions.index('route = WorkstationRoute('))
        self.assertNotIn('activityDrafts(', sessions)
        mobile = read('WorkspaceMobile')
        self.assertIn('if !devicesOnly { taskSections }',mobile)
        self.assertIn('guard !devicesOnly else',mobile)
        refresh = part(mobile, 'private func refresh()', 'private func perform(')
        self.assertIn('api.get("devices")', refresh)
        self.assertNotIn('api.get("tasks")', refresh.split('} else {',1)[0])
        self.assertIn('api.get("tasks")', refresh.split('} else {',1)[1])

    def test_localized_ui_samples_agree_with_shipped_tables(self):
        locales = list(APP.glob('*.lproj/Localizable.strings'))
        self.assertEqual(len(locales), 15)
        login = read('Logins')
        keys = set(re.findall(r'\b(?:t|importCount)\("([^"]+)"',login))
        self.assertGreaterEqual(len(keys), 20)
        for path in locales:
            table = dict(re.findall(r'^"([^"]+)"\s*=\s*"([^"]*)";',path.read_text(),re.M))
            self.assertEqual(keys - set(table), set(), path.parent.name)
            code = path.parent.name.split('.')[0]
            if code in ('ru','de','ar'):
                self.assertIn('"' + table['Vault'] + '", "' + table['Wallet'] + '"', SMOKE)


if __name__ == '__main__':
    unittest.main()
