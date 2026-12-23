"""Regression fixtures for the reviewed single-record iOS / macOS release flow.
No Apple API or GitHub requests, credentials, signing, or native build are used.
"""
import os
import re
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / '.github/workflows/testflight-mac-intel.yml'
APP_ID = '6840878583'
APP_URL = 'https://api.appstoreconnect.apple.com/v1/apps/' + APP_ID
BASE = 'https://api.github.com/repos/im-ceo-bitch/kepler-kelvin/'

def allocator():
    section = WORKFLOW.read_text().split('\n  deploy-macos:\n', 1)[1]
    step = section.split('      - name: Reserve next macOS build number', 1)[1].split('      - name: Persist build number reservation', 1)[0]
    block = re.search(r"          python3 - <<'PY'\n(.*?)\n          PY", step, re.S).group(1)
    source = '\n'.join(line[10:] if line else '' for line in block.splitlines())
    env = {'__name__': 'allocator_fixture'}
    exec(compile(source, str(WORKFLOW), 'exec'), env)
    return env

class UnifiedRelease(unittest.TestCase):
    def setUp(self):
        self.ns = allocator()
        self.calls = []
        self.app = {'type':'apps', 'id':APP_ID, 'attributes':{'bundleId':'com.kelvin.ac'}}
        self.platforms = [{'attributes':{'platform':'MAC_OS'}}]
        self.mac_builds = {'mac-previous':['18.2.0'], 'mac-current':['4']}
        self.ns['apple_token'] = lambda: 'test-token'
        self.ns['request'] = self.fake_request

    def fake_request(self, url, token, host):
        self.calls.append(url)
        if url.startswith(APP_URL + '?'):
            return {'data':self.app}
        if url.startswith(APP_URL + '/appStoreVersions?'):
            self.assertIn('filter%5Bplatform%5D=MAC_OS',url)
            return {'data':self.platforms}
        if url.startswith(APP_URL + '/preReleaseVersions?'):
            return {'data':[
                {'id':'ios-current','attributes':{'platform':'IOS','version':'1.1'}},
                {'id':'mac-previous','attributes':{'platform':'MAC_OS','version':'1.0'}},
                {'id':'mac-current','attributes':{'platform':'MAC_OS','version':'1.1'}}
            ],'links':{}}
        for identifier, values in self.mac_builds.items():
            if '/preReleaseVersions/'+identifier+'/builds?' in url:
                return {'data':[{'attributes':{'version':v}} for v in values],'links':{}}
        if url == BASE+'git/matching-refs/tags/kelvin-macos-build/':
            return [{'ref':'refs/tags/kelvin-macos-build/1.0/19'},
                    {'ref':'refs/tags/kelvin-ios-build/1.1/999'}]
        if url == BASE+'actions/artifacts?per_page=100&page=1':
            return {'artifacts':[{'id':1,'name':'kelvin-ios-build-1.1-998'},
                                 {'id':2,'name':'kelvin-macos-build-1.0-20'},
                                 {'id':3,'name':'kelvin-macos-build-1.1-5'}]}
        self.fail('Unexpected endpoint: '+url)

    def run_allocator(self, folder, **overrides):
        env = dict(ASC_APP_ID=APP_ID,BUNDLE_ID='com.kelvin.ac',
                   GITHUB_REPOSITORY='im-ceo-bitch/kepler-kelvin',
                   GITHUB_REF='refs/heads/main',GH_RELEASE_TOKEN='fake-gh',
                   RUNNER_TEMP=str(folder),GITHUB_ENV=str(folder/'env'),
                   GITHUB_RUN_ID='1',GITHUB_RUN_ATTEMPT='1',GITHUB_SHA='fixture')
        env.update(overrides)
        with patch.dict(os.environ,env):
            self.ns['allocate']('1.1')

    def test_mac_allocation_is_platform_specific_and_monotonic(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            self.run_allocator(folder)
            self.assertEqual((folder/'env').read_text(),'RELEASE_VERSION=1.1\nRELEASE_BUILD=21\n')
            self.assertTrue((folder/'kelvin-build-reservation.json').is_file())
            self.assertFalse(any('/preReleaseVersions/ios-current/builds?' in url for url in self.calls))

    def test_missing_mac_platform_fails_before_reservation(self):
        self.platforms = []
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            with self.assertRaisesRegex(ValueError,'Add macOS platform to existing Kelvin app'):
                self.run_allocator(folder)
            self.assertEqual(len(self.calls),2)
            self.assertFalse((folder/'kelvin-build-reservation.json').exists())
            self.assertFalse((folder/'env').exists())

    def test_wrong_bundle_record_fails_closed(self):
        self.app['attributes']['bundleId'] = 'com.other.app'
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaisesRegex(ValueError,'does not match'):
                self.run_allocator(Path(tmp))
            self.assertEqual(len(self.calls),1)

    def test_wrong_app_id_never_contacts_apple_or_github(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaisesRegex(ValueError,'Unexpected shared Kelvin'):
                self.run_allocator(Path(tmp), ASC_APP_ID='123')
            self.assertEqual(self.calls,[])

    def test_same_identity_distinct_schemes(self):
        import xml.etree.ElementTree as ET
        project = (ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
        self.assertEqual(project.count('PRODUCT_BUNDLE_IDENTIFIER = com.kelvin.ac;'),4)
        self.assertEqual(project.count('PRODUCT_BUNDLE_IDENTIFIER = com.kelvin.ac.QuickWidgets;'),2)
        ios = ET.parse(ROOT/'Kelvin.xcodeproj/xcshareddata/xcschemes/Kelvin.xcscheme')
        mac = ET.parse(ROOT/'Kelvin.xcodeproj/xcshareddata/xcschemes/KelvinMac.xcscheme')
        self.assertNotEqual(ios.find('.//BuildableReference').get('BlueprintIdentifier'),mac.find('.//BuildableReference').get('BlueprintIdentifier'))

    def test_only_current_gui_service_exempted_from_legacy_review(self):
        pattern = r'application\.com\.kelvin\.ac\.[0-9]+(?:\.[0-9]+)*'
        self.assertTrue(re.fullmatch(pattern,'application.com.kelvin.ac.123.456'))
        self.assertFalse(re.fullmatch(pattern,'application.com.kelvin.ac.mac.123.456'))
        self.assertFalse(re.fullmatch(pattern,'application.com.kelvin.ac.QuickWidgets.123.456'))
        for src in ('Kelvin/EngineRust/migration/kelvin_cutover.py','Kelvin/Mac/ZeroSetup/KelvinZeroRuntime.swift'):
            self.assertIn(pattern,(ROOT/src).read_text())

if __name__ == '__main__':
    unittest.main()
