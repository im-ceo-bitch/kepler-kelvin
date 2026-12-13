"""Static integration regressions for the Kelvin ID root. Actual UI requires iOS."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT/'Kelvin/App/KelvinRoot.swift').read_text()
CARD = SOURCE.split('struct KelvinIDWalletCard: View {',1)[1].split('struct KelvinSimpleSettings: View {',1)[0]
SETTINGS = SOURCE.split('struct KelvinSimpleSettings: View {',1)[1].split('// The overview is a projection',1)[0]

class WalletRootTests(unittest.TestCase):
    def test_card_footer_and_privacy(self):
        self.assertIn('Text(verbatim: "Kelvin Passwords Wallet")',CARD)
        self.assertIn('RoundedRectangle(cornerRadius: 28',CARD)
        self.assertIn('.privacySensitive()',CARD)
        self.assertNotIn('reveal',CARD)
        self.assertNotIn('protectedValues',CARD)
    def test_primary_order(self):
        primary=SETTINGS.split('private var primarySettings',1)[1].split('private var preferencesSettings',1)[0]
        self.assertLess(primary.index('link("iCloud"'),primary.index('link("Kelvin Pass"'))
        self.assertLess(primary.index('link("Kelvin Pass"'),primary.index('link("Devices"'))
    def test_wallet_actions_are_wired(self):
        action=SETTINGS.split('private func walletCapsule',1)[1].split('private var primarySettings',1)[0]
        self.assertIn('Button { walletMode = mode }',action)
        self.assertNotIn('.disabled(true)',action)
        self.assertIn('KelvinWalletTransferPage(state: state, mode: mode',SETTINGS)
        transfer=SOURCE.split('struct KelvinWalletTransferPage: View {',1)[1].split('struct KelvinPrivateFileSyncPage:',1)[0]
        for value in ('state.exportWallet(password:', 'state.importWallet(data:', '.fileExporter(', '.fileImporter(', 'SecureField("Archive password"'):
            self.assertIn(value,transfer)
    def test_existing_routes_preserved(self):
        for route in ('KelvinAccountSessionsPage(token: state.session.token)', 'KelvinVaultCloudSettings(state: state)', 'KelvinMemoryPage(state: state', 'state.manageAccount(identity: identity, delete: true)', 'KelvinLegalPage(document: .privacy)', 'KelvinLegalPage(document: .terms)'):
            self.assertIn(route,SETTINGS)
        self.assertIn('state.session.isLocal ? nil : state.session.token',SETTINGS)
    def test_devices_and_sync(self):
        devices=SOURCE.split('struct KelvinAccountSessionsPage: View {',1)[1].split('private enum KelvinWalletMode',1)[0]
        self.assertIn('Text("This device")',devices)
        self.assertIn('Text("Active sessions")',devices)
        self.assertIn('sessions/revoke-others',devices)
        self.assertIn('sessions/revoke',devices)
        self.assertIn('rows.filter { !$0.current }',devices)
        self.assertIn('KelvinPrivateFileSyncPage(state: state)',SETTINGS)
        self.assertIn('state.syncPrivateFiles(interactive: true)',SOURCE)
    def test_root_tab(self):
        self.assertIn('.navigationTitle("Kelvin ID")',SOURCE)
        self.assertIn('.tabItem { Label("Kelvin ID"',SOURCE)
if __name__ == '__main__': unittest.main()
