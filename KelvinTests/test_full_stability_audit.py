"""Source/packaging assertions for the cross-tab audit; native execution is separate."""
import hashlib
import json
import struct
from pathlib import Path
import unittest
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "Kelvin/App"
KIT = ROOT / "Kelvin/NativeComposerKit/Sources/NativeComposerKit"
def source(path):
    return path.read_text()

class FullStabilityAudit(unittest.TestCase):
    def test_original_brand_icon_variants(self):
        catalog = APP / "Assets.xcassets"
        expected = []
        for name in ("AppIcon.appiconset", "KelvinBlack.appiconset"):
            directory = catalog / name
            for image in json.loads((directory / "Contents.json").read_text())["images"]:
                data = (directory / image["filename"]).read_bytes()
                # PNG header, 1024 pix square, RGB (no alpha channel).
                self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
                self.assertEqual(struct.unpack(">II", data[16:24]), (1024,1024))
                self.assertEqual(data[25], 2)
                expected.append(hashlib.sha256(data).digest())
        self.assertEqual(len(expected), 4)
        self.assertEqual(len(set(expected)), 1)
    def test_auth_completion_owned_exactly_once(self):
        s = source(APP / "KelvinIdentity.swift").split("private final class KelvinIdentityBrowser:",1)[1].split("struct KelvinIdentityGate:",1)[0]
        self.assertIn("guard attempt == nil else { throw KelvinError.busy }", s)
        self.assertIn("guard session.canStart, session.start()", s)
        self.assertIn("guard self.controller === controller", s)
        g = s.split("private func finishGoogle(",1)[1].split("func apple(",1)[0]
        self.assertLess(g.index("googleContinuation = nil"),g.index("continuation.resume(with: result)"))
        a = s.split("private func finishApple(",1)[1].split("func authorizationController(",1)[0]
        self.assertLess(a.index("appleContinuation = nil"),a.index("continuation.resume(with: result)"))
        self.assertIn("withTaskCancellationHandler",s)
    def test_tab_tree_and_chat_load_only_on_active_root(self):
        root = source(APP / "KelvinRoot.swift")
        self.assertIn("rootActive: page == .chat",root)
        self.assertIn("if identityMountReady",root)
        self.assertIn("guard !Task.isCancelled, page == .you",root)
        chat = source(APP / "KelvinDirectSIWC.swift")
        self.assertIn(".task(id: chatBrowseKey)",chat)
        self.assertNotIn(".onChange(of: state.vaultDocumentGeneration) { _, _ in Task { await reloadDocuments()",chat)
        self.assertIn("guard rootActive, let w = state.workspace",chat)
        self.assertIn("savingGeneration == token",chat)
    def test_frozen_avatars_do_not_start_web_views(self):
        s=source(APP/"KelvinFormaAvatar.swift")
        self.assertIn("active && !frozen && scenePhase == .active",s)
        self.assertIn("if rendersLive, let html",s)
        self.assertIn("!restartAttempted",s)
    def test_bounds_before_photo_read_and_image_decode(self):
        vault=source(APP/"KelvinVaultItems.swift")
        self.assertIn("FileRepresentation(importedContentType: .image, shouldAttemptToOpenInPlace: false)",vault)
        self.assertNotIn("loadTransferable(type: Data.self)",vault)
        self.assertIn("size <= 25_000_000",vault)
        self.assertIn("VNImageRequestHandler(cgImage: image",vault)
        preview=source(APP/"KelvinFilePreview.swift")
        self.assertIn("width <= 120_000_000 / height",preview)
        self.assertIn("(1...4096).contains(pixels)",preview)
        viewer=source(APP/"KelvinDirectSIWC.swift")
        self.assertNotIn("UIImage(data: document.bytes)",viewer)
        self.assertIn("KelvinImageBudget.thumbnail(source.bytes, pixels: 4096)",viewer)
        self.assertIn("source.bytes.write(to: url, options: [.atomic, .completeFileProtection])",viewer)
    def test_streamed_cloud_and_mail_limits(self):
        http=source(ROOT/"Kelvin/Core/KelvinBoundedFile.swift")
        self.assertIn("session.bytes(for: request)",http)
        self.assertLess(http.index("guard result.count < limit"),http.index("result.append(byte)"))
        self.assertIn("stream.task.cancel()",http)
        self.assertIn("KelvinBoundedHTTP.read(client, request: req, limit: 32 * 1024 * 1024)",source(APP/"KelvinIdentity.swift"))
        self.assertIn("KelvinBoundedHTTP.read(network, request: request, limit: 256_000)",source(APP/"KelvinConnectedMail.swift"))
    def test_composer_generation_and_hardware_guards(self):
        c=source(KIT/"Composer.swift")
        self.assertNotIn("loadTransferable(type: Data.self)",c)
        self.assertIn("FileRepresentation(importedContentType: .image, shouldAttemptToOpenInPlace: false)",c)
        self.assertIn("importGeneration == token",c)
        self.assertIn("cameraPermissionGeneration == token, attached",c)
        self.assertIn("onCancel: { job.cancel() }",c)
        v=source(KIT/"Voice.swift")
        self.assertIn("connection.isEnabled, connection.isActive",v)
        self.assertIn("request.settingsID == id",v)
        self.assertIn("self.generation == request.token",v)
    def test_smoke_project_isolation_and_no_real_account(self):
        original=ROOT/"Kelvin.xcodeproj/project.pbxproj"
        digest=hashlib.sha256(original.read_bytes()).digest()
        run=subprocess.run([sys.executable, str(ROOT/"KelvinTests/run_native_smoke.py"), "--prepare-only"], check=True, capture_output=True,text=True)
        self.assertIn("NO native tests executed",run.stdout)
        self.assertEqual(hashlib.sha256(original.read_bytes()).digest(),digest)
        tests=source(ROOT/"KelvinTests/KelvinNavigationSmoke.swift")
        self.assertIn("Continue without an account",tests)
        self.assertIn("LocalSmokeOnly-123",tests)
        self.assertIn("app.terminate()",tests)
        self.assertIn("app.activate()",tests)

if __name__ == "__main__":
    unittest.main()
