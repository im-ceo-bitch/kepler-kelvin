"""Source regression checks; these do not substitute for native device tests."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin/App'
ENGINE = ROOT / 'Kelvin/Sources/KelvinEngine'

class VaultEntryStability(unittest.TestCase):
    def test_first_mount_only_during_active_selection(self):
        src = (APP / 'KelvinRoot.swift').read_text()
        self.assertIn('if vaultMountReady', src)
        self.assertIn('guard page == .vault, !vaultMountReady else { return }', src)
        self.assertIn('guard !Task.isCancelled, page == .vault else { return }', src)
        self.assertIn('rootActive: page == .vault', src)
        self.assertNotIn('.toolbar(vaultSearchPresented ? .hidden', src)
    def test_one_automatic_load_and_bounded_view_graph(self):
        src = (APP / 'KelvinVaultItems.swift').read_text()
        self.assertIn('private var vaultList: AnyView', src)
        self.assertIn('private var vaultPresentation: AnyView', src)
        self.assertIn('private var managementPresentation: AnyView', src)
        self.assertEqual(src.count('.task(id: browseLoadKey)'), 1)
        unlock = src.split('private func unlock(preferred:', 1)[1].split('private func reload(', 1)[0]
        success = unlock.split('authorizedEpoch = state.vaultAuthorizationEpoch', 1)[1].split('} catch {', 1)[0]
        self.assertNotIn('await reload()', success)
        self.assertIn('if !rootDashboard && !search.isEmpty', src)
    def test_preview_only_explicit_media_category_and_bounded(self):
        src = (APP / 'KelvinVaultItems.swift').read_text()
        self.assertEqual(src.count('thumbnailRequested: documentFilter && (fileType == .photos || fileType == .videos)'), 2)
        preview = (APP / 'KelvinFilePreview.swift').read_text()
        self.assertIn('thumbnailMaximumBytes = 8 * 1024 * 1024', preview)
        self.assertIn('document.byteCount <= Self.thumbnailMaximumBytes', preview)
        self.assertIn('maximumBytes: Self.thumbnailMaximumBytes', preview)
        store = (ENGINE / 'AppleVault.swift').read_text()
        self.assertIn('size <= maximumBytes * 2', store)
        self.assertIn('document.bytes.count <= maximumBytes', store)
        self.assertIn('size <= 128 * 1024', store)
    def test_snapshot_rejects_duplicate_identities_before_publish(self):
        src = (APP / 'KelvinStateVault.swift').read_text()
        self.assertIn('Set(items.map(\\.id)).count == items.count', src)
        self.assertIn('Set($0.fields.map(\\.id)).count == $0.fields.count', src)
        self.assertIn('Set(documents.map(\\.id)).count == documents.count', src)
        self.assertLess(src.index('Set(documents.map(\\.id))'), src.index('self.vaultBrowseSnapshot = result'))

if __name__ == '__main__':
    unittest.main()
