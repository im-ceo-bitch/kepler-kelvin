"""Regression guards for combining Private Intelligence with localization 01–04."""
from kelvin_state_source import state_source, feature
from pathlib import Path
import unittest
APP = Path(__file__).resolve().parents[1] / 'Kelvin/App'

def source(name):
    return (APP / name).read_text()

class LocalizationMerge(unittest.TestCase):
    def test_session_revocation_and_fresh_deletion(self):
        text = source('KelvinIdentity.swift')
        revoke = text.split('private func revoke(',1)[1].split('private func finishSession',1)[0]
        self.assertIn('post("logout"', revoke)
        self.assertNotIn('account/delete', revoke)
        deletion = text.split('func deleteCloudAccount()',1)[1].split('func expired()',1)[0]
        for value in ('freshSession(for: current)', 'fresh.session.account.id == current.account.id', 'token: fresh.session.token', 'pendingDeletionKey', 'completePendingDeletion()', 'KelvinLanguage.text("Authorize Kelvin Vault management")'):
            self.assertIn(value, deletion)

    def test_local_vault_path_not_replaced_by_legacy_path(self):
        text = source('KelvinDirectSIWC.swift').split('private func saveProtected(',1)[1].split('private func send(',1)[0]
        self.assertIn('let model = verified',text)
        self.assertIn('classifyProtectedDescriptionOnline',text)
        self.assertNotIn('model: nil',text)
        edit = state_source().split('func editVaultMetadata(',1)[1].split('func classifyVaultCard(',1)[0]
        self.assertIn('vault.updateMetadata',edit)
        self.assertIn('scheduleVaultSync()',edit)
        self.assertNotIn('persistVaultExchange',edit)

    def test_spyder_secret_handling_and_rtl(self):
        text = source('KelvinSpyderIdentity.swift')
        self.assertIn('if !savedPhrase { Text(verbatim: phrase).environment(\\.layoutDirection, .leftToRight)',text)
        for value in ('clearSensitiveInput()', 'if scenePhase == .background { clearSensitiveInput() }', 'SpyderKelvinError.awaitingFinality', 'KelvinSpyderConfiguration.forgetLocalDevice()', 'KelvinLanguage.format("Verified %@ / %@. Continue to synchronize."'):
            self.assertIn(value,text)

if __name__ == '__main__': unittest.main()
