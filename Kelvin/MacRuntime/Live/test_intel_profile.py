import copy
import json
import os
from pathlib import Path
import tempfile
import unittest
import zipfile
import tomllib
from intel_profile import validate_entries, load_plan, isolated_env
from intel_profile_builder import inventory, closure, wheel_for
from stage_upstream import MANIFEST

HERE=Path(__file__).parent
ARCHIVE=os.environ.get('KELVIN_NEKO_ARCHIVE')

@unittest.skipUnless(ARCHIVE,'set KELVIN_NEKO_ARCHIVE to test exact upstream')
class ProfileTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with zipfile.ZipFile(ARCHIVE) as z: cls.lock=tomllib.loads(z.read(MANIFEST['archive_root']+'uv.lock').decode())
        cls.profile=json.loads((HERE/'intel-profile.json').read_text())
        cls.entries=cls.profile['profiles']['voice-core-probe']['packages']

    def test_reproducible(self):self.assertEqual(inventory(self.lock),self.profile)
    def test_original_blockers(self):
        p=self.profile['profiles']; full={e['name']:e for e in p['full-upstream']['packages']}; reduced={e['name']:e for e in p['reduced-desktop']['packages']}
        self.assertEqual(full['aiotieba']['status'],'blocked');self.assertEqual(full['cryptography']['version'],'50.0.2');self.assertEqual(reduced['cryptography']['status'],'blocked');self.assertEqual(reduced['onnxruntime']['version'],'1.23.2');self.assertNotIn('aiotieba',reduced);self.assertNotIn('safeio',reduced)
    def test_core_pinned(self):
        lines=load_plan(Path(ARCHIVE));self.assertEqual(len(lines),41);self.assertTrue(all(' --hash=sha256:' in s for s in lines)); self.assertTrue(all(e['status']=='wheel' for e in self.entries))
    def test_wrong_hash(self):
        data=copy.deepcopy(self.entries);data[0]['hash']='sha256:'+'0'*64
        with self.assertRaises(ValueError):validate_entries(data,self.lock)
    def test_wrong_host(self):
        data=copy.deepcopy(self.entries);data[0]['url']=data[0]['url'].replace('files.pythonhosted.org','example.com')
        with self.assertRaises(ValueError):validate_entries(data,self.lock)
    def test_duplicate(self):
        with self.assertRaises(ValueError):validate_entries(self.entries+[self.entries[0]],self.lock)
    def test_missing_core(self):
        with self.assertRaises(ValueError):validate_entries([e for e in self.entries if e['name']!='numpy'],self.lock)
    def test_google_sdk_needs_crypto(self):
        result=closure(self.lock,[{'name':'google-genai'}]);self.assertIn('google-auth',result);self.assertIn('cryptography',result);self.assertIsNone(wheel_for(result['cryptography']))

class IsolationTests(unittest.TestCase):
    def test_environment(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as tmp,patch.dict(os.environ,{'OPENAI_API_KEY':'secret','NEKO_STORAGE_SELECTED_ROOT':'/production','UV_INDEX':'https://invalid','OPENBLAS_NUM_THREADS':'20','PYTHONPATH':'/production'}):
            env=isolated_env(Path(tmp));self.assertEqual(env['OPENBLAS_NUM_THREADS'],'1');self.assertNotIn('OPENAI_API_KEY',env);self.assertNotIn('UV_INDEX',env);self.assertNotIn('PYTHONPATH',env);self.assertNotIn('NEKO_STORAGE_SELECTED_ROOT',env)
