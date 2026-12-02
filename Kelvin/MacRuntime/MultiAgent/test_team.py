import contextlib, hashlib, io, json, os, pathlib, tempfile, threading, unittest, tarfile, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from unittest.mock import patch
import team as t

class LocalAPI:
    def __init__(self):
        self.requests=[]; self.token=None; self.status=200; self.edition='oss'; self.pid=12345; self.archived=False
        outer=self
        class Handler(BaseHTTPRequestHandler):
            def log_message(self,*a): pass
            def do_GET(self): self.handle_request()
            def do_POST(self): self.handle_request()
            def handle_request(self):
                n=int(self.headers.get('Content-Length','0')); body=json.loads(self.rfile.read(n)) if n else None
                outer.requests.append((self.command,self.path,self.headers.get('Authorization'),body))
                status=200
                if self.path=='/api/health': data={'app':'openmausbot','version':t.VERSION,'pid':outer.pid}
                elif self.path=='/api/edition': data={'edition':outer.edition}
                elif self.path=='/api/bots?messages=0': data={'bots':[{'id':'kelvin','name':'Kelvin','tasks':[{'threadId':'thread',**({'archivedAt':1} if outer.archived else {})}]}]}
                elif self.path.startswith('/api/internal/'):
                    if self.headers.get('Authorization')!='Bearer '+str(outer.token): status=403; data={'error':'denied'}
                    elif self.path=='/api/internal/agents': data={'bots':[{'id':'research','model':'gemini'},{'id':'dev','model':'claude'}]}
                    elif self.path=='/api/internal/coordinate-bots': status=outer.status; data={'rootId':'root-1','status':'queued'}
                    elif self.path.startswith('/api/internal/assignment-status'): data={'outstanding':[]}
                    else: status=404; data={}
                else: status=404; data={}
                b=json.dumps(data).encode(); self.send_response(status); self.send_header('Content-Type','application/json'); self.send_header('Content-Length',str(len(b))); self.end_headers(); self.wfile.write(b)
        self.server=HTTPServer(('127.0.0.1',0),Handler); self.thread=threading.Thread(target=self.server.serve_forever,daemon=True); self.thread.start()
    @property
    def port(self): return self.server.server_port
    def close(self): self.server.shutdown(); self.server.server_close(); self.thread.join()

class Core(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(); self.home=pathlib.Path(self.temp.name); self.api=LocalAPI(); t.private_dir(self.home/'data')
        t.atomic_json(self.home/'install.json',{'version':t.VERSION,'node':'/usr/bin/node','port':self.api.port}); t.atomic_json(self.home/'process.json',{'pid':12345})
        self.secret='b'*64; self.api.token=self.secret
    def tearDown(self): self.api.close(); self.temp.cleanup()
    def bind(self):
        with patch.object(t.secrets,'token_hex',return_value=self.secret): return t.bind(self.home,'kelvin','thread')
    def test_ready(self): self.assertEqual(t.health(self.home)['edition'],'oss')
    def test_wrong_pid(self):
        self.api.pid=456
        with self.assertRaises(t.SafeError): t.health(self.home)
    def test_enterprise_denied(self):
        self.api.edition='enterprise'
        with self.assertRaises(t.SafeError): t.health(self.home)
    def test_bind_and_peer(self):
        self.assertEqual(self.bind()['state'],'bound'); self.assertEqual(t.peer_call(self.home,'/api/internal/agents')['bots'][0]['id'],'research')
        self.assertEqual((self.home/'data'/'external-runtimes.json').stat().st_mode&0o777,0o600)
        self.assertNotIn(self.secret,(self.home/'binding.json').read_text())
    def test_archive_denied(self):
        self.api.archived=True
        with self.assertRaises(t.SafeError): self.bind()
    def test_wrong_thread(self):
        with self.assertRaises(t.SafeError): t.bind(self.home,'kelvin','other')
    def test_other_registration_preserved(self):
        f=self.home/'data'/'external-runtimes.json'; t.atomic_json(f,{'other':{'token':'c'*64,'threadId':'other'}})
        with self.assertRaises(t.SafeError): self.bind()
        self.assertIn('other',t.read_json(f))
    def test_failed_grant_rollback(self):
        self.api.token='a'*64
        with self.assertRaises(t.SafeError): self.bind()
        self.assertEqual(t.read_json(self.home/'data'/'external-runtimes.json'),{})
        self.assertFalse((self.home/'binding.json').exists())
    def test_revoke(self):
        self.bind(); t.revoke(self.home)
        with self.assertRaises(t.SafeError): t.bound(self.home)
        self.assertEqual(t.read_json(self.home/'data'/'external-runtimes.json'),{})
    def test_delegate_one_post(self):
        self.bind(); self.assertEqual(t.coordinate(self.home,['research','dev'],'Research public sources')['rootId'],'root-1')
        posts=[r for r in self.api.requests if r[0]=='POST']; self.assertEqual(len(posts),1); self.assertEqual(posts[0][3]['botIds'],['research','dev'])
    def test_no_retry_on_error(self):
        self.bind(); self.api.status=500
        with self.assertRaises(t.SafeError): t.coordinate(self.home,['dev'],'Review')
        self.assertEqual(len([r for r in self.api.requests if r[0]=='POST']),1)
    def test_no_unlisted_peer(self):
        self.bind()
        with self.assertRaises(t.SafeError): t.coordinate(self.home,['unknown'],'Review')
        self.assertFalse(any(r[0]=='POST' for r in self.api.requests))
    def test_invalid_requests(self):
        self.bind()
        for ids,msg in [(['dev','dev'],'x'),(['../bad'],'x'),(['dev'],' '),(['dev'],'x'*8001)]:
            with self.subTest(ids=ids), self.assertRaises(t.SafeError): t.coordinate(self.home,ids,msg)
        self.assertFalse(any(r[0]=='POST' for r in self.api.requests))
    def test_unsafe_permissions(self):
        self.bind(); (self.home/'data'/'external-runtimes.json').chmod(0o644)
        with self.assertRaises(t.SafeError): t.bound(self.home)
    def test_symlink(self):
        f=self.home/'binding.json'; target=self.home/'target'; t.atomic_json(target,{'x':1}); f.symlink_to(target)
        with self.assertRaises(t.SafeError): t.read_json(f)
    def test_no_environment_secret(self):
        with patch.dict(os.environ,{'OPENAI_API_KEY':'private','OMB_LAN':'1','OMB_CLOUD_ROLE':'home','NODE_OPTIONS':'--require bad','OMB_COMMS_TOKEN':'bad'}):
            env=t.env_for('/opt/node/bin/node',self.home,self.api.port)
        self.assertEqual(env['OMB_LAN'],'0'); self.assertEqual(env['OMB_LOOPBACK_TRUST'],'service'); self.assertEqual(env['OMB_TURNS_MAX_RUNNING'],'1')
        for k in ('OPENAI_API_KEY','OMB_CLOUD_ROLE','NODE_OPTIONS','OMB_COMMS_TOKEN'): self.assertNotIn(k,env)
    def test_occupied(self): self.assertTrue(t.occupied(self.api.port))
    def test_lock(self):
        with t.lock(self.home,'x'):
            with self.assertRaises(t.SafeError):
                with t.lock(self.home,'x'): pass
    def test_bad_tar_path(self):
        for x in ('../oops','/tmp/evil','enterprise/secret','a//b','a\\b','./x'):
            with self.assertRaises(t.SafeError): t.safe_member(x)

class Source(unittest.TestCase):
    def test_pinned_archive(self):
        m=t.manifest()
        with t.source_bundle(t.SOURCE,m) as bundle: self.assertEqual(t.digest(bundle),m['bundleSHA256'])
        self.assertIn('server/index.ts',m['files']); self.assertIn('server/drivers/agents-proxy.ts',m['files']); self.assertIn('NOTICE',m['files']); self.assertFalse(any(x.startswith('enterprise/') for x in m['files']))
    def test_extract_small_and_tamper(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=pathlib.Path(tmp); b=p/'src.tgz'; content=b'hello'
            with tarfile.open(b,'w:gz') as tar:
                i=tarfile.TarInfo('server/file.ts'); i.size=len(content); tar.addfile(i,io.BytesIO(content))
            m={'bundleSHA256':t.digest(b),'files':{'server/file.ts':hashlib.sha256(content).hexdigest()}}
            t.extract_source(b,p/'out',m); t.verify_source(p/'out',m)
            (p/'out/server/file.ts').write_bytes(b'tamper')
            with self.assertRaises(t.SafeError): t.verify_source(p/'out',m)

    def test_source_with_system_like_symlink_ancestor(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=pathlib.Path(tmp); real=p/'private'/'var'; real.mkdir(parents=True)
            alias=p/'var'; alias.symlink_to(real,target_is_directory=True)
            root=alias/'folders'/'out'; (root/'server').mkdir(parents=True)
            content=b'hello'; (root/'server/file.ts').write_bytes(content)
            m={'files':{'server/file.ts':hashlib.sha256(content).hexdigest()}}
            t.verify_source(root,m)
            (root/'server/file.ts').write_bytes(b'tampered')
            with self.assertRaises(t.SafeError): t.verify_source(root,m)

    def test_source_rejects_internal_and_root_symlinks_even_matching_hash(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=pathlib.Path(tmp); root=p/'out'; (root/'server').mkdir(parents=True)
            external=p/'external'; external.mkdir(); content=b'hello'
            (external/'file.ts').write_bytes(content)
            m={'files':{'server/file.ts':hashlib.sha256(content).hexdigest()}}
            leaf=root/'server/file.ts'; leaf.symlink_to(external/'file.ts')
            with self.assertRaises(t.SafeError): t.verify_source(root,m)
            leaf.unlink(); leaf.parent.rmdir(); leaf.parent.symlink_to(external,target_is_directory=True)
            with self.assertRaises(t.SafeError): t.verify_source(root,m)
            leaf.parent.unlink(); leaf.parent.mkdir(); leaf.write_bytes(content)
            t.verify_source(root,m)
            alias=p/'root-alias'; alias.symlink_to(root,target_is_directory=True)
            with self.assertRaises(t.SafeError): t.verify_source(alias,m)

if __name__=='__main__': unittest.main()
