"""Engineering-only offline smoke of real upstream DSP and realtime client.
Run inside a disposable restricted account/container. Python audit hooks are
additional guardrails, NOT a sandbox. No API keys, microphone or provider calls.
"""
from __future__ import annotations
import importlib.util
import math
import os
from pathlib import Path
import struct
import sys


def main(runtime: Path):
    root=runtime.resolve(strict=True)
    source=root/'source'
    for key,subdir in [('HOME','isolated-home'),('NEKO_STORAGE_SELECTED_ROOT','selected-storage'),('NEKO_STORAGE_ANCHOR_ROOT','anchor-storage')]:
        if Path(os.environ.get(key,'')).resolve()!=root/subdir: raise RuntimeError(f'isolated {key} required')
    # No provider credentials or local service access permitted in this test.
    def deny(event,args):
        if event in {'socket.connect','socket.getaddrinfo','socket.gethostbyname','socket.gethostbyname_ex','socket.gethostbyaddr','socket.bind','socket.sendto','subprocess.Popen','os.system','os.exec','os.posix_spawn'}:
            raise PermissionError('offline smoke: network/process denied')
    sys.addaudithook(deny)
    sys.path.insert(0,str(source)); os.chdir(source)
    from utils.audio_processor import AudioProcessor
    from main_logic.omni_realtime_client import OmniRealtimeClient
    from main_logic.omni_realtime_client._response_arbiter import RealtimeResponseArbiter
    # Never connect or use the user's microphone. Test the actual original
    # streaming resampler with a deterministic one-second PCM16 test signal.
    processor=AudioProcessor(input_sample_rate=48000,output_sample_rate=16000,noise_reduce_enabled=False,agc_enabled=False,limiter_enabled=False)
    try:
        raw=b''.join(struct.pack('<h',int(4000*math.sin(2*math.pi*440*i/48000))) for i in range(48000))
        result=b''.join(processor.process_chunk(raw[i:i+960]) for i in range(0,len(raw),960))+processor.finalize_stream()
        if len(result)!=32000 or not any(result): raise RuntimeError('DSP output invalid')
        if not callable(OmniRealtimeClient.connect) or not callable(OmniRealtimeClient.stream_audio) or not callable(RealtimeResponseArbiter.reset_connection_state):raise RuntimeError('upstream API mismatch')
    finally:processor.close()
    print('PASS: original upstream imports and 48kHz -> 16kHz streaming DSP. No voice session tested.',flush=True)

if __name__=='__main__':
    if len(sys.argv)!=2:sys.exit('usage: intel_core_smoke.py STAGED_RUNTIME')
    main(Path(sys.argv[1]))
