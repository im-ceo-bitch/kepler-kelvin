"""Experimental, opt-in direct N.E.K.O. realtime transport for Intel.
No tools, memory, capture, or implicit provider fallback. Not a production service.
The existing native client connects to /live over authenticated TLS.
"""
from __future__ import annotations
import asyncio
import json
import ipaddress
import os
import re
import ssl
import stat
import struct
import uuid

from websockets.asyncio.server import serve
from relay import Gate, Relay, MAX_FRAME
from stage_upstream import KELVIN_PROMPT

ENDPOINT = 'wss://api.openai.com/v1/realtime'
MAX_SESSION_SECONDS = 1800
LANGUAGE_NAMES = {'ru':'Russian','en':'English','zh':'Chinese','ja':'Japanese','ko':'Korean','es':'Spanish','pt':'Portuguese'}


def private_secret(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, 'r', encoding='ascii') as f:
        s = os.fstat(f.fileno())
        if not stat.S_ISREG(s.st_mode) or s.st_uid != os.getuid() or s.st_mode & 0o077 or not 1 <= s.st_size <= 4096:
            raise ValueError('credential must be an owner-only regular file')
        value = f.read().strip()
    if not value or any(ord(c) < 33 or ord(c) > 126 for c in value):
        raise ValueError('invalid credential')
    return value


class SpeechWire:
    """Per-provider-response PCM16 24k -> native PCM16 48k, one speech ID.
    Upstream response ownership filters stale deltas; this layer retires the
    client playback ID even when speech begins during the buffered audio tail.
    """
    def __init__(self, emit):
        self.emit = emit
        self.id = None
        self.response = None
        self.resampler = None
        self.closed = True
        self.caption_started = False
        self.emotion_text = ""
        self.emotion_sent = False
        self.emotion_attempts = 0

    def begin(self, response):
        if self.response == response and self.id is not None:
            return
        if self.id:
            self.interrupt()
        import soxr
        self.id = uuid.uuid4().hex
        self.response = response
        self.resampler = soxr.ResampleStream(24000, 48000, 1, dtype='int16', quality='HQ')
        self.closed = False
        self.caption_started = False
        self.emotion_text = ""
        self.emotion_sent = False
        self.emotion_attempts = 0
        self.emit({'type':'focus_thinking','active':True})

    def _emit_pcm(self, pcm):
        for offset in range(0, len(pcm), 9600):
            self.emit({'type':'audio_chunk','speech_id':self.id}, pcm[offset:offset+9600])

    def audio(self, pcm):
        if self.closed:
            return
        if not isinstance(pcm,bytes) or not pcm or len(pcm)%2 or len(pcm)>192000:
            raise ValueError('invalid provider PCM')
        import numpy as np
        result = self.resampler.resample_chunk(np.frombuffer(pcm,dtype='<i2'),last=False)
        self._emit_pcm(result.astype('<i2',copy=False).tobytes())

    def caption(self, text, first):
        if not self.id or not isinstance(text,str) or not text:
            return
        if len(text.encode('utf-8'))>65536:
            raise ValueError('provider caption too large')
        self.emit({'type':'gemini_response','text':text,'turn_id':self.id,'isNewMessage':not self.caption_started or bool(first)})
        self.caption_started=True
        # Reuse N.E.K.O.'s local text heuristic on assistant output only.
        # It is a presentation hint, NOT model affect or vocal prosody analysis.
        # Keep bounded state and emit at most one non-neutral hint per response.
        self.emotion_text=(self.emotion_text+text)[-2048:]
        if self.emotion_text.rstrip().endswith(('.', '!', '?', '。', '！', '？')):
            self.emit_emotion()
        elif self.closed:
            self.emit_emotion()

    def emit_emotion(self):
        if self.emotion_sent or self.emotion_attempts>=4 or not self.id or not self.emotion_text.strip():return
        self.emotion_attempts+=1
        from upstream.emotion_heuristic import _infer_emotion_from_text
        label,score=_infer_emotion_from_text(self.emotion_text)
        if label in ('happy','sad','angry','surprised') and score>0:
            self.emit({'type':'emotion','emotion':label,'source':'neko_text_heuristic','turn_id':self.id})
            self.emotion_sent=True

    def finish(self):
        if self.closed:
            self.emit_emotion()
            return
        self.emit_emotion()
        import numpy as np
        self._emit_pcm(self.resampler.resample_chunk(np.empty(0,dtype='int16'),last=True).astype('<i2',copy=False).tobytes())
        self.resampler=None
        self.closed=True
        # Keep id until the next response or interruption: provider done != speaker drained.

    def interrupt(self):
        if self.id:
            self.emit({'type':'user_activity','interrupted_speech_id':self.id})
        self.resampler=None
        self.closed=True
        self.id=None
        self.response=None
        self.caption_started=False


class DirectProvider:
    """Uses the pinned upstream client, no alternate provider or tool fallback."""
    def __init__(self, key, model, voice, emit, *, allow_images=False):
        if not re.fullmatch(r'[A-Za-z0-9._-]{1,100}',model) or not re.fullmatch(r'[A-Za-z0-9_-]{1,40}',voice):
            raise ValueError('invalid provider configuration')
        self.key=key;self.model=model;self.voice=voice;self.emit=emit
        self.allow_images=allow_images; self.client=None;self.reader=None
        self.failed=asyncio.Event();self.speech=SpeechWire(emit);self.pending=bytearray();self.greeted=False

    async def start(self, language):
        from main_logic.omni_realtime_client import OmniRealtimeClient, TurnDetectionMode
        owner=self
        # These two narrowly scoped overrides are tied to the exact upstream
        # archive. They run at the original accepted-response and speech-start
        # boundaries, not at an independent competing WebSocket receive loop.
        class KelvinClient(OmniRealtimeClient):
            def _begin_response_lifecycle(self, response_id):
                super()._begin_response_lifecycle(response_id)
                owner.speech.begin(response_id)
            def _note_raw_speech_started_scope(self, item_id):
                super()._note_raw_speech_started_scope(item_id)
                owner.speech.interrupt()
                owner.emit({'type':'focus_thinking','active':False})

        prompt=KELVIN_PROMPT+' Default spoken language: '+LANGUAGE_NAMES[language]+'.'
        async def audio(data): self.speech.audio(data)
        async def caption(text,first): self.speech.caption(text,first)
        async def done(): self.speech.finish()
        async def transcript(text):
            if isinstance(text,str) and 0<len(text.encode('utf-8'))<=65536:
                self.emit({'type':'user_transcript','text':text})
            return True
        async def fail(*_): self.failed.set()
        self.client=KelvinClient(base_url=ENDPOINT,api_key=self.key,model=self.model,voice=self.voice,
            api_type='gpt',turn_detection_mode=TurnDetectionMode.SERVER_VAD,
            on_audio_delta=audio,on_audio_done=done,on_response_done=done,
            on_output_transcript=caption,on_text_delta=caption,on_input_transcript=transcript,
            on_connection_error=fail,on_silence_timeout=fail,noise_reduction_enabled=False,
            on_tool_call=None,tool_definitions=[])
        await asyncio.wait_for(self.client.connect(prompt),timeout=9)
        # Exact upstream session.update acknowledgement; send no microphone
        # frames before the provider confirms the persona. Upstream has one reader.
        ack=self.client.expect_session_update_ack(prompt)
        self.reader=asyncio.create_task(self.client.handle_messages())
        self.reader.add_done_callback(lambda _:self.failed.set())
        try:
            await asyncio.wait_for(ack,timeout=10)
        finally:
            self.client.discard_session_update_ack(ack)
        if self.failed.is_set():raise RuntimeError('provider unavailable')

    async def pcm(self, data, rate):
        if rate!=16000:raise ValueError('direct native mode requires 16 kHz PCM')
        # The pinned upstream distinguishes 480-sample 48k frames by length.
        # Reblock native 16k capture to 512 samples to avoid that heuristic.
        self.pending.extend(data)
        while len(self.pending)>=1024:
            chunk=bytes(self.pending[:1024]);del self.pending[:1024]
            await self.client.stream_audio(chunk,raise_on_error=True)

    async def text(self,text):
        if not text.strip() or len(text)>8000:raise ValueError('invalid text')
        await self.client.submit_external_text_turn(text,turn_id=uuid.uuid4().hex)

    async def greeting(self):
        if self.greeted:return
        self.greeted=True
        # The original proactive guard skips greeting if the user has already started speaking.
        await self.client.prompt_ephemeral('Briefly greet the user as Kelvin, then listen.',vision_allowed=lambda:False)

    async def image(self,data,source,rid):
        # No vision-model fallback (which could silently contact a different service).
        if not self.allow_images or not self.client._supports_native_image:raise ValueError('native vision unavailable')
        result=await self.client.stream_image(data,source=source,request_id=rid,cache_latest=False)
        if not result.accepted:raise RuntimeError('image not accepted')

    async def close(self):
        self.pending.clear()
        if self.client:
            try:
                self.client.block_raw_visual_delivery()
                self.client.discard_cached_visual_context()
                await asyncio.wait_for(self.client.close(),timeout=5)
            finally:
                if self.reader:
                    self.reader.cancel()
                    await asyncio.gather(self.reader,return_exceptions=True)
        self.key=''


class DirectSession:
    def __init__(self, ws, factory, *, allow_images=False):
        self.ws=ws;self.gate=Gate(allow_images);self.factory=factory
        self.provider=None;self.queue=asyncio.Queue(maxsize=128);self.closed=False
        self.retired=set()

    def emit(self, fields, audio=None):
        if self.closed:return
        if fields.get('type')=='user_activity':
            self.retired.add(fields.get('interrupted_speech_id'))
            if len(self.retired)>1024:raise RuntimeError('session response limit')
        if self.queue.full():raise RuntimeError('native output queue overloaded')
        self.queue.put_nowait((fields,audio))

    async def writer(self):
        playback_end=0.0;last_id=None
        while True:
            fields,audio=await self.queue.get()
            if fields.get('type')=='emotion' and fields.get('turn_id') in self.retired:continue
            if audio is not None:
                sid=fields.get('speech_id');now=asyncio.get_running_loop().time()
                if sid in self.retired:continue
                if sid!=last_id:playback_end=now;last_id=sid
                # Keep native playback at most ~0.5 seconds ahead, rather than
                # dumping a provider burst into the AVAudioEngine queue.
                while playback_end-now>.5 and sid not in self.retired:
                    await asyncio.sleep(min(.05,playback_end-now-.5));now=asyncio.get_running_loop().time()
                if sid in self.retired:continue
                playback_end=max(now,playback_end)+len(audio)/96000

            msg=self.gate.server(json.dumps(fields,ensure_ascii=False))
            if msg is not None:
                await asyncio.wait_for(self.ws.send(msg),timeout=5)
            if audio is not None:
                await asyncio.wait_for(self.ws.send(self.gate.server(audio)),timeout=5)

    async def run(self):
        writer=asyncio.create_task(self.writer());reader=None
        try:
            async with asyncio.timeout(MAX_SESSION_SECONDS):
                reader=asyncio.create_task(self.read())
                done,_=await asyncio.wait([reader,writer],return_when=asyncio.FIRST_COMPLETED)
                for task in done:task.result()
        finally:
            self.closed=True
            for task in (reader,writer):
                if task:task.cancel()
            await asyncio.gather(*(t for t in (reader,writer) if t),return_exceptions=True)
            if self.provider:await self.provider.close()

    async def read(self):
        # Limit unauthenticated-to-provider idle time; authenticated native
        # connection also expires if heartbeat stops.
        while not self.closed:
            receive=asyncio.create_task(self.ws.recv())
            failure=asyncio.create_task(self.provider.failed.wait()) if self.provider else None
            try:
                done,_=await asyncio.wait([receive]+([failure] if failure else []),timeout=40,return_when=asyncio.FIRST_COMPLETED)
                if not done or (failure and failure in done):raise RuntimeError('live transport stopped')
                raw=receive.result()
            finally:
                for t in (receive,failure):
                    if t:t.cancel()
                await asyncio.gather(*(t for t in (receive,failure) if t),return_exceptions=True)
            frame=self.gate.client(raw)
            if isinstance(frame,bytes):
                rate=struct.unpack_from('<I',frame,4)[0]
                await asyncio.wait_for(self.provider.pcm(frame[8:],rate),timeout=5)
                continue
            data=json.loads(frame);action=data['action']
            if action=='start_session':
                if data['input_type']!='audio':raise ValueError('direct mode is audio only')
                self.emit({'type':'session_preparing','input_mode':'audio'})
                self.provider=self.factory(self.emit)
                await self.provider.start(data['language'])
                self.emit({'type':'session_started','input_mode':'audio'})
                # Wait for the writer to set ready and transmit before processing client media.
                while not self.gate.ready:await asyncio.sleep(.001)
            elif action=='end_session':return
            elif action=='voice_input_control':
                # No resume after revocation: remove provider buffer and close transport.
                if self.provider and not self.gate.lease:return
            elif action=='ping':self.emit({'type':'pong'})
            elif action=='greeting_check':await asyncio.wait_for(self.provider.greeting(),timeout=15)
            elif action=='stream_data':
                if data['input_type']=='text':await asyncio.wait_for(self.provider.text(data['data']),timeout=15)
                else:await asyncio.wait_for(self.provider.image(data['data'],data['input_type'],data['request_id']),timeout=10)
            # Playback notifications are accepted by Gate but never delegated as tools.


class DirectRelay(Relay):
    def __init__(self,token,factory,allow_images=False):
        super().__init__(token,'Kelvin',allow_images=allow_images)
        self.factory=factory
    async def handler(self,ws):
        if self.active:await ws.close(1008,'busy');return
        self.active=True
        try:
            await DirectSession(ws,self.factory,allow_images=self.allow_images).run()
        except Exception:
            await ws.close(1011,'live session stopped')
        finally:self.active=False


async def serve_direct(args):
    # Use separate, explicit credentials; never inspect existing Kelvin or OpenClaw keys.
    ip=ipaddress.ip_address(args.bind)
    if not isinstance(ip,ipaddress.IPv4Address) or not (ip.is_loopback or (ip.is_private and not ip.is_unspecified and not ip.is_link_local)):
        raise ValueError('explicit private IPv4 bind required')
    token=private_secret(args.token_file);key=private_secret(args.provider_key_file)
    if not 1024<=args.port<=65535 or args.port in {18789,*range(48911,48920)}:raise ValueError('port conflict')
    provider=DirectProvider
    if args.provider=='gemini':
        from gemini_direct import GeminiProvider
        provider=GeminiProvider
    relay=DirectRelay(token,lambda emit:provider(key,args.model,args.voice,emit,allow_images=args.allow_images),args.allow_images)
    ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);ctx.minimum_version=ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(args.cert,args.private_key)
    async with serve(relay.handler,args.bind,args.port,ssl=ctx,process_request=relay.authorize,max_size=MAX_FRAME,max_queue=8,compression=None,open_timeout=10,close_timeout=2):
        await asyncio.Future()
