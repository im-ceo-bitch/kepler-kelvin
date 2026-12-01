import asyncio
import json
import ssl
import subprocess
import tempfile
import unittest
from pathlib import Path
from websockets.asyncio.server import serve
from websockets.asyncio.client import connect
from websockets.exceptions import InvalidStatus
from relay import Gate, Relay

def obj(**fields): return json.dumps(fields)
def lease(gen=1): return obj(action='voice_input_control',event='lease_sync',engaged=True,owner='core',hard_muted=False,focus_suppressed=False,lease_generation=gen)
def start(): return obj(action='start_session',input_type='audio',language='ru')
def ready(): return obj(type='session_started',input_mode='audio')
PCM=b'NEKO\x80\x3e\x00\x00\x01\x00'
TOKEN='a'*43
class GateTests(unittest.TestCase):
    def gate(self):
        g=Gate();g.client(lease());g.client(start());g.server(ready());return g
    def test_pcm(self):
        g=Gate()
        with self.assertRaises(ValueError): g.client(PCM)
        g=self.gate();self.assertEqual(g.client(PCM),PCM)
        for bad in (b'NOPE'+PCM[4:],PCM+b'\x00',PCM[:8]+bytes(3842)):
            with self.assertRaises(ValueError):g.client(bad)
    def test_lease(self):
        g=Gate();g.client(lease())
        with self.assertRaises(ValueError):g.client(lease())
        g.client(start())
        with self.assertRaises(ValueError):g.client(PCM)
        g.server(ready());g.client(obj(action='voice_input_control',event='lease_sync',engaged=False,owner='none',hard_muted=True,focus_suppressed=False,lease_generation=2))
        with self.assertRaises(ValueError):g.client(PCM)
    def test_filter(self):
        g=self.gate();self.assertIsNone(g.server(obj(type='request_screenshot')))
        self.assertIsNone(g.server(obj(type='agent_task_update',command='run')))
        self.assertNotIn('secret',g.server(obj(type='status',message=obj(code='AUTH_FAILED',details='secret'))))
        with self.assertRaises(ValueError):g.client(obj(action='telemetry'))
        with self.assertRaises(ValueError):g.client(obj(action='stream_data',input_type='camera',data='data:image/jpeg;base64,/9j/2Q==',request_id='x'))
    def test_images_opt_in(self):
        g=Gate(True);g.client(lease());g.client(start());g.server(ready())
        self.assertIn('camera',g.client(obj(action='stream_data',input_type='camera',data='data:image/jpeg;base64,/9j/2Q==',request_id='x')))
    def test_pinned_languages(self):
        for lang in ('uz','tr'):
            g=Gate();g.client(lease())
            with self.assertRaises(ValueError):g.client(obj(action='start_session',input_type='audio',language=lang))
        g=Gate();g.client(lease());g.client(start())
    def test_visual_rate(self):
        g=Gate(True);g.client(lease());g.client(start());g.server(ready())
        frame=obj(action='stream_data',input_type='camera',data='data:image/jpeg;base64,/9j/2Q==',request_id='x')
        g.client(frame);self.assertTrue(g.visual_sent)
        with self.assertRaises(ValueError):g.client(frame)
        g.last_visual-=2;g.client(frame)
    def test_audio_pair(self):
        g=self.gate()
        with self.assertRaises(ValueError):g.server(b'12')
        g.server(obj(type='audio_chunk',speech_id='a'));self.assertEqual(g.server(b'12'),b'12')
    def test_invalid_auth_configuration(self):
        with self.assertRaises(ValueError):Relay('short','Kelvin')
        with self.assertRaises(ValueError):Relay(TOKEN,'../unsafe')
class RelayTLS(unittest.IsolatedAsyncioTestCase):
    async def test_visual_revocation_on_disconnect(self):
        received=asyncio.Event(); visual=asyncio.Event()
        async def fake(ws):
            await ws.recv();await ws.recv();await ws.send(ready())
            self.assertEqual(json.loads(await ws.recv())['input_type'],'screen');visual.set()
            self.assertEqual(json.loads(await ws.recv())['action'],'screen_share_stopped')
            received.set()
            await ws.wait_closed()
        async with serve(fake,'127.0.0.1',0) as upstream:
            relay=Relay(TOKEN,'Kelvin',upstream.sockets[0].getsockname()[1],allow_images=True)
            async with serve(relay.handler,'127.0.0.1',0,process_request=relay.authorize) as server:
                url=f'ws://127.0.0.1:{server.sockets[0].getsockname()[1]}/live'
                async with connect(url,proxy=None,additional_headers={'Authorization':'Bearer '+TOKEN}) as ws:
                    await ws.send(lease());await ws.send(start());await ws.recv()
                    await ws.send(obj(action='stream_data',input_type='screen',data='data:image/jpeg;base64,/9j/2Q==',request_id='x'))
                    # Close only after the upstream has received the visual frame.
                    await asyncio.wait_for(visual.wait(),timeout=3)
                await asyncio.wait_for(received.wait(),timeout=3)
    async def test_tls_auth_session_and_audio(self):
        # A synthetic upstream tests relay transport, NOT N.E.K.O. provider behavior.
        async def fake(ws):
            self.assertEqual(json.loads(await ws.recv())['action'],'voice_input_control')
            self.assertEqual(json.loads(await ws.recv())['action'],'start_session')
            await ws.send(ready());self.assertEqual(await ws.recv(),PCM)
            await ws.send(obj(type='request_screenshot'));await ws.send(obj(type='audio_chunk',speech_id='1'));await ws.send(b'12')
            await ws.wait_closed()
        with tempfile.TemporaryDirectory() as temp:
            cert=Path(temp)/'cert.pem';key=Path(temp)/'key.pem'
            subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-keyout',str(key),'-out',str(cert),'-days','1','-subj','/CN=localhost','-addext','subjectAltName=IP:127.0.0.1'],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            server_tls=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);server_tls.load_cert_chain(cert,key)
            client_tls=ssl.create_default_context(cafile=str(cert))
            async with serve(fake,'127.0.0.1',0) as upstream:
                r=Relay(TOKEN,'Kelvin',upstream.sockets[0].getsockname()[1]);
                async with serve(r.handler,'127.0.0.1',0,ssl=server_tls,process_request=r.authorize) as server:
                    url=f'wss://127.0.0.1:{server.sockets[0].getsockname()[1]}/live'
                    with self.assertRaises(InvalidStatus):
                        async with connect(url,ssl=client_tls,proxy=None):pass
                    async with connect(url,ssl=client_tls,proxy=None,additional_headers={'Authorization':'Bearer '+TOKEN}) as ws:
                        await ws.send(lease());await ws.send(start());self.assertEqual(json.loads(await ws.recv())['type'],'session_started')
                        with self.assertRaises(InvalidStatus):
                            async with connect(url,ssl=client_tls,proxy=None,additional_headers={'Authorization':'Bearer '+TOKEN}):pass
                        await ws.send(PCM);self.assertEqual(json.loads(await ws.recv())['type'],'audio_chunk');self.assertEqual(await ws.recv(),b'12')
if __name__=='__main__': unittest.main()
