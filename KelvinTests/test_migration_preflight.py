"""Fixture-only preflight tests; intentionally no legacy config, Mac, or network required."""
import importlib.util
import json
import pathlib
import plistlib
import tempfile
import unittest
from unittest.mock import patch
R = pathlib.Path(__file__).resolve().parents[1]
S = importlib.util.spec_from_file_location("preflight", R / "Kelvin/EngineRust/scripts/migration-preflight.py")
P = importlib.util.module_from_spec(S)
S.loader.exec_module(P)

class PreflightTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = pathlib.Path(self.tmp.name)
        self.legacy = self.home / ".openclaw"
        self.legacy.mkdir()
    def write(self, path, data):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data))
    def test_allowlisted_inventory_does_not_export_values(self):
        secret = "SENSITIVE_FIXTURE_DO_NOT_EXPORT"
        self.write(self.legacy / "openclaw.json", {
            "agents": {"list": [{"id": "kelvin", "systemPrompt": secret}, {"id": "invalid id"}]},
            "plugins": {"entries": {"codex": {"apiKey": secret}}},
            "channels": {"telegram": {"token": secret}},
            "browser": {"profiles": {"imported": {"cookie": secret}}},
            "models": {"providers": {"openai": {"apiKey": secret}}},
            "mcpServers": {"chatplace": {"command": secret}},
            "bindings": [{"peer": secret}],
        })
        r = P.configured_inventory(self.legacy)
        self.assertEqual(r["agents"], ["kelvin"])
        self.assertEqual(r["mcp_server_names"], ["chatplace"])
        self.assertEqual(r["binding_count"], 1)
        self.assertNotIn(secret, json.dumps(r))
    def test_unparseable_and_symlink_config(self):
        f = self.legacy / "openclaw.json"
        f.write_text("{bad}")
        self.assertEqual(P.configured_inventory(self.legacy)["state"], "unreadable_or_unsupported")
        f.unlink()
        target = self.home / "secret.json"
        target.write_text('{"agents":{"list":[{"id":"private"}]}}')
        f.symlink_to(target)
        self.assertEqual(P.configured_inventory(self.legacy)["state"], "unreadable_or_unsupported")
    def test_inventory_never_reads_skill_or_memory(self):
        work = self.legacy / "workspace"
        skill = work / "skills/build-and-launch-ios/SKILL.md"
        skill.parent.mkdir(parents=True)
        skill.write_text("SECRET")
        (work / "MEMORY.md").write_text("SECRET")
        result = P.workspace_inventory(self.legacy)
        self.assertEqual(result["workspace"]["skills"], ["build-and-launch-ios"])
        self.assertTrue(result["workspace"]["components"]["memory"])
        self.assertNotIn("SECRET", json.dumps(result))
    def test_service_only_exports_label_and_safe_state(self):
        pl = self.home / "Library/LaunchAgents/test.plist"
        pl.parent.mkdir(parents=True)
        pl.write_bytes(plistlib.dumps({"Label":"ai.kelvin.connect", "ProgramArguments":["secret"], "EnvironmentVariables":{"KEY":"secret"}}))
        self.assertEqual(P.launch_label(pl), "ai.kelvin.connect")
        class Result:
            returncode = 0
            stdout = b"state = running\nSECRET=anything"
        with patch.object(P.subprocess, "run", return_value=Result()):
            result = P.service_inventory(self.home, True)
        self.assertEqual(result["ai.kelvin.connect"]["domains"]["gui"], "running")
        self.assertNotIn("SECRET", json.dumps(result))
    def test_report_never_approves_cutover(self):
        r = P.build_report(self.home, False)
        self.assertFalse(r["cutover_ready"])
        self.assertFalse(r["legacy_removal_allowed"])
        self.assertFalse(r["live_functional_parity_verified"])
        self.assertTrue(all(x == "requires_acceptance" for x in r["capabilities"].values()))
    def test_legacy_symlink_not_followed(self):
        self.legacy.rmdir()
        external = self.home / "external"
        external.mkdir()
        self.write(external / "openclaw.json", {"agents":{"list":[{"id":"secret"}]}})
        self.legacy.symlink_to(external, target_is_directory=True)
        self.assertEqual(P.configured_inventory(self.legacy), {"state":"symlink_requires_local_review"})
        self.assertEqual(P.workspace_inventory(self.legacy), {})
if __name__ == "__main__":
    unittest.main()
