# Extracted unchanged from Project N.E.K.O. main_routers/websocket_router.py.
# Apache-2.0; see LICENSE and NOTICE. Standalone imports added by Kelvin.
import array
import struct
import sys

_VOICE_BINARY_MAGIC = b"NEKO"

_VOICE_BINARY_HEADER_BYTES = 8

_VOICE_BINARY_MAX_DURATION_MS = 120

def _decode_binary_audio_frame(payload: bytes) -> dict[str, object]:
    """Decode and validate a frontend binary PCM frame."""

    if len(payload) <= _VOICE_BINARY_HEADER_BYTES:
        raise ValueError("VOICE_BINARY_FRAME_INVALID: frame is too short")
    magic, sample_rate_hz = struct.unpack_from("<4sI", payload)
    pcm = payload[_VOICE_BINARY_HEADER_BYTES:]
    if (
        magic != _VOICE_BINARY_MAGIC
        or sample_rate_hz not in {16_000, 48_000}
        or len(pcm) % 2
    ):
        raise ValueError("VOICE_BINARY_FRAME_INVALID: invalid header or PCM")
    max_pcm_bytes = sample_rate_hz * 2 * _VOICE_BINARY_MAX_DURATION_MS // 1_000
    if len(pcm) > max_pcm_bytes:
        raise ValueError("VOICE_BINARY_FRAME_INVALID: frame is too large")
    # The int-list materialization cannot be deferred past this point: the
    # Core ASR bridge's lease check runs downstream of stream_data and its
    # consumers require ``data`` to be a real ``list`` of PCM16 ints (see
    # main_logic/core/asr_runtime.py _QueuedMicFrame.from_message and the
    # hot-swap repack). array('h').tolist() builds the identical list ~20%
    # cheaper than list(struct.unpack(...)) for the worst-case 48k-sample
    # frame; the wire format is little-endian, so byteswap on big-endian.
    samples_array = array.array("h", pcm)
    if sys.byteorder == "big":
        samples_array.byteswap()
    samples = samples_array.tolist()
    return {
        "action": "stream_data",
        "input_type": "audio",
        "sample_rate_hz": sample_rate_hz,
        "data": samples,
    }
