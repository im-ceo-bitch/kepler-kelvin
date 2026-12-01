import json
from pathlib import Path
import tempfile
import unittest
from stage_upstream import seed_kelvin

class CharacterSeedTests(unittest.TestCase):
    def test_only_fresh_storage(self):
        with tempfile.TemporaryDirectory() as tmp:
            storage=Path(tmp)
            seed_kelvin(storage)
            target=storage/'config'/'characters.json'
            first=target.read_bytes()
            data=json.loads(first)
            self.assertEqual(data['当前猫娘'],'Kelvin')
            self.assertEqual(list(data['猫娘']),['Kelvin'])
            self.assertEqual(data['猫娘']['Kelvin']['_reserved']['voice_id'],'')
            self.assertIn('OpenClaw',data['猫娘']['Kelvin']['_reserved']['system_prompt'])
            with self.assertRaises(FileExistsError):seed_kelvin(storage)
            self.assertEqual(first,target.read_bytes())
