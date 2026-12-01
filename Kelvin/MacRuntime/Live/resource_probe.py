"""Synthetic PCM-only throughput/RSS probe, no network or device access."""
import json
import os
import struct
import time
import psutil
from direct_runtime import SpeechWire

def probe(seconds=120):
    if not 1<=seconds<=600:raise ValueError('bounded test duration')
    process=psutil.Process();sent=0;peak=process.memory_info().rss
    def emit(fields,audio=None):
        nonlocal sent
        if audio is not None:sent+=len(audio)
    wire=SpeechWire(emit);pcm=struct.pack('<h',1000)*2400
    start=time.monotonic();cpu=time.process_time()
    for sec in range(seconds):
        wire.begin(str(sec))
        for _ in range(10):wire.audio(pcm)
        wire.finish();wire.interrupt();peak=max(peak,process.memory_info().rss)
    assert sent==seconds*96000
    return {'synthetic_audio_seconds':seconds,'output_bytes':sent,'wall_seconds':round(time.monotonic()-start,3),'cpu_seconds':round(time.process_time()-cpu,3),'peak_rss_mib':round(peak/1048576,1),'platform':os.uname().machine,'scope':'PCM adapter only; not native capture, cloud latency or overall Mac load'}
if __name__=='__main__':print(json.dumps(probe(),ensure_ascii=False))
