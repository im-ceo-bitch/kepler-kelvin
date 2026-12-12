"""Validate released language resources and Xcode resource registration."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Kelvin/App'
PAIR = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;\s*$', re.M)
FORMAT = re.compile(r'%(?:\d+\$)?(?:lld|ld|d|@|f|s|%)')


def table(path):
    raw = path.read_text(encoding='utf-8')
    pairs = PAIR.findall(raw)
    assert len(pairs) == len(dict(pairs)), f'Duplicate key in {path}'
    leftover = PAIR.sub('', raw)
    leftover = re.sub(r'/\*.*?\*/|//[^\n]*', '', leftover, flags=re.S)
    assert not leftover.strip(), f'Unexpected strings syntax: {path}'
    assert all(value.strip() for _, value in pairs), f'Empty translation: {path}'
    return dict(pairs)


class LocalizationResources(unittest.TestCase):
    def release_codes(self):
        source = (APP / "KelvinLanguage.swift").read_text()
        release = re.search(r'releasedCodes: Set<String> = \[([^\]]+)\]', source).group(1)
        return re.findall(r'"([^"\n]+)"', release)

    def test_released_tables(self):
        source = (APP / 'KelvinLanguage.swift').read_text()
        release = re.search(r'releasedCodes: Set<String> = \[([^\]]+)\]', source).group(1)
        codes = re.findall(r'"([^"\n]+)"', release)
        self.assertIn('en', codes)
        self.assertEqual(len(codes), len(set(codes)))
        self.assertEqual(set(codes), {p.stem for p in APP.glob('*.lproj')})
        project = (ROOT / 'Kelvin.xcodeproj/project.pbxproj').read_text()
        regions = re.search(r'knownRegions = \(([^)]+)\)', project).group(1)
        self.assertEqual(set(x.strip() for x in regions.split(',')), set(codes) | {'Base'})
        for filename in ('Localizable.strings', 'InfoPlist.strings'):
            group = re.search(r'isa = PBXVariantGroup; children = \(([^)]+)\); name = ' + re.escape(filename), project).group(1)
            child_ids = {x.strip() for x in group.split(',')}
            refs = re.findall(r'([A-F0-9]{24}) = \{ isa = PBXFileReference; lastKnownFileType = text.plist.strings; name = ([^;]+); path = "Kelvin/App/([^/]+)\.lproj/' + re.escape(filename) + r'";', project)
            self.assertEqual(child_ids, {uid for uid, _, _ in refs})
            self.assertEqual({code for _, _, code in refs}, set(codes))
            self.assertTrue(all(name == code for _, name, code in refs))
            base = table(APP / 'en.lproj' / filename)
            for code in codes:
                current = table(APP / f'{code}.lproj' / filename)
                self.assertEqual(set(base), set(current), f'{code}/{filename} parity')
                self.assertIn(f'Kelvin/App/{code}.lproj/{filename}', project)
                for key in base:
                    # Numbered placeholders may reorder; compare conversion types.
                    types = lambda value: sorted(re.sub(r'\d+\$', '', p) for p in FORMAT.findall(value))
                    self.assertEqual(types(base[key]), types(current[key]), f'{code}: {key}')
        direct = set()
        for file in APP.glob('*.swift'):
            direct.update(re.findall(r'KelvinLanguage\.(?:text|format)\("((?:[^"\\]|\\.)*)"', file.read_text()))
        self.assertFalse(direct - set(table(APP / 'en.lproj/Localizable.strings')))
        self.assertIn('Kelvin/App/KelvinLanguage.swift', project)

    def test_drafts_are_not_packaged(self):
        source = (APP / 'KelvinLanguage.swift').read_text()
        catalog = set(re.findall(r'\.init\(id: "([^"\n]+)"', source))
        codes = set(self.release_codes())
        self.assertEqual(catalog, codes, 'Block 03 must enable all 15 target locales')
        self.assertEqual(len(codes), 15)
        # The overlay updater cannot remove legacy draft paths. They are now
        # pointer-only files, not a second source of localized strings.
        project = (ROOT / 'Kelvin.xcodeproj/project.pbxproj').read_text()
        drafts = ROOT / 'docs/localization/drafts'
        for path in drafts.glob('*.strings'):
            self.assertIn(path.stem, codes)
            self.assertEqual(table(path), {})
            self.assertIn(f'Kelvin/App/{path.stem}.lproj/Localizable.strings', path.read_text())
            self.assertNotIn(f'docs/localization/drafts/{path.name}', project)

    def test_coverage_report(self):
        import json
        report = json.loads((ROOT / 'docs/localization/coverage.json').read_text())
        codes = set(self.release_codes())
        self.assertEqual(set(x['locale'] for x in report['locales']), codes)
        self.assertEqual(len(report['locales']), len(codes))
        for entry in report['locales']:
            folder = APP / (entry['locale'] + '.lproj')
            self.assertEqual(entry['interface_keys'], len(table(folder / 'Localizable.strings')))
            self.assertEqual(entry['permission_keys'], len(table(folder / 'InfoPlist.strings')))
            self.assertEqual(entry['missing_interface_keys'], 0)
            self.assertEqual(entry['missing_permission_keys'], 0)
            self.assertEqual(entry['state'], 'integrated')

    def test_no_untranslated_long_strings_in_expansion(self):
        base = table(APP / 'en.lproj/Localizable.strings')
        for code in ('ja', 'ko', 'ar', 'pt-BR', 'tr', 'it', 'hi', 'id', 'uz', 'uk'):
            current = table(APP / f'{code}.lproj/Localizable.strings')
            for key, value in current.items():
                if len(base[key].split()) >= 6:
                    self.assertNotEqual(value, base[key], f'{code}: possible English filler: {key}')

    def test_native_experience_package_chrome(self):
        base = table(APP / 'en.lproj/Localizable.strings')
        kit = ROOT / 'Kelvin/NativeComposerKit/Sources/NativeComposerKit'
        rich = ROOT / 'Kelvin/RichResponses/Sources/KelvinRichResponses'
        for path in (kit / 'Dictation.swift', kit / 'Voice.swift', kit / 'Composer.swift', rich / 'ChatGPTMarkdownView.swift'):
            source = path.read_text()
            keys = re.findall(r'(?:onError|fail|localize)\("([^"\n]+)"|(?:self\.)?error = "([^"\n]+)"', source)
            self.assertFalse({a or b for a, b in keys} - set(base), path.name)
        for path in (APP / 'KelvinRoot.swift', APP / 'KelvinDirectSIWC.swift'):
            self.assertIn('c.localize = { KelvinLanguage.text($0, locale: locale) }', path.read_text())
        self.assertIn('c.allowsNetworkDictation = false', (APP / 'KelvinRoot.swift').read_text())
        self.assertIn('request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition', (kit / 'Dictation.swift').read_text())

    def test_literal_app_ui_keys(self):
        base = table(APP / 'en.lproj/Localizable.strings')
        # Conservative static scan. Dynamic strings, packages and interpolations require manual review.
        pat = re.compile(r'(?:\b(?:Text|Button|Label|TextField|SecureField|Toggle|Picker|Section|ProgressView|KelvinRow|KelvinSettingsRow|KelvinChoiceField)\((?:title:\s*)?|\.(?:navigationTitle|accessibilityLabel|alert|confirmationDialog)\()\s*"((?:[^"\\]|\\.)*)"')
        missing = set()
        for file in APP.glob('*.swift'):
            for key in pat.findall(file.read_text()):
                if '\\(' not in key and key not in base:
                    missing.add((file.name, key))
        self.assertFalse(missing)


if __name__ == '__main__':
    unittest.main()
