"""Offline contract smoke against the original pinned OmniRealtimeClient.
Synthetic local provider; no real provider request, API key, microphone or camera.
Run with the staged source and isolated environment, not the production account.
"""
import asyncio
import base64
import json
import os
from pathlib import Path
import struct
import sys
from unittest.mock import patch
from websockets.asyncio.server import serve
from websockets.asyncio.client import connect
from direct_runtime import DirectProvider, ENDPOINT

async def exercise():
    import websockets
    from main_logic.omni_realtime_client import OmniRealtimeClient
    events=[];uplink=asyncio.Event();connected=asyncio.Event();send_response=asyncio.Event();interrupt=asyncio.Event();provider_done=asyncio.Event()
    async def fake(ws):
        async def send(**fields):await ws.send(json.dumps(fields))
        try:
            update=json.loads(await ws.recv());assert update['type']=='session.update',update['type']
            config=update['session'];assert config['audio']['input']['format']['rate']==24000
            assert config['audio']['input']['turn_detection']['interrupt_response'] is True
            assert not config.get('tools');assert 'Kelvin' in config['instructions']
            await send(type='session.updated',session=config);connected.set()
            async def push():
                await send_response.wait()
                await send(type='input_audio_buffer.speech_started',item_id='user_1')
                await send(type='input_audio_buffer.speech_stopped',item_id='user_1')
                await send(type='response.created',response={'id':'resp_1','status':'in_progress'})
                audio=base64.b64encode(struct.pack('<h',1234)*2400).decode()
                for _ in range(4):await send(type='response.output_audio.delta',response_id='resp_1',item_id='assistant_1',delta=audio)
                await send(type='response.output_audio_transcript.delta',response_id='resp_1',delta='Очень рада!')
                await send(type='response.output_audio.done',response_id='resp_1',item_id='assistant_1')
                await send(type='response.done',response={'id':'resp_1','status':'completed','output':[]})
                await interrupt.wait()
                await send(type='input_audio_buffer.speech_started',item_id='user_2')
                provider_done.set()
            sender=asyncio.create_task(push())
            try:
                async for raw in ws:
                    event=json.loads(raw)
                    if event['type']=='input_audio_buffer.append':
                        assert len(base64.b64decode(event['audio']))>0;uplink.set()
                    if event['type']=='conversation.item.create':
                        await send(type='conversation.item.added',item=event['item'])
                    if event['type']=='response.create':pass
            finally:
                sender.cancel();await asyncio.gather(sender,return_exceptions=True)
        except Exception:
            provider_done.set();raise
    async with serve(fake,'127.0.0.1',0) as server:
        local=f'ws://127.0.0.1:{server.sockets[0].getsockname()[1]}/test'
        async def local_only(url,**kwargs):
            assert url==ENDPOINT+'?model=gpt-realtime'
            assert kwargs['additional_headers']=={'Authorization':'Bearer SYNTHETIC-NOT-A-KEY'}
            return await connect(local,proxy=None,**kwargs)
        with patch.object(websockets,'connect',local_only):
            p=DirectProvider('SYNTHETIC-NOT-A-KEY','gpt-realtime','marin',lambda *a:events.append(a))
            try:
                await p.start('ru');assert connected.is_set()
                for _ in range(10):await p.pcm(struct.pack('<h',1000)*512,16000)
                await asyncio.wait_for(uplink.wait(),4)
                send_response.set()
                async def wait_for_output():
                    while not any(len(e)==2 for e in events):
                        if p.failed.is_set():raise AssertionError('upstream failed')
                        await asyncio.sleep(.01)
                await asyncio.wait_for(wait_for_output(),5)
                # Let original terminal handling flush the resampler.
                async def wait_for_done():
                    while not p.speech.closed:await asyncio.sleep(.01)
                await asyncio.wait_for(wait_for_done(),5)
                frames=[e for e in events if len(e)==2];assert sum(len(e[1]) for e in frames)==38400, sum(len(e[1]) for e in frames)
                sid=p.speech.id;assert sid
                assert any(e[0].get('emotion')=='happy' and e[0].get('source')=='neko_text_heuristic' and e[0].get('turn_id')==sid for e in events), 'original client emotion hint missing'
                interrupt.set();await asyncio.wait_for(provider_done.wait(),3)
                async def wait_for_interrupt():
                    while not any(e[0].get('interrupted_speech_id')==sid for e in events):await asyncio.sleep(.01)
                await asyncio.wait_for(wait_for_interrupt(),3)
            finally:await p.close()
    print('PASS: original upstream session ACK, native PCM uplink, 24->48k audio, emotion hint and speech-tail interruption with synthetic provider.')

if __name__=='__main__':
    runtime=Path(sys.argv[1]).resolve(strict=True)
    for key,subdir in [('HOME','isolated-home'),('NEKO_STORAGE_SELECTED_ROOT','selected-storage'),('NEKO_STORAGE_ANCHOR_ROOT','anchor-storage')]:
        if Path(os.environ.get(key,'')).resolve()!=runtime/subdir:raise RuntimeError('isolated environment required')
    # Prevent external network/processes during this offline contract smoke.
    def audit(event,args):
        if event in {'socket.connect','socket.bind','socket.sendto'}:
            addr=args[1]
            if not isinstance(addr,tuple) or addr[0] not in ('127.0.0.1','::1'):raise PermissionError('offline smoke: nonloopback denied')
        if event in {'socket.getaddrinfo','socket.gethostbyname','socket.gethostbyname_ex','socket.gethostbyaddr'} and args[0] not in ('127.0.0.1','::1','localhost'):raise PermissionError('offline smoke: DNS denied')
        if event in {'subprocess.Popen','os.system','os.exec','os.posix_spawn'}:raise PermissionError('offline smoke: process denied')
    sys.addaudithook(audit);sys.path.insert(0,str(runtime/'source'));os.chdir(runtime/'source')
    asyncio.run(exercise())
