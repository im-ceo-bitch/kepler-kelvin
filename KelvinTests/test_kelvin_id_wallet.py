"""Static integration regressions for the Kelvin ID root. Actual UI requires iOS."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT/'Kelvin/App/KelvinRoot.swift').read_text()
SETTINGS = SOURCE.split('struct KelvinSimpleSettings: View {',1)[1].split('// The overview is a projection',1)[0]

class WalletRootTests(unittest.TestCase):
    def test_single_profile_and_privacy(self):
        profile = SETTINGS.split('private var profileLink:', 1)[1].split('var body:', 1)[0]
        self.assertIn('NavigationLink(value: KelvinIDRoute.profile)', profile)
        self.assertIn('.privacySensitive()', profile)
        self.assertIn('Text(verbatim: email)', profile)
        for token in ('protectedValues', 'revealVaultItem', 'account.id', 'minimumScaleFactor'):
            self.assertNotIn(token, profile)

    def test_primary_order(self):
        body = SETTINGS.split('var body: some View {',1)[1].split('private func destination',1)[0]
        ordered=['profileLink','link("Wallet"', 'Section("Kelvin Intelligence")','link("ChatGPT"',
                 'link("Connected Mail"', 'link("Memory"', 'link("Contexts"', 'link("Privacy"',
                 'link("Devices"', 'link("iCloud"', 'link("Appearance"', 'link("More settings"']
        self.assertEqual(sorted(body.index(x) for x in ordered),[body.index(x) for x in ordered])
        self.assertIn('List {',body)
        self.assertNotIn('link("Kelvin Technologies"',body)
        self.assertNotIn('walletCapsule', SETTINGS)
        self.assertEqual(body.count('profileLink'),1)

    def test_wallet_actions_are_wired(self):
        self.assertIn('link("Wallet", "wallet.pass", route: .transfer)', SETTINGS)
        center=SOURCE.split('struct KelvinPassCenterPage: View {',1)[1].split('struct KelvinTransferHistoryPage:',1)[0]
        self.assertIn('.kelvinSettingsPage("Wallet")',center)
        for mode in ('.export', '.importFile'):
            self.assertIn('KelvinWalletTransferPage(state: state, mode: '+mode+')',center)
        self.assertIn('Only Vault cards are exported.', center)
        transfer=SOURCE.split('struct KelvinWalletTransferPage: View {',1)[1].split('struct KelvinPrivateFileSyncPage:',1)[0]
        for value in ('state.exportWallet(password:', 'state.importWallet(data:', '.fileExporter(', '.fileImporter(', 'SecureField("Archive password"'):
            self.assertIn(value,transfer)
        self.assertIn('.navigationBarBackButtonHidden(working)',transfer)
        self.assertIn('.interactiveDismissDisabled(working)',transfer)
    def test_dynamic_type_rows(self):
        design = (ROOT/'Kelvin/App/KelvinDesign.swift').read_text()
        row = design.split('struct KelvinSettingsRow:',1)[1].split('struct KelvinSettingsGroup',1)[0]
        for token in ('dynamicTypeSize.isAccessibilitySize', 'ViewThatFits(in: .horizontal)', 'stacked(value)', 'lineLimit(nil)'):
            self.assertIn(token,row)
        self.assertNotIn('minimumScaleFactor', row)
    def test_connected_mail_visible_in_root(self):
        self.assertIn('link("Connected Mail", "envelope", route: .mail)', SETTINGS)
        self.assertEqual(SETTINGS.count('KelvinConnectedMailPage(state: state)'),1)
        self.assertIn('kelvin.connectedMail.entry',SETTINGS)
    def test_no_root_material_covering_native_controls(self):
        self.assertNotIn('KelvinEdgeBleedOverlay(edge:',SOURCE)
    def test_existing_routes_preserved(self):
        for route in ('KelvinAccountSessionsPage(state: state)', 'KelvinVaultCloudSettings(state: state)', 'KelvinMemoryPage(state: state', 'state.manageAccount(identity: identity, delete: true)', 'KelvinLegalPage(document: .privacy)', 'KelvinLegalPage(document: .terms)'):
            self.assertIn(route,SETTINGS)
        self.assertIn('state.session.isLocal ? nil : state.session.token', SOURCE.split('struct KelvinAccountSessionsPage: View {',1)[1])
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
    def test_dashboard_uses_value_navigation_without_eager_destinations(self):
        dashboard = SETTINGS.split('var body: some View {', 1)[1].split('private func destination(for route:', 1)[0]
        self.assertIn('.navigationDestination(for: KelvinIDRoute.self)', dashboard)
        self.assertNotIn('NavigationLink {', dashboard)
        self.assertNotIn('Destination: View', SETTINGS)
        self.assertIn('private func destination(for route: KelvinIDRoute) -> AnyView', SETTINGS)
        self.assertIn('NavigationLink(value: route)', SETTINGS)
        import re
        root_routes = set(re.findall(r'link\([^\n]+route: \.(\w+)\)', dashboard))
        self.assertEqual(root_routes, {'iCloud','transfer','devices','privacy','appearance','language','more',
                                       'chatGPT','mail','memory','contexts','cloud'})
        secondary = SETTINGS.split('private var moreSettingsPage:',1)[1].split('private var blogPage:',1)[0]
        secondary_routes = set(re.findall(r'link\([^\n]+route: \.(\w+)\)', secondary))
        self.assertEqual(secondary_routes, {'notifications','help','technologies','about','blog','privacyPolicy','terms','legalHistory'})
        resolver = SETTINGS.split('private func destination(for route:',1)[1].split('private var iCloudPage:',1)[0]
        for route in root_routes | secondary_routes | {'profile','connections','encryptedVault','context'}:
            self.assertRegex(resolver, r'case \.' + route + r'\b')
    def test_memory_contexts_cycle_is_value_only(self):
        contexts = SOURCE.split('struct KelvinContextsPage: View {',1)[1].split('struct KelvinNewContextPage:',1)[0]
        memory = SOURCE.split('struct KelvinMemoryPage: View {',1)[1].split('private func reload()',1)[0]
        self.assertIn('NavigationLink(value: KelvinIDRoute.context(context.id))', contexts)
        self.assertEqual(memory.count('NavigationLink(value: KelvinIDRoute.contexts)'), 2)
        self.assertNotIn('NavigationLink { KelvinMemoryPage(', contexts)
        self.assertNotIn('NavigationLink { KelvinContextsPage(', memory)
if __name__ == '__main__': unittest.main()
