"""Hermetic checks of the QA and delivery tooling. No browser, account or simulator."""
from pathlib import Path
import hashlib
import json
import shutil
import tempfile
import unittest
import zipfile
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "KelvinTests"))
import run_native_smoke as smoke
import run_visual_comparison as review
import verify_update as integrity


class Release07(unittest.TestCase):
    def test_device_selection_keeps_the_requested_model(self):
        runtimes = [{"version": "27.1", "supportedDeviceTypes": ["new"]},
                    {"version": "26.2", "supportedDeviceTypes": [{"identifier": "older"}]}]
        devices = [{"name": "iPhone 11", "identifier": "older"}, {"name": "iPhone 17", "identifier": "new"}]
        self.assertEqual(smoke.compatible_pair(runtimes, devices, ["iPhone 11"]), (runtimes[1], devices[0]))
        self.assertEqual(smoke.compatible_pair(runtimes, devices, ["iPhone 17"]), (runtimes[0], devices[1]))
        with self.assertRaises(SystemExit):
            smoke.compatible_pair(runtimes, devices, ["iPhone 13 mini"])

    def test_comparison_preserves_release_lifecycle(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)
            smoke.prepare(path, ROOT)
            source = "Kelvin/App/KelvinStateLifecycle.swift"
            self.assertEqual((path / source).read_bytes(), (ROOT / source).read_bytes())
            test = (path / "KelvinTests/KelvinNavigationSmoke.swift").read_text()
            self.assertEqual(test.count("func test"), 1)
            self.assertNotIn("-KelvinUITestHistory", test)
            for name in review.NAMES:
                self.assertEqual(test.count('capture("' + name + '"'), 1)

    def test_capture_extraction_only_accepts_complete_named_sets(self):
        # Format and routing only. An existing icon is a file fixture, not a UI screenshot.
        fixture = ROOT / "Kelvin/App/DocumentIcons/KelvinPassIcon320.png"
        with tempfile.TemporaryDirectory() as folder:
            folder = Path(folder)
            files = folder / "attachments"
            result = folder / "selected"
            files.mkdir()
            result.mkdir()
            entries = []
            for i, key in enumerate(review.NAMES):
                filename = str(i) + ".png"
                shutil.copyfile(fixture, files / filename)
                entries.append({"exportedFileName": filename,
                                "suggestedHumanReadableName": "KelvinReview_" + key + "_0_1234.png"})
            entries.append({"exportedFileName": "unexpected", "suggestedHumanReadableName": "unrelated"})
            def write(rows):
                (files / "manifest.json").write_text(json.dumps([{"attachments": rows}]))
            write(entries)
            self.assertEqual(set(review.collect(files, result)), set(review.NAMES))
            self.assertEqual(len(list(result.glob("*.png"))), 6)
            for bad in [entries[1:], entries + entries[:1], [dict(entries[0], exportedFileName="../x")] + entries[1:]]:
                write(bad)
                with self.assertRaises(ValueError):
                    review.collect(files, result)
            review.page(folder, "device <demo>", [("light", "light", "large")])
            html = (folder / "index.html").read_text()
            self.assertIn("device &lt;demo&gt;", html)
            self.assertEqual(html.count("<img "), 12)
            self.assertNotIn("<script", html)

    def test_untrusted_baseline_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("ABC/Kelvin/../bad", "Kelvin/changed.swift"):
                with zipfile.ZipFile(root / "base.zip", "w") as archive:
                    archive.writestr(name, "unexpected")
                with self.assertRaises(ValueError):
                    review.unpack(root / "base.zip", root / "tmp")

    def test_no_secret_access_before_source_checks_and_same_ios_signing(self):
        files = {path: (ROOT / path).read_text() for path in integrity.WORKFLOWS}
        for path, text in files.items():
            self.assertIn("workflow_dispatch:", text)
            self.assertNotIn("\n  push:", text)
            sign = text.index("Check release secrets")
            self.assertLess(text.index("Verify Kelvin iOS integration before signing"), sign)
            self.assertLess(text.index("-typecheck Kelvin/AutoFill/*.swift"), sign)
            self.assertIn("Missing AutoFill capability", text)
        ios = files[".github/workflows/testflight-intel.yml"]
        dual = files[".github/workflows/testflight-mac-intel.yml"]
        self.assertEqual(ios[ ios.index("    runs-on:"): ].strip(),
                         dual[dual.index("    runs-on:"):dual.index("\n  deploy-macos:")].strip())

    def test_installation_verifier_distinguishes_missing_workflows_and_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            path = root / "Kelvin/App.swift"
            path.parent.mkdir()
            path.write_bytes(b"test")
            sha = hashlib.sha256(b"test").hexdigest()
            data = {"overlay": {"Kelvin/App.swift": sha}, "workflows": {name: sha for name in integrity.WORKFLOWS}}
            self.assertFalse(integrity.compare(root, data, True))
            self.assertEqual(len(integrity.compare(root, data)), 3)
            for name in integrity.WORKFLOWS:
                file = root / name
                file.parent.mkdir(exist_ok=True, parents=True)
                file.write_bytes(b"test")
            self.assertFalse(integrity.compare(root, data))
            path.write_bytes(b"different")
            self.assertEqual(len(integrity.compare(root, data)), 1)
            data["overlay"] = {"Kelvin/../unexpected": sha}
            with self.assertRaises(ValueError):
                integrity.compare(root, data)


if __name__ == "__main__":
    unittest.main()
