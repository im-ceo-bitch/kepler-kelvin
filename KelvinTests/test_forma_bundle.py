"""Offline tests for the new isolated renderer contract. Not a WebKit or Vite build."""
import base64, hashlib, importlib.util, re, unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('forma_prepare', ROOT/'Kelvin/Forma/Build/prepare.py')
prep=importlib.util.module_from_spec(spec); spec.loader.exec_module(prep)
class FormaBundleTests(unittest.TestCase):
    def test_csp_and_inline_escape(self):
        html=prep.compose('console.log("</ScRiPt>")','body{color:red}', 'a'*40)
        script=re.search(r'<script>(.*?)</script>', html, re.S).group(1)
        self.assertNotIn('</script>', script.lower())
        digest=base64.b64encode(hashlib.sha256(script.encode()).digest()).decode()
        self.assertIn("script-src 'sha256-"+digest+"'", html)
        for directive in ('default-src','connect-src','img-src','frame-src','form-action','base-uri'):
            self.assertIn(directive+" 'none'", html)
    def test_project_resource_paths(self):
        project=(ROOT/'Kelvin.xcodeproj/project.pbxproj').read_text()
        for name in ('Kelvin/App/KelvinFormaAvatar.swift','Kelvin/App/KelvinFormaState.swift','Kelvin/Forma/KelvinFormaResources'):
            self.assertTrue((ROOT/name).exists()); self.assertIn(name,project)
        self.assertIn('subdirectory: "KelvinFormaResources"',(ROOT/'Kelvin/App/KelvinFormaAvatar.swift').read_text())
    def test_original_engine_import(self):
        entry=(ROOT/'Kelvin/Forma/Build/entry.tsx').read_text()
        self.assertIn("from './src/components/grok-bot/GrokBotAvatarMark'", entry)
        self.assertIn('shape="circle"',entry)
        self.assertNotIn('fetch(', entry)
    def test_shipped_asset_and_provenance(self):
        import json
        base=ROOT/'Kelvin/Forma'
        resource=base/'KelvinFormaResources/forma.html'
        html=resource.read_text()
        proof=json.loads((resource.parent/'provenance.json').read_text())
        self.assertEqual(hashlib.sha256(resource.read_bytes()).hexdigest(),proof['html_sha256'])
        for path,sha in proof['source_sha256'].items():
            self.assertEqual(hashlib.sha256((base/'Upstream'/path).read_bytes()).hexdigest(),sha)
        js=re.search(r'<script>(.*?)</script>',html,re.S).group(1)
        digest=base64.b64encode(hashlib.sha256(js.encode()).digest()).decode()
        self.assertIn("script-src 'sha256-"+digest+"'",html)
        self.assertIn('function renderAnimatedFrame(',js)
        self.assertIn('function getBlinkScale(',js)
        self.assertIn('function stepAimSpring(',js)
        self.assertNotIn('<script src=',html)
        self.assertIn('Copyright (c) 2026 lenML',(resource.parent/'THIRD-PARTY-NOTICES.txt').read_text())
if __name__=='__main__': unittest.main()
