from kelvin_state_source import state_source, feature
from pathlib import Path
import importlib.util, json, plistlib, shutil, subprocess, tempfile, unittest, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
ROOT=Path(__file__).resolve().parents[1]; B=ROOT/'Kelvin/App'
class MobileSIWC(unittest.TestCase):
    def test_vault_streaming_view_wiring(self):
        # Static regression for the Xcode archive failure: declarations must belong to
        # the consumer view, not the account connection card. Parse-only missed it.
        source=(B/'KelvinDirectSIWC.swift').read_text()
        connection, vault=source.split('@MainActor struct KelvinVaultChat: View {',1)
        for declaration in ('@State private var live = KelvinLiveReply()',
                            '@State private var speech = KelvinAnswerSpeech()'):
            self.assertNotIn(declaration, connection)
            self.assertEqual(vault.count(declaration), 1)
            self.assertLess(vault.index(declaration), vault.index('var body: some View'))
        self.assertIn('KelvinCompletedAnswer(state: state, message: turn, speech: speech)', vault)
        self.assertIn('KelvinLiveReplyRow(live: live, onUpdate:', vault)
        self.assertNotIn('KelvinLiveReplyRow(live: live, active:', vault)
        root=(B/'KelvinRoot.swift').read_text()
        live_row=root.split('struct KelvinLiveReplyRow: View {',1)[1].split('var body: some View',1)[0]
        self.assertIn('@ObservedObject var live: KelvinLiveReply', live_row)
        self.assertIn('var onUpdate: (() -> Void)? = nil', live_row)
        self.assertIn('private var transcript: some View', vault)
        self.assertIn('private var composer: some View', vault)
        self.assertIn('private func messageRow(_ turn: Message, linkedByMessage:', vault)
        # Working context is not tied to optional global history consent.
        app=state_source()
        reply=app.split('    func reply(',1)[1].split('    func vaultChatReply(',1)[0]
        self.assertIn('let history = projectedVaultDialogue(inheritedHistory', reply)
        self.assertIn('history: history, useMemory: useMemory && !webSearch, useRelated: useRelatedHistory && !webSearch', reply)
    def test_semantic_vault_wiring(self):
        app=state_source()
        for name in ('KelvinRoot.swift','KelvinDirectSIWC.swift','KelvinVaultItems.swift'):
            view=(B/name).read_text()
            self.assertNotIn('VaultIntent.detect(', view)
            self.assertNotIn('VaultSearch.rank(', view)
        operations = ('vaultRoute', 'searchVaultCards', 'correctVaultCard', 'editVaultMetadata', 'classifyVaultCard', 'organizePassDocuments', 'searchPassDocuments', 'searchPassVault')
        for name in operations:
            block = app.split('    func '+name+'(', 1)[1].split('\n    func ', 1)[0].split('\n    private func ', 1)[0]
            self.assertNotIn('directReply(', block, name)
            self.assertNotIn('account.ask(', block, name)
            self.assertNotIn('PassSIWCAccount', block, name)
        self.assertIn('LocalVaultSearch.cards(items, query: query)', app)
        self.assertIn('LocalVaultSearch.documents(documents, query: query)', app)
        search=(ROOT/'Kelvin/Sources/KelvinEngine/VaultItem.swift').read_text().split('enum LocalVaultSearch {',1)[1].split('/// Portable wallet imports',1)[0]
        self.assertEqual(search.count('LocalVaultIntelligence.ranker(query)'), 2)
        for forbidden in ('directReply(', 'account.ask(', 'PassSIWCAccount', 'URLSession', '.secret', '.protectedValues', '.bytes'):
            self.assertNotIn(forbidden, search)
        self.assertNotIn('projectedVaultDialogue(vaultMessages', app)
        self.assertNotIn('Verified existing record in Vault', app)
        reply=app.split('    func vaultChatReply(',1)[1].split('    func directReply(',1)[0]
        self.assertIn('directReply(text,', reply)
        self.assertNotIn('vaultMessages', reply)
        view=(B/'KelvinDirectSIWC.swift').read_text()
        send=view.split('    private func send(_ text: String)',1)[1].split('\n}',1)[0]
        self.assertNotIn('vaultRoute(',send)
        self.assertIn('state.vaultChatReply(text',send)
        self.assertIn('Button("Search Vault on device")',view)
        self.assertIn('Button("Save as private note")',view)
        core=(ROOT/'Kelvin/Core/ExecutionDomain.swift').read_text()
        self.assertNotIn('func classificationPrompt(',core)
        self.assertIn('NLEmbedding.sentenceEmbedding',core)
        self.assertNotIn('URLSession',core)
    def test_local_vault_search_release(self):
        swift=shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        core=ROOT/'Kelvin/Core'
        sources=[core/(name+'.swift') for name in ('Domain','Provider','MemoryPackage','ExecutionDomain')]
        sources += [ROOT/'Kelvin/Sources/KelvinEngine/VaultItem.swift', ROOT/'KelvinTests/LocalVaultSearchChecks.swift']
        with tempfile.TemporaryDirectory() as tmp:
            exe=Path(tmp)/'vault-search'
            subprocess.run([swift,'-swift-version','5','-O',*map(str,sources),'-o',str(exe)],check=True,timeout=120)
            result=subprocess.check_output([str(exe)],text=True,timeout=10)
            print(result.strip())
            self.assertIn('14 LocalVaultSearch checks passed',result)
    def test_pass_experience_release(self):
        swift=shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        core=ROOT/'Kelvin/Core'
        sources=[core/(name+'.swift') for name in ('Domain','Provider','MemoryPackage','ExecutionDomain')]
        sources += [ROOT/'Kelvin/Sources/KelvinEngine/VaultItem.swift', ROOT/'KelvinTests/PassExperienceChecks.swift']
        with tempfile.TemporaryDirectory() as tmp:
            exe=Path(tmp)/'pass-experience'
            subprocess.run([swift,'-swift-version','5','-O',*map(str,sources),'-o',str(exe)],check=True,timeout=120)
            result=subprocess.check_output([str(exe)],text=True,timeout=10)
            self.assertIn('model isolation passed',result)
    def test_portable_contract(self):
        swift=shutil.which('swiftc')
        if not swift:self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            exe=Path(tmp)/'contract';subprocess.run([swift,'-swift-version','5',str(B/'SpyderPassChatGPTClient.swift'),str(B/'PassSIWCContract.swift'),str(ROOT/'KelvinTests/DirectSIWCContractDriver.swift'),'-o',str(exe)],check=True,timeout=60)
            result=subprocess.check_output([str(exe)],text=True,timeout=10);print(result.strip());self.assertIn('mobile SIWC contract scenarios',result)
    def test_http_transport(self):
        swift=shutil.which('swiftc')
        if not swift:self.skipTest('Swift unavailable')
        class Fixture(BaseHTTPRequestHandler):
            protocol_version='HTTP/1.1'
            def log_message(self,*args):pass
            def do_POST(self):
                request=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                if request != {'model':'gpt-fixture','input':[{'role':'user','content':'fixture prompt'}],'store':False,'stream':True} or self.headers.get('Authorization') != 'Bearer fixture-token' or not self.headers.get('X-Client-Request-Id','').startswith('kelvin-'):
                    self.send_error(400);return
                def event(obj):return ('data: '+json.dumps(obj)+'\r\n\r\n').encode()
                delta=event({'type':'response.output_text.delta','delta':'OK'})
                end=event({'type':'response.completed','response':{'status':'completed'}})
                final=event({'type':'response.completed','response':{'status':'completed','output':[{'type':'message','role':'assistant','content':[{'type':'output_text','text':'OK'}]}]}})
                limit=json.dumps({'error':{'code':'subscription_sharing_usage_limit_exceeded','message':'never-log-this'}}).encode()
                failed=event({'type':'response.failed','response':{'error':{'code':'subscription_sharing_user_not_eligible','message':'never-log-this'}}})
                status,media,body= {'/sse':(200,'text/event-stream',delta+end),'/headerless':(200,None,delta+end),'/terminal':(200,'text/event-stream',final),'/empty':(200,None,b''),'/html':(200,'text/html',b'<html>never-log-this</html>'),'/truncated':(200,'text/event-stream',delta),'/limit':(429,'application/json',limit),'/json-error':(200,'application/json',limit),'/redirect':(302,None,b''),'/failed':(200,'text/event-stream',failed),'/slow':(200,'text/event-stream',delta+end),'/live':(200,'text/event-stream',delta+end)}[self.path]
                self.send_response(status);self.send_header('x-request-id','req_fixture');self.send_header('Content-Length',str(len(body)))
                if media:self.send_header('Content-Type',media)
                if self.path=='/redirect':self.send_header('Location','/sse')
                self.end_headers()
                if self.path=='/slow':time.sleep(1)
                try:
                    if self.path=='/live':
                        self.wfile.write(delta);self.wfile.flush();time.sleep(0.6);self.wfile.write(end);self.wfile.flush();return
                    for i in range(0,len(body),7):self.wfile.write(body[i:i+7]);self.wfile.flush()
                except (BrokenPipeError,ConnectionResetError):pass
        server=ThreadingHTTPServer(('127.0.0.1',0),Fixture)
        worker=threading.Thread(target=server.serve_forever,daemon=True);worker.start()
        try:
            with tempfile.TemporaryDirectory() as tmp:
                exe=Path(tmp)/'transport';subprocess.run([swift,'-swift-version','5',str(B/'SpyderPassChatGPTClient.swift'),str(B/'PassSIWCContract.swift'),str(ROOT/'KelvinTests/DirectSIWCContractDriver.swift'),'-o',str(exe)],check=True,timeout=60)
                output=subprocess.check_output([str(exe),f'http://127.0.0.1:{server.server_port}'],text=True,timeout=20);print(output.strip());self.assertIn('12 HTTP transport integration scenarios',output)
        finally:server.shutdown();server.server_close();worker.join(timeout=3)

if __name__=='__main__': unittest.main()
