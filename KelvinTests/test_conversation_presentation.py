"""Behavioral Swift fixture plus source wiring checks (no claimed device FPS)."""
import unittest, shutil, subprocess, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
APP = ROOT/'Kelvin/App'
def read(p): return (ROOT/p).read_text()
class ConversationPresentation(unittest.TestCase):
    def test_both_answers_share_the_renderer(self):
        root=read('Kelvin/App/KelvinRoot.swift')
        history=root.split('struct KelvinAnswer: View',1)[1].split('final class KelvinLiveReply:',1)[0]
        live=root.split('struct KelvinLiveReplyRow: View',1)[1].split('final class KelvinAnswerSpeech:',1)[0]
        self.assertIn('KelvinAnswerRender(document: document', history)
        self.assertIn('KelvinAnswerRender(document: document, interactive: false)', live)
        self.assertNotIn('Text(live.text)', live)
        self.assertIn('cachedDocument(text)', history)
        self.assertIn('guard worker == nil else { return }', root)
        self.assertIn('Task.detached(priority: .userInitiated)', root)
        state=read('Kelvin/App/KelvinStateIntelligence.swift').split('func vaultChatReply(',1)[1].split('func directReply(',1)[0]
        self.assertLess(state.index('warm([answer])'),state.index('appendPrivateChat(text'))
        self.assertIn('try checkTransfer(epoch)',state)
    def test_safe_media_and_staged_identity(self):
        chat=read('Kelvin/App/KelvinDirectSIWC.swift')
        preview=read('Kelvin/App/KelvinFilePreview.swift')
        save=read('Kelvin/App/KelvinStateDocuments.swift')
        self.assertIn('stagedTurn = Message(id: token',chat)
        self.assertIn('requestID: token',chat)
        self.assertIn('Message(id: requestID, role: .user',save)
        self.assertIn('KelvinChatMediaLayout.size(aspect: document.imageGeometry?.aspectRatio',chat)
        self.assertIn('if visual.count > 1',chat)
        self.assertIn('KelvinThumbnailCache.shared.image(previewKey)',preview)
        self.assertIn('state.kelvinDocumentAuthorizationToken(workspace: workspace) == authorization',preview)
        self.assertIn('totalCostLimit = 20 * 1024 * 1024',preview)
        self.assertNotIn('URLSession',preview)
        self.assertNotIn('FileManager',preview)
        security=read('Kelvin/App/KelvinStateSecurity.swift')
        self.assertIn('KelvinThumbnailCache.shared.clear()',security.split('func lockVaultAccess()',1)[1])
    def test_media_and_card_host_boundaries(self):
        root=read('Kelvin/App/KelvinRoot.swift')
        renderer=root.split('struct KelvinAnswerRender:',1)[1].split('struct KelvinAnswer:',1)[0]
        self.assertIn('imageContent: imageContent',renderer)
        self.assertIn('case .image(let image)',renderer)
        self.assertIn('guard interactive else { return }',renderer)
        self.assertNotIn('AsyncImage(',renderer)
        self.assertNotIn('URLSession',renderer)
        core=read('Kelvin/Core/ExecutionDomain.swift').split('enum PassOnlineContract',1)[1]
        self.assertIn('fenced kelvin-card JSON block',core)
        self.assertIn('Do not include secret values, URLs, actions or commands in cards',core)
    def test_follow_and_page_scoped(self):
        chat=read('Kelvin/App/KelvinDirectSIWC.swift')
        self.assertIn('case .live(let parent), .saving(let parent): return KelvinChatRowIdentity.reply(parent)',chat)
        self.assertIn('guard followTask == nil, rootActive, scrollPolicy.shouldFollowLayout',chat)
        self.assertIn('cancelFollow(); pageTask?.cancel(); pageTask = nil',chat)
        self.assertIn('windowStart(entries)',chat)
        self.assertIn('visibleStartID = first.id',chat)
        self.assertIn('proxy.scrollTo(rowID, anchor: .top)',chat)
        self.assertIn('transaction.disablesAnimations = true',read('Kelvin/App/KelvinRoot.swift'))
    def test_composer_downsamples_on_worker(self):
        composer=read('Kelvin/NativeComposerKit/Sources/NativeComposerKit/Composer.swift')
        self.assertIn('Task.detached(priority: .utility) { ComposerAttachment.thumbnailCG(data) }',composer)
        self.assertIn('importGeneration == token',composer)
        self.assertIn('preparedPreview:',composer)
        self.assertIn('await append(data, name:',composer)
    def test_swift_behavior(self):
        swift=shutil.which('swiftc')
        if not swift: self.skipTest('Swift compiler required')
        with tempfile.TemporaryDirectory() as d:
            exe=Path(d)/'presentation'
            sources=[ROOT/'Kelvin/Core'/f for f in ['Domain.swift','Provider.swift','MemoryPackage.swift','ExecutionDomain.swift']]
            sources+=[ROOT/'Kelvin/Sources/KelvinEngine/VaultItem.swift',ROOT/'KelvinTests/ConversationPresentationChecks.swift']
            subprocess.run([swift,'-swift-version','5','-parse-as-library',*map(str,sources),'-o',str(exe)],check=True,timeout=90)
            subprocess.run([str(exe)],check=True,timeout=30)
