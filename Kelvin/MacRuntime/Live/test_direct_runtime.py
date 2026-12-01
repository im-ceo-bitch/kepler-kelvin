import asyncio
import json
import os
import struct
import tempfile
import unittest
from pathlib import Path
from websockets.asyncio.client import connect
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed, InvalidStatus
from direct_runtime import DirectRelay, SpeechWire, private_secret
from test_relay import TOKEN, lease, start, obj

class SpeechTests(unittest.TestCase):
    def test_rate_and_stream_tail(self):
        out=[];s=SpeechWire(lambda *v:out.append(v));s.begin('r1')
        pcm=struct.pack('<h',1000)*24000
        for i in range(0,len(pcm),960):s.audio(pcm[i:i+960])
        s.finish();s.finish()
        frames=[a for a in out if len(a)==2]
        self.assertEqual(sum(len(a[1]) for a in frames),96000)
        self.assertEqual(len({a[0]['speech_id'] for a in frames}),1)
        s.caption('after audio done',True)
        self.assertEqual(out[-1][0]['text'],'after audio done')
        sid=s.id;s.interrupt();self.assertEqual(out[-1][0]['interrupted_speech_id'],sid)
        n=len(out);s.audio(pcm);self.assertEqual(n,len(out))
        s.begin('r2');self.assertNotEqual(sid,s.id)
    def test_duplicate_start_and_new_response_retire_tail(self):
        out=[];s=SpeechWire(lambda *v:out.append(v));s.begin('a');sid=s.id;s.begin('a');self.assertEqual(s.id,sid)
        s.finish();s.begin('b');self.assertTrue(any(a[0].get('interrupted_speech_id')==sid for a in out))
    def test_secret_permissions(self):
        with tempfile.TemporaryDirectory() as t:
            p=Path(t)/'key';p.write_text('dummy-secret');p.chmod(0o600);self.assertEqual(private_secret(p),'dummy-secret')
            p.chmod(0o644)
            with self.assertRaises(ValueError):private_secret(p)
            q=Path(t)/'link';q.symlink_to(p)
            with self.assertRaises(OSError):private_secret(q)

class FakeProvider:
    def __init__(self,emit):
        self.emit=emit;self.failed=asyncio.Event();self.calls=[];self.closed=asyncio.Event()
    async def start(self,lang):self.calls.append(('start',lang))
    async def pcm(self,data,rate):self.calls.append(('pcm',data,rate))
    async def text(self,text):self.calls.append(('text',text));self.emit({'type':'gemini_response','text':'ok','turn_id':'id','isNewMessage':True})
    async def greeting(self):self.calls.append(('greeting',));self.emit({'type':'audio_chunk','speech_id':'g'},b'\x01\x00'*32)
    async def image(self,*args):self.calls.append(('image',*args))
    async def close(self):self.closed.set()

class SessionTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.providers=[]
        def create(emit):p=FakeProvider(emit);self.providers.append(p);return p
        self.relay=DirectRelay(TOKEN,create)
        self.server=await serve(self.relay.handler,'127.0.0.1',0,process_request=self.relay.authorize)
        self.url=f'ws://127.0.0.1:{self.server.sockets[0].getsockname()[1]}/live'
    async def asyncTearDown(self):self.server.close();await self.server.wait_closed()
    def socket(self):return connect(self.url,proxy=None,additional_headers={'Authorization':'Bearer '+TOKEN})
    async def open(self,ws):
        await ws.send(lease());await ws.send(start())
        self.assertEqual(json.loads(await ws.recv())['type'],'session_preparing')
        self.assertEqual(json.loads(await ws.recv())['type'],'session_started')
    async def test_voice_text_and_revocation(self):
        async with self.socket() as ws:
            await self.open(ws);p=self.providers[0]
            await ws.send(b'NEKO'+struct.pack('<I',16000)+b'\x01\x00'*512)
            await ws.send(obj(action='greeting_check'));self.assertEqual(json.loads(await ws.recv())['speech_id'],'g');self.assertEqual(len(await ws.recv()),64)
            await ws.send(obj(action='stream_data',input_type='text',data='hello',request_id='r'));self.assertEqual(json.loads(await ws.recv())['text'],'ok')
            self.assertIn(('pcm',b'\x01\x00'*512,16000),p.calls)
            await ws.send(obj(action='voice_input_control',event='lease_sync',engaged=False,owner='none',hard_muted=True,focus_suppressed=False,lease_generation=2))
            await asyncio.wait_for(p.closed.wait(),2);await ws.wait_closed()
    async def test_auth_and_single_owner(self):
        with self.assertRaises(InvalidStatus):
            async with connect(self.url,proxy=None):pass
        async with self.socket() as ws:
            await self.open(ws)
            with self.assertRaises(InvalidStatus):
                async with self.socket():pass
    async def test_provider_failure(self):
        async with self.socket() as ws:
            await self.open(ws);p=self.providers[0];p.failed.set()
            await asyncio.wait_for(p.closed.wait(),2);await ws.wait_closed()
    async def test_no_images_without_consent(self):
        async with self.socket() as ws:
            await self.open(ws);p=self.providers[0]
            await ws.send(obj(action='stream_data',input_type='camera',data='data:image/jpeg;base64,/9j/2Q==',request_id='x'))
            await asyncio.wait_for(p.closed.wait(),2);self.assertFalse(any(c[0]=='image' for c in p.calls))
    async def test_retired_audio_is_not_sent(self):
        async with self.socket() as ws:
            await self.open(ws);p=self.providers[0]
            p.emit({'type':'audio_chunk','speech_id':'old'},b'12');p.emit({'type':'user_activity','interrupted_speech_id':'old'})
            p.emit({'type':'audio_chunk','speech_id':'new'},b'34')
            self.assertEqual(json.loads(await ws.recv())['type'],'user_activity')
            self.assertEqual(json.loads(await ws.recv())['speech_id'],'new');self.assertEqual(await ws.recv(),b'34')

if __name__=='__main__':unittest.main()
