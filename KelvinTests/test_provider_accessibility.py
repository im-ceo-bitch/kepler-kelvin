"""Run picker policies with synthetic data and inspect the extension's own resources.
These checks do not exercise iOS, observe VoiceOver speech, or claim visual acceptance.
"""
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
EXT = ROOT / "Kelvin/AutoFill"
PROVIDER = (EXT / "Provider.swift").read_text()
PROJECT = (ROOT / "Kelvin.xcodeproj/project.pbxproj").read_text()
LOCALES = {p.stem for p in (ROOT / "Kelvin/App").glob("*.lproj")}


def strings(path):
    table = {}
    for line in path.read_text().splitlines():
        key, value = line.rstrip(";").split(" = ", 1)
        key = json.loads(key)
        assert key not in table and line.endswith(";")
        table[key] = json.loads(value)
    return table


class ProviderAccessibility(unittest.TestCase):
    def test_all_visible_copy_and_purpose_follow_the_extension_language(self):
        used = set(re.findall(r'\bt\("([^"]+)"\)', PROVIDER))
        self.assertNotIn("preferredLanguages", PROVIDER)
        self.assertIn('Bundle.main.localizedString(forKey: key, value: nil, table: "Provider")', PROVIDER)
        self.assertEqual(len(LOCALES), 15)
        self.assertEqual({p.stem for p in EXT.glob("*.lproj")}, LOCALES)
        fallback = plistlib.loads((EXT / "Info.plist").read_bytes())["NSFaceIDUsageDescription"]
        purposes = set()
        for code in LOCALES:
            with self.subTest(language=code):
                folder = EXT / (code + ".lproj")
                table = strings(folder / "Provider.strings")
                self.assertEqual(used, set(table))
                self.assertTrue(all(value.strip() for value in table.values()))
                self.assertIn("iCloud", table["create"])
                for word in ("iCloud", "iPhone", "Kelvin"):
                    self.assertIn(word, table["consent"])
                app_copy = (ROOT / "Kelvin/App" / folder.name / "Localizable.strings").read_text()
                for kind in ("Passkey", "Password"):
                    value, = re.findall(r'^"' + kind + r'" = (".*");$', app_copy, flags=re.M)
                    self.assertEqual(table[kind.lower()], json.loads(value))
                purpose = strings(folder / "InfoPlist.strings")
                self.assertEqual(set(purpose), {"NSFaceIDUsageDescription"})
                value = purpose["NSFaceIDUsageDescription"]
                self.assertIn("Kelvin Vault", value)
                purposes.add(value)
                if code == "en":
                    self.assertEqual(value, fallback)
        self.assertEqual(len(purposes), len(LOCALES))

    def test_variant_groups_build_only_in_the_provider(self):
        target, = re.findall(r"isa = PBXNativeTarget; [^\n]*?buildPhases = \(([^)]+)\);[^\n]*?name = KelvinAutoFill;", PROJECT)
        phases = dict(re.findall(r'([A-F0-9]{24}) = \{ isa = PBXResourcesBuildPhase; [^\n]*?files = \(([^)]*)\);', PROJECT))
        expected, = [key for key in phases if key in target]
        for filename in ("InfoPlist.strings", "Provider.strings"):
            ids = set()
            for code in LOCALES:
                path = "Kelvin/AutoFill/" + code + ".lproj/" + filename
                reference, = re.findall(r'([A-F0-9]{24}) = \{ isa = PBXFileReference; [^\n]*?name = ' +
                                        re.escape(code) + r'; path = "' + re.escape(path) + r'";', PROJECT)
                ids.add(reference)
            self.assertEqual(len(ids), len(LOCALES))
            groups = re.findall(r'([A-F0-9]{24}) = \{ isa = PBXVariantGroup; children = \(([^)]+)\); name = ' +
                                re.escape(filename) + r';', PROJECT)
            group, = [ref for ref, children in groups if set(children.split(", ")) == ids]
            build, = re.findall(r'([A-F0-9]{24}) = \{ isa = PBXBuildFile; fileRef = ' + group + r';', PROJECT)
            self.assertEqual([phase for phase, files in phases.items() if build in files], [expected])

    def test_protected_and_accessible_actions(self):
        for token in ("accessibilityElementsHidden = true", "accessibilityElementsHidden = false",
                      "protectedDataWillBecomeUnavailableNotification", "willDeactivateNotification",
                      "didEnterBackgroundNotification", ".accessibilityAction(.escape", ".privacySensitive()",
                      ".accessibilityValue(Text(verbatim: choice.passkey ? key : password))",
                      ".fixedSize(horizontal: false, vertical: true)", "kelvin.provider.disclosure",
                      "kelvin.provider.confirm", "kelvin.provider.dismiss", "minHeight: 44"):
            self.assertIn(token, PROVIDER)
        self.assertNotIn(".lineLimit(", PROVIDER)
        self.assertNotIn(".minimumScaleFactor(", PROVIDER)
        selection = PROVIDER[PROVIDER.index("    private func select("):PROVIDER.index("    private func fill(")]
        self.assertIn("guard matches(row)", selection)
        self.assertEqual(selection.count("try await DeviceLogins.offMain"), 2)
        self.assertLess(selection.index("try ProviderChoice.matches"), selection.index("try await controller.ready"))
        self.assertLess(selection.index("try await controller.ready"), selection.index("controller.show(List"))
        renderer = selection.split("controller.show(List", 1)[1]
        self.assertIn("ForEach(rows) { [weak controller]", renderer)
        self.assertNotIn("access.archive", renderer)
        self.assertIn("pickerAccess = nil", PROVIDER.split("private func reset()", 1)[1].split("@objc", 1)[0])
        for token in ("row.password", "row.key", "row.handle", "row.hosts", "row.credentialID"):
            self.assertNotIn(token, selection)

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_matching_site_only_unicode_and_cancellation(self):
        models = (EXT / "DeviceLogins.swift").read_text()
        data = models[models.index("enum LoginFailure:"):models.index("    static func service(")] + "}\n"
        projection = PROVIDER[PROVIDER.index("private struct ProviderChoice"):PROVIDER.index("// One ticket")]
        harness = "import Foundation\n" + data + projection + DRIVER
        with tempfile.TemporaryDirectory() as folder:
            source, exe = Path(folder) / "Choice.swift", Path(folder) / "choice"
            source.write_text(harness)
            subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6", "-warnings-as-errors",
                            str(source), "-o", str(exe)], check=True, timeout=90)
            subprocess.run([str(exe)], check=True, timeout=25)


DRIVER = r'''
@main struct Checks {
    static func main() async throws {
        let rp = "account.example"
        let account = "مستخدم 👩🏽‍💻"
        let password = DeviceLogin(user: account, hosts: ["private.other", rp], title: "Hidden title", password: "sample")
        let key = DeviceLogin(user: account, hosts: [rp], title: "Hidden key title",
                              key: Data([9]), credentialID: Data([2]), handle: Data([3]))
        var foreign = key
        foreign.id = UUID()
        foreign.credentialID = Data([7])
        var invalid = key
        invalid.id = UUID()
        invalid.deviceBound = true
        let spoof = DeviceLogin(user: "bad\u{202e}", hosts: [rp], title: "Test", password: "sample")
        let rows = [DeviceLogin(user: "a", hosts: ["other." + rp], title: "Test", password: "sample"),
                    password, key, foreign, invalid, spoof]
        let output = try ProviderChoice.matches(in: rows, sites: [rp], relyingParty: rp, allowedKeys: [Data([2])])
        precondition(output.map(\.id) == [password.id, key.id])
        precondition(output.map(\.index) == [1, 2] && output.map(\.passkey) == [false, true])
        precondition(output.allSatisfy { $0.site == rp && $0.user == account })
        let onlyPassword = try ProviderChoice.matches(in: rows, sites: [rp], relyingParty: nil, allowedKeys: [])
        let keysOnly = try ProviderChoice.matches(in: rows, sites: [], relyingParty: rp, allowedKeys: [])
        let noSites = try ProviderChoice.matches(in: rows, sites: [], relyingParty: nil, allowedKeys: [])
        precondition(onlyPassword.map(\.id) == [password.id] && keysOnly.map(\.id) == [key.id, foreign.id])
        precondition(noSites.isEmpty)
        let position = try ProviderChoice.index(of: key.id, in: rows)
        precondition(position == 2)
        for id in [UUID(), spoof.id] {
            do { _ = try ProviderChoice.index(of: id, in: rows); preconditionFailure("Stale or invalid record") }
            catch LoginFailure.notFound {}
        }
        precondition(siteText(rp) == "\u{2066}" + rp + "\u{2069}")
        precondition(accountText(account) == "\u{2068}" + account + "\u{2069}")
        let large = (0..<10000).map { _ in DeviceLogin(user: "unrelated", hosts: ["other.example"], title: "Test", password: "fixture") } + rows
        let real = try ProviderChoice.matches(in: large, sites: [rp], relyingParty: rp, allowedKeys: [Data([2])])
        precondition(real.map(\.index) == [10001, 10002])
        let interrupted = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try ProviderChoice.matches(in: large, sites: [rp], relyingParty: rp, allowedKeys: []); return false }
            catch is CancellationError { return true }
            catch { return false }
        }
        let cancelled = await interrupted.value
        precondition(cancelled)
    }
}
'''


if __name__ == "__main__":
    unittest.main()
