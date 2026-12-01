import asyncio
import base64
import json
import struct
import unittest
from unittest.mock import patch
from websockets.asyncio.client import connect
from websockets.asyncio.server import serve
from gemini_direct import GeminiProvider, NoRedirect, ENDPOINT

class GeminiTests(unittest.IsolatedAsyncioTestCase):
    async def test_full_contract(self):
        got=[]; events=[]; completed=asyncio.Event(); release=asyncio.Event(); stopped=asyncio.Event()
        async def fake(ws):
            setup=json.loads(await ws.recv())['setup'];self.assertEqual(setup['model'],'models/gemini-test');self.assertNotIn('tools',setup);self.assertIn('Kelvin',setup['systemInstruction']['parts'][0]['text']);self.assertEqual(setup['generationConfig']['responseModalities'],['AUDIO'])
            await ws.send('{"setupComplete":{}}')
            for _ in range(3):got.append(json.loads(await ws.recv()))
            pcm=base64.b64encode(struct.pack('<h',1000)*2400).decode()
            await ws.send(json.dumps({'serverContent':{'inputTranscription':{'text':'Проверь'},'modelTurn':{'parts':[{'inlineData':{'mimeType':'audio/pcm;rate=24000','data':pcm}},{'thought':True,'text':'private thinking'}]},'outputTranscription':{'text':'Привет'},'turnComplete':True}}))
            completed.set();await release.wait()
            await ws.send(json.dumps({'serverContent':{'interrupted':True,'modelTurn':{'parts':[{'inlineData':{'mimeType':'audio/pcm;rate=24000','data':pcm}}]},'turnComplete':True}}))
            await ws.send(json.dumps({'serverContent':{'modelTurn':{'parts':[{'inlineData':{'mimeType':'audio/pcm;rate=24000','data':pcm}}]},'turnComplete':True}}))
            await stopped.wait()
        async with serve(fake,'127.0.0.1',0) as server:
            p=GeminiProvider('dummy','gemini-test','Kore',lambda *v:events.append(v),allow_images=True)
            async def local():return await connect(f'ws://127.0.0.1:{server.sockets[0].getsockname()[1]}',proxy=None)
            try:
                with patch.object(p,'dial',local):await p.start('ru')
                await p.pcm(b'\x01\x00'*320,16000);await p.text('test');await p.image('data:image/jpeg;base64,/9j/2Q==','camera','r')
                await asyncio.wait_for(completed.wait(),2)
                for _ in range(100):
                    if p.speech.closed and p.speech.id:break
                    await asyncio.sleep(.01)
                self.assertEqual(len(base64.b64decode(got[0]['realtimeInput']['audio']['data'])),640)
                self.assertEqual(got[1]['realtimeInput']['text'],'test');self.assertEqual(got[2]['realtimeInput']['video']['mimeType'],'image/jpeg')
                self.assertEqual(sum(len(e[1]) for e in events if len(e)==2),9600)
                self.assertTrue(any(e[0].get('text')=='Привет' for e in events));self.assertTrue(any(e[0].get('text')=='Проверь' for e in events));self.assertFalse(any(e[0].get('text')=='private thinking' for e in events))
                old=p.speech.id;release.set()
                for _ in range(100):
                    if p.speech.id and p.speech.id!=old and p.speech.closed:break
                    await asyncio.sleep(.01)
                self.assertEqual(sum(len(e[1]) for e in events if len(e)==2),19200)
                self.assertTrue(any(e[0].get('interrupted_speech_id')==old for e in events))
            finally:release.set();stopped.set();await p.close()
    async def test_invalid_audio_and_no_images(self):
        p=GeminiProvider('dummy','gemini-test','Kore',lambda *v:None)
        for data,rate in [(b'1',16000),(b'12',24000),(b'12'*2000,16000)]:
            with self.assertRaises(ValueError):await p.pcm(data,rate)
        with self.assertRaises(ValueError):await p.image('data:image/jpeg;base64,/9j/2Q==','camera','r')
        with self.assertRaises(ValueError):p.consume({'toolCall':{}})
        with self.assertRaises(ValueError):p.consume({'goAway':{}})
        with self.assertRaises(ValueError):p.consume({'serverContent':{'modelTurn':{'parts':[{'inlineData':{'mimeType':'text/plain','data':'eA=='}}]}}})
    async def test_setup_required_and_no_key_in_url(self):
        self.assertTrue(ENDPOINT.startswith('wss://generativelanguage.googleapis.com/'));self.assertNotIn('?',ENDPOINT)
        e=RuntimeError('redirect');self.assertIs(NoRedirect(ENDPOINT).process_redirect(e),e)
        async def fake(ws):await ws.recv();await ws.send('{}')
        async with serve(fake,'127.0.0.1',0) as server:
            p=GeminiProvider('dummy','gemini-test','Kore',lambda *v:None)
            async def local():return await connect(f'ws://127.0.0.1:{server.sockets[0].getsockname()[1]}',proxy=None)
            try:
                with patch.object(p,'dial',local):
                    with self.assertRaises(ValueError):await p.start('ru')
            finally:await p.close()

if __name__=='__main__':unittest.main()
