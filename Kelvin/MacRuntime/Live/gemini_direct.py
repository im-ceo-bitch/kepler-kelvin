"""Gemini Live wire adapter: no Google SDK, credentials in header, verified TLS.
Shares the pinned N.E.K.O.-compatible gate and PCM output path; no cloud tools.
"""
import asyncio
import base64
import json
import re
import ssl
import uuid
import certifi
from websockets.asyncio.client import connect
from direct_runtime import SpeechWire, LANGUAGE_NAMES
from stage_upstream import KELVIN_PROMPT

ENDPOINT='wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent'

class NoRedirect(connect):
    def process_redirect(self, exc):
        return exc

class GeminiProvider:
    def __init__(self,key,model,voice,emit,*,allow_images=False):
        if not re.fullmatch(r'gemini-[A-Za-z0-9._-]{1,93}',model) or not re.fullmatch(r'[A-Za-z0-9_-]{1,40}',voice):
            raise ValueError('invalid Gemini configuration')
        self.key=key; self.model=model; self.voice=voice; self.emit=emit
        self.allow_images=allow_images; self.ws=None; self.reader=None
        self.failed=asyncio.Event(); self.speech=SpeechWire(emit); self.greeted=False
        self.turn=None; self.interrupted=False; self.received_audio=False; self.send_lock=asyncio.Lock()

    async def dial(self):
        tls=ssl.create_default_context(cafile=certifi.where());tls.minimum_version=ssl.TLSVersion.TLSv1_2
        return await NoRedirect(ENDPOINT,ssl=tls,additional_headers={'x-goog-api-key':self.key},proxy=None,compression=None,max_size=2_000_000,max_queue=8,open_timeout=10,close_timeout=2)

    async def send(self,obj):
        async with self.send_lock:
            await asyncio.wait_for(self.ws.send(json.dumps(obj,separators=(',',':'),ensure_ascii=False)),5)

    @staticmethod
    def decode(raw):
        if len(raw)>2_000_000:raise ValueError('oversize Gemini frame')
        obj=json.loads(raw)
        if not isinstance(obj,dict) or 'error' in obj:raise ValueError('Gemini protocol error')
        return obj

    async def start(self,language):
        self.ws=await self.dial()
        await self.send({'setup':{'model':'models/'+self.model,'generationConfig':{'responseModalities':['AUDIO'],'speechConfig':{'voiceConfig':{'prebuiltVoiceConfig':{'voiceName':self.voice}}}},'systemInstruction':{'parts':[{'text':KELVIN_PROMPT+' Default spoken language: '+LANGUAGE_NAMES[language]+'.'}]},'inputAudioTranscription':{},'outputAudioTranscription':{},'realtimeInputConfig':{'activityHandling':'START_OF_ACTIVITY_INTERRUPTS'}}})
        ack=self.decode(await asyncio.wait_for(self.ws.recv(),10))
        if not isinstance(ack.get('setupComplete'),dict):raise ValueError('Gemini setup not acknowledged')
        self.reader=asyncio.create_task(self.read());self.reader.add_done_callback(lambda _:self.failed.set())

    async def read(self):
        try:
            async for raw in self.ws:
                self.consume(self.decode(raw))
        except asyncio.CancelledError:raise
        except Exception:pass # No upstream body, keys or transcript in logs.
        finally:self.failed.set()

    def begin(self):
        if self.turn is None:
            self.turn=uuid.uuid4().hex;self.speech.begin(self.turn)

    def consume(self,obj):
        if 'toolCall' in obj or 'goAway' in obj:raise ValueError('session ended or unsupported tool')
        s=obj.get('serverContent',{})
        if not isinstance(s,dict):raise ValueError('invalid serverContent')
        if s.get('interrupted') is True:
            self.speech.interrupt();self.interrupted=True;self.emit({'type':'focus_thinking','active':False})
        t=s.get('inputTranscription',{})
        if isinstance(t,dict) and isinstance(t.get('text'),str) and 0<len(t['text'].encode('utf-8'))<=65536:
            self.emit({'type':'user_transcript','text':t['text']})
        if not self.interrupted:
            for part in s.get('modelTurn',{}).get('parts',[]):
                if part.get('thought') is True:continue
                blob=part.get('inlineData')
                if blob is not None:
                    if blob.get('mimeType') not in ('audio/pcm;rate=24000','audio/pcm;rate=24000;channels=1'):raise ValueError('unexpected audio format')
                    pcm=base64.b64decode(blob['data'],validate=True)
                    self.begin();self.speech.audio(pcm)
            t=s.get('outputTranscription',{})
            if isinstance(t,dict) and isinstance(t.get('text'),str) and t['text']:
                self.begin();self.speech.caption(t['text'],False)
        if s.get('turnComplete') is True:
            if not self.interrupted:self.speech.finish()
            self.turn=None;self.interrupted=False;self.emit({'type':'focus_thinking','active':False})

    async def pcm(self,data,rate):
        if rate!=16000 or not data or len(data)%2 or len(data)>3840:raise ValueError('invalid microphone PCM')
        self.received_audio=True
        await self.send({'realtimeInput':{'audio':{'mimeType':'audio/pcm;rate=16000','data':base64.b64encode(data).decode('ascii')}}})

    async def text(self,text):
        if not text.strip() or len(text.encode('utf-8'))>8000:raise ValueError('invalid text')
        await self.send({'realtimeInput':{'text':text}})

    async def greeting(self):
        if self.greeted:return
        self.greeted=True
        if not self.received_audio:await self.text('Briefly greet the user as Kelvin, then listen.')

    async def image(self,data,source,rid):
        if not self.allow_images or source not in ('camera','screen','user_image') or not data.startswith('data:image/jpeg;base64,'):raise ValueError('image not authorized')
        encoded=data.split(',',1)[1];pic=base64.b64decode(encoded,validate=True)
        if not 4<=len(pic)<=1_400_000 or not pic.startswith(b'\xff\xd8') or not pic.endswith(b'\xff\xd9'):raise ValueError('invalid JPEG')
        await self.send({'realtimeInput':{'video':{'mimeType':'image/jpeg','data':encoded}}})

    async def close(self):
        if self.reader:
            self.reader.cancel();await asyncio.gather(self.reader,return_exceptions=True)
        try:
            if self.ws:await asyncio.wait_for(self.ws.close(),5)
        finally:self.key='';self.ws=None
