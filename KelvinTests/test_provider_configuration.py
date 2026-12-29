"""Distribution guards and privacy boundaries. No signing or account access."""
import ast
from pathlib import Path
import plistlib
import re
import textwrap
import unittest

ROOT = Path(__file__).resolve().parents[1]
EXT = ROOT / "Kelvin/AutoFill"


class ProviderConfiguration(unittest.TestCase):
    def test_signed_entitlement_policy(self):
        expected = plistlib.loads((EXT / "Provider.entitlements").read_bytes())
        for cpu in ("intel", "apple-silicon", "mac-intel"):
            text = (ROOT / f".github/workflows/testflight-{cpu}.yml").read_text()
            self.assertIn(">= (26,2)", text)
            self.assertIn("Missing AutoFill capability", text)
            self.assertIn("Missing Kelvin registration capability", text)
            marker = "if signed.get('com.apple.developer.applesignin'): sys.exit('Unexpected Sign in with Apple entitlement for AutoFill')"
            start = text.index(marker)
            script = textwrap.dedent(text[text.rfind("\n", 0, start) + 1:text.index("\n          PY", start)])
            # Inspect only the two allow-list predicates, never run shell, signing or deploy steps.
            predicates = [node.test for node in ast.parse(script).body if isinstance(node, ast.If)]
            self.assertEqual(len(predicates), 2)
            def refused(settings):
                def evaluate(p):
                    if isinstance(p, ast.BoolOp) and isinstance(p.op, ast.Or):
                        return any(evaluate(child) for child in p.values)
                    if isinstance(p, ast.Compare):
                        self.assertEqual(len(p.ops), 1)
                        self.assertIsInstance(p.ops[0], ast.NotEq)
                        return evaluate(p.left) != ast.literal_eval(p.comparators[0])
                    self.assertIsInstance(p, ast.Call)
                    self.assertEqual(ast.unparse(p.func), "signed.get")
                    self.assertEqual(len(p.args), 1)
                    return settings.get(ast.literal_eval(p.args[0]))
                return any(evaluate(p) for p in predicates)
            self.assertFalse(refused(expected))
            for change in [
                {"com.apple.developer.icloud-services": []},
                {"com.apple.developer.icloud-services": ["*"]},
                {"com.apple.developer.icloud-container-identifiers": ["iCloud.example.invalid"]},
                {"com.apple.developer.icloud-container-identifiers": ["iCloud.com.kelvin.ac", "iCloud.example.invalid"]},
                {"com.apple.developer.applesignin": ["Default"]},
            ]:
                self.assertTrue(refused({**expected, **change}))

    def test_no_archive_or_password_in_backup_transport(self):
        source = (EXT / "PasskeyBackup.swift").read_text()
        model = source.split("struct KelvinKeyEnvelope:", 1)[1].split("    init(", 1)[0]
        self.assertEqual(re.findall(r"private let (\w+):", model),
                         ["id", "user", "rp", "signingKey", "credentialID", "handle"])
        self.assertEqual(re.findall(r'record\["(.*?)"\] =', source), ["sealed"])
        self.assertIn("row.password == nil", source)
        self.assertEqual(source.count("JSONEncoder().encode("), 1)
        self.assertIn("AES.GCM.seal(JSONEncoder().encode(self)", source)
        self.assertIn("kSecAttrSynchronizable as String: true", source)
        self.assertIn("guard row.backupOwner == owner", source.split("static func delete(",1)[1])
        order = ["privateCloudDatabase.save(record)", "try await verify(row", "return proof"]
        self.assertEqual([source.index(x) for x in order], sorted(source.index(x) for x in order))
        self.assertIn("try KelvinPasskeyBackup.destroyKeys", (EXT / "DeviceLogins.swift").read_text())
        provider = (EXT / "Provider.swift").read_text()
        save = provider.split("override func prepareInterface(for savePasswordRequest:", 1)[1]
        self.assertNotIn("KelvinPasskeyBackup", save)
        self.assertIn("try await DeviceLogins.commit", save)
        self.assertLess(save.index("try await DeviceLogins.commit"), save.index("completeSavePasswordRequest"))
        for name in ("PassSIWC.swift", "PassSIWCContract.swift", "KelvinStateIntelligence.swift",
                     "SpyderPassChatGPTClient.swift", "KelvinQuickRuntime.swift", "KelvinStateTransfer.swift"):
            source = (ROOT / "Kelvin/App" / name).read_text()
            for forbidden in ("LoginArchive", "DeviceLogin.", "DeviceLogins.", "KelvinPasskeyBackup"):
                self.assertNotIn(forbidden, source, name)

    def test_import_and_lease_lifecycle(self):
        identity = (ROOT / "Kelvin/App/KelvinIdentity.swift").read_text()
        self.assertIn("guard loginTicket == nil", identity)
        self.assertIn("if old != nil && old != new { loginTicket = nil }", identity)
        self.assertIn("loginTicket = nil", identity.split("protectedDataWillBecomeUnavailableNotification", 1)[1])
        store = (EXT / "DeviceLogins.swift").read_text()
        self.assertIn("try owner(lease) == scope", store)
        self.assertIn("request == publication", store)
        self.assertIn(".userPresence", store)
        self.assertIn("values.isExcludedFromBackup = true", store)
        self.assertIn("kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly", store)


if __name__ == "__main__":
    unittest.main()
