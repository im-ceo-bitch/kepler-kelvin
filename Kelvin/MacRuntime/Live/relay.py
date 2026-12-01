"""Opt-in single-session TLS relay for the pinned N.E.K.O. wire protocol.

Not a sandbox for upstream. Never expose upstream's own HTTP or WS routes.
Run only against an independently configured, trusted, isolated instance.
No tool execution, files, credentials, server-triggered capture or plugin API.
"""
import argparse
import asyncio
import hmac
import json
import math
import os
import re
import ssl
import stat
import time
from pathlib import Path
from urllib.parse import quote
from websockets.asyncio.client import connect
from websockets.asyncio.server import serve
from websockets.http11 import Response
from websockets.datastructures import Headers
from upstream.audio_wire import _decode_binary_audio_frame

MAX_FRAME = 2_000_000
MAX_IMAGE = 1_400_000  # base64 + JSON must fit MAX_FRAME
SERVER_FIELDS = {
    'session_preparing': ('input_mode',), 'session_started': ('input_mode',),
    'session_failed': ('input_mode',), 'session_ended_by_server': ('input_mode',),
    'auto_close_mic': ('reason_code',), 'catgirl_switched': (), 'pong': (),
    'gemini_response': ('text','isNewMessage','turn_id','request_id'),
    'audio_chunk': ('speech_id',), 'user_activity': ('interrupted_speech_id',),
    'user_transcript': ('text','transcript','turn_id'),
    'response_discarded': ('request_id','will_retry'), 'expression': ('message',),
    'emotion': ('emotion','confidence','source','turn_id'),
    'focus_state': ('active',), 'focus_thinking': ('active',), 'status': ('message',),
}
LANG = {'ru','en','zh','ja','ko','es','pt'}

def json_obj(raw):
    if not isinstance(raw,str) or len(raw.encode('utf-8')) > MAX_FRAME:
        raise ValueError('invalid frame')
    obj=json.loads(raw)
    if not isinstance(obj,dict): raise ValueError('invalid JSON object')
    return obj

def bounded_string(v, limit):
    return isinstance(v,str) and 0 < len(v.encode('utf-8')) <= limit

class Gate:
    def __init__(self, allow_images=False):
        self.allow_images=allow_images; self.generation=0; self.lease=False
        self.mode=None; self.ready=False; self.closed=False; self.header=False
        self.visual_sent=False; self.last_visual=None
    def client(self, raw):
        if self.closed: raise ValueError('closed')
        if isinstance(raw,bytes):
            if self.mode!='audio' or not self.ready or not self.lease: raise ValueError('no lease')
            _decode_binary_audio_frame(raw)
            return raw
        d=json_obj(raw); a=d.get('action'); allowed={}
        if a=='voice_input_control':
            gen=d.get('lease_generation'); engaged=d.get('engaged'); muted=d.get('hard_muted')
            if d.get('event')!='lease_sync' or type(gen) is not int or gen<=self.generation or gen>2**31 or type(engaged) is not bool or type(muted) is not bool or d.get('focus_suppressed') is not False or d.get('owner')!=('core' if engaged else 'none') or engaged==muted: raise ValueError('invalid lease')
            self.generation=gen; self.lease=engaged
            allowed={k:d[k] for k in ('event','lease_generation','engaged','hard_muted','focus_suppressed','owner')}
        elif a=='start_session':
            mode=d.get('input_type'); lang=d.get('language','ru')
            if self.mode is not None or mode not in ('audio','text') or lang not in LANG or (mode=='audio' and not self.lease): raise ValueError('invalid start')
            self.mode=mode; allowed={'input_type':mode,'new_session':False,'language':lang}
        elif a=='stream_data':
            typ=d.get('input_type'); data=d.get('data'); rid=d.get('request_id')
            if not self.ready or not bounded_string(rid,256): raise ValueError('not ready')
            if typ=='text' and bounded_string(data,65536): pass
            elif typ in ('camera','screen','user_image') and self.mode=='audio' and self.allow_images and bounded_string(data,MAX_FRAME-512):
                import base64
                prefix='data:image/jpeg;base64,'
                if not data.startswith(prefix): raise ValueError('invalid image')
                pic=base64.b64decode(data[len(prefix):],validate=True)
                if not 4<=len(pic)<=MAX_IMAGE or not pic.startswith(b'\xff\xd8') or not pic.endswith(b'\xff\xd9'): raise ValueError('invalid image')
                if typ in ('camera','screen'):
                    now=time.monotonic()
                    if self.last_visual is not None and now-self.last_visual < 1.0: raise ValueError('visual rate exceeded')
                    self.last_visual=now; self.visual_sent=True
            else: raise ValueError('unsupported input')
            allowed={'input_type':typ,'data':data,'request_id':rid}
        elif a in ('voice_play_start','voice_play_end'):
            if not self.ready or not bounded_string(d.get('turnId'),256): raise ValueError('invalid playback')
            allowed={'turnId':d['turnId'],'source':'audio_playback'}
        elif a=='end_session':
            self.ready=False; self.lease=False; self.closed=True; allowed={'reason':'user_stop'}
        elif a=='greeting_check':
            if not self.ready: raise ValueError('not ready')
            allowed={'is_switch':False,'reason':'reconnect'}
        elif a!='ping': raise ValueError('action not allowed')
        return json.dumps({'action':a,**allowed},ensure_ascii=False,separators=(',',':'))
    def server(self,raw):
        if isinstance(raw,bytes):
            if not self.header: raise ValueError('unpaired audio')
            self.header=False
            if not self.ready or self.closed: raise ValueError('audio outside session')
            if not raw or len(raw)>MAX_FRAME: raise ValueError('invalid audio')
            return raw
        d=json_obj(raw); typ=d.get('type')
        if self.header: raise ValueError('audio header missing binary')
        if not isinstance(typ,str) or typ not in SERVER_FIELDS: return None
        if typ=='session_started':
            if self.mode is None or d.get('input_mode')!=self.mode or self.closed: raise ValueError('unexpected readiness')
            self.ready=True
        elif typ in ('session_failed','session_ended_by_server','auto_close_mic','catgirl_switched'):
            self.ready=False; self.lease=False; self.closed=True
        elif typ=='audio_chunk':
            if not self.ready or not bounded_string(d.get('speech_id'),256): raise ValueError('invalid audio header')
            self.header=True
        elif typ=='emotion':
            if not self.ready or self.closed or d.get('emotion') not in ('happy','sad','angry','surprised','neutral'): return None
            source=d.get('source','neko_backend')
            if source not in ('neko_backend','neko_text_heuristic'): return None
            event={'type':'emotion','emotion':d['emotion'],'source':source}
            if source=='neko_text_heuristic':
                if not bounded_string(d.get('turn_id'),256): return None
                event['turn_id']=d['turn_id']
            elif 'confidence' in d:
                c=d['confidence']
                if type(c) not in (int,float) or not math.isfinite(c) or not 0<=c<=1: return None
                event['confidence']=c
            return json.dumps(event,ensure_ascii=False,separators=(',',':'))
        elif typ=='status':
            # Keep only machine code, never provider diagnostics or internal paths.
            try: code=json_obj(d.get('message')).get('code')
            except (ValueError,TypeError): code=None
            code=code if isinstance(code,str) and re.fullmatch(r'[A-Z0-9_]{1,100}',code) else 'UNKNOWN'
            d={'type':'status','message':json.dumps({'code':code})}
        elif typ not in ('session_preparing','pong') and not self.ready: return None
        return json.dumps({'type':typ,**{k:d[k] for k in SERVER_FIELDS[typ] if k in d and isinstance(d[k],(str,bool,int,type(None)))}},ensure_ascii=False,separators=(',',':'))

class Relay:
    def __init__(self, token, character, port=48911, allow_images=False):
        if not re.fullmatch(r'[A-Za-z0-9_-]{43,128}',token): raise ValueError('use random base64url token')
        if not bounded_string(character,256) or '/' in character or '\\' in character or character in ('.','..') or any(ord(c)<32 for c in character): raise ValueError('invalid character')
        if not 1024<=port<=65535 or port==18789: raise ValueError('invalid upstream port')
        self.token=token; self.upstream=f'ws://127.0.0.1:{port}/ws/{quote(character,safe="")}'
        self.allow_images=allow_images; self.active=False
    async def authorize(self, connection, request):
        vals=request.headers.get_all('Authorization')
        valid=(request.path=='/live' and not request.headers.get_all('Origin') and len(vals)==1 and hmac.compare_digest(vals[0].encode('utf-8'),('Bearer '+self.token).encode('ascii')))
        if not valid: return Response(403,'Forbidden',Headers([('Content-Length','0')]),b'')
        if self.active: return Response(409,'Busy',Headers([('Content-Length','0')]),b'')
    async def handler(self, client):
        if self.active: await client.close(1008,'busy'); return
        self.active=True; gate=Gate(self.allow_images)
        try:
            async with connect(self.upstream,proxy=None,max_size=MAX_FRAME,max_queue=8,open_timeout=10,close_timeout=2,compression=None) as upstream:
                async def pump(source,dest,transform):
                    async for raw in source:
                        frame=transform(raw)
                        if frame is not None: await asyncio.wait_for(dest.send(frame),timeout=10)
                        if gate.closed: return
                tasks=[asyncio.create_task(pump(client,upstream,gate.client)),asyncio.create_task(pump(upstream,client,gate.server))]
                try:
                    done,_=await asyncio.wait(tasks,return_when=asyncio.FIRST_COMPLETED)
                    for t in done: t.result()
                finally:
                    for t in tasks: t.cancel()
                    await asyncio.gather(*tasks,return_exceptions=True)
                    # N.E.K.O. explicitly invalidates in-flight visual work on this action.
                    if gate.visual_sent:
                        try: await asyncio.wait_for(upstream.send('{"action":"screen_share_stopped"}'),timeout=2)
                        except Exception: pass # upstream may already be disconnected
        except Exception:
            await client.close(1011,'live session stopped')
        finally: self.active=False

async def main(args):
    path=Path(args.token_file); fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
    with os.fdopen(fd,'r',encoding='ascii') as f:
        info=os.fstat(f.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid!=os.getuid() or info.st_mode&0o077 or info.st_size>256: raise ValueError('token file must be owner-only')
        token=f.read().strip()
    if not 1024<=args.port<=65535 or args.port in {18789,args.upstream_port,*range(48911,48920)}:
        raise ValueError('relay port conflicts with existing services')
    relay=Relay(token,args.character,args.upstream_port,args.allow_images)
    ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);ctx.minimum_version=ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(args.cert,args.private_key)
    async with serve(relay.handler,args.bind,args.port,ssl=ctx,process_request=relay.authorize,max_size=MAX_FRAME,max_queue=8,compression=None,open_timeout=10,close_timeout=2):
        await asyncio.Future()

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--character',required=True);p.add_argument('--token-file',required=True)
    p.add_argument('--cert',required=True);p.add_argument('--private-key',required=True)
    p.add_argument('--bind',default='127.0.0.1');p.add_argument('--port',type=int,default=49021);p.add_argument('--upstream-port',type=int,default=48911)
    p.add_argument('--allow-images',action='store_true');p.add_argument('--acknowledge-isolated-upstream',action='store_true',required=True)
    asyncio.run(main(p.parse_args()))
