"""Tests the adapted upstream pure functions and the native wire boundary."""
import ast
import hashlib
import json
import os
from pathlib import Path
import unittest
import zipfile
from direct_runtime import SpeechWire
from relay import Gate
from stage_upstream import MANIFEST
from test_relay import lease,start,ready,obj
from upstream.emotion_heuristic import _infer_emotion_from_text

HERE=Path(__file__).resolve().parent
ARCHIVE=os.environ.get('KELVIN_NEKO_ARCHIVE')

class EmotionReuseTests(unittest.TestCase):
    def test_russian(self):
        for text,label in [('я счастлив','happy'),('очень рада','happy'),('ничего себе!','surprised'),('я не грущу, а злюсь','angry'),('Привет',None)]:
            with self.subTest(text=text): self.assertEqual(_infer_emotion_from_text(text)[0],label)

    def test_provider_output_only_and_interruption(self):
        out=[]; s=SpeechWire(lambda *a:out.append(a));s.begin('one');sid=s.id
        s.caption('я ',True);s.caption('счастлив!',False);s.finish();s.finish()
        events=[a[0] for a in out if a[0]['type']=='emotion']
        self.assertEqual(events,[{'type':'emotion','emotion':'happy','source':'neko_text_heuristic','turn_id':sid}])
        s.interrupt();s.caption('очень рада!',False);s.finish()
        self.assertEqual(len([a for a in out if a[0]['type']=='emotion']),1)
        s.begin('two');s.caption('Привет.',True);s.finish()
        self.assertEqual(len([a for a in out if a[0]['type']=='emotion']),1)

    def test_upstream_event_relay(self):
        g=Gate();g.client(lease());g.client(start());g.server(ready())
        event=json.loads(g.server(obj(type='emotion',emotion='happy',confidence=.82,secret='x')))
        self.assertEqual(event,{'type':'emotion','emotion':'happy','source':'neko_backend','confidence':.82})
        for data in [dict(emotion='unknown'),dict(emotion='happy',confidence=float('nan')),dict(emotion='happy',confidence=True),dict(emotion='happy',source='neko_text_heuristic'),dict(emotion='happy',source='external')]:
            self.assertIsNone(g.server(obj(type='emotion',**data)))
        event=json.loads(g.server(obj(type='emotion',emotion='sad',source='neko_text_heuristic',turn_id='a',confidence=1)))
        self.assertNotIn('confidence',event)

    @unittest.skipUnless(ARCHIVE,'requires exact supplied N.E.K.O. archive')
    def test_source_and_original_regressions(self):
        manifest=json.loads((HERE/'upstream/emotion-source.json').read_text())
        with zipfile.ZipFile(ARCHIVE) as z:
            for file,entry in manifest.items():
                data=z.read(MANIFEST['archive_root']+entry['path'])
                self.assertEqual(hashlib.sha256(data).hexdigest(),entry['sha256'])
                adapted=(HERE/'upstream'/file).read_bytes()
                self.assertEqual(hashlib.sha256(adapted).hexdigest(),entry['adapted_sha256'])
                lines=data.decode().splitlines(keepends=True)
                for a,b in entry['ranges']:
                    self.assertIn(''.join(lines[a-1:b]),adapted.decode())
            for file in ('LICENSE','NOTICE'):
                self.assertEqual(z.read(MANIFEST['archive_root']+file),(HERE/'upstream'/file).read_bytes())
            tree=ast.parse(z.read(MANIFEST['archive_root']+'tests/test_emotion_heuristic.py'))
            cases=ast.literal_eval(next(n.value for n in tree.body if isinstance(n,ast.Assign) and any(isinstance(t,ast.Name) and t.id=='CASES' for t in n.targets)))
            for text,expected in cases:
                with self.subTest(text=text):self.assertEqual(_infer_emotion_from_text(text)[0],expected)
            self.assertLessEqual(_infer_emotion_from_text('haha haha haha')[1],4)
            print(f'Upstream emotion regression cases: {len(cases)}')
