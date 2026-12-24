"""Local adapter for an independently installed rvc-mlx-realtime engine.

Use local NPZ assets only. No device access, network, pickle or model manager.
The parent supplies exactly 200 ms of mono float32 PCM per request.
"""

import contextlib
from pathlib import Path
import struct
import sys


def run(role, rate, reader, writer):
    if role not in {"haimianbaobao", "paidaxing", "lanyangyang"} or not 8000 <= rate <= 192000:
        raise ValueError("Invalid role or rate")
    import numpy as np
    from scipy.signal import resample_poly
    from rvc_mlx_rt.engine.rvc_engine import RVCEngine
    from rvc_mlx_rt.realtime.stream import StreamProcessor

    directory = Path(__file__).resolve().parent / "models"
    engine = RVCEngine(str(directory / (role + ".npz")), str(directory / (role + ".json")),
                       str(directory / "hubert.npz"), str(directory / "rmvpe.npz"),
                       f0_method="rmvpe", synth_fp16=True)
    # Run a full warmup before the capture port is connected. Disable the
    # library's early return on silence so a short final syllable can drain.
    session = StreamProcessor(engine, block_ms=200, crossfade_ms=60, extra_ms=300,
                              sola_search_ms=10, index_rate=0, filter_radius=3,
                              silent_threshold=0, rms_mix_rate=1)
    session.warmup()
    count = int(rate / 5 + 0.5)
    delay = round(rate * 0.065)
    writer.write(struct.pack("<4sI", b"VLR1", delay))
    writer.flush()

    def convert(samples, length):
        if len(samples) == length:
            return samples
        return resample_poly(samples, length, len(samples)).astype(np.float32)

    previous_speech = False
    while True:
        block = reader.read(count * 4)
        if not block:
            return
        if len(block) != count * 4:
            raise ValueError("Truncated block")
        data = np.frombuffer(block, dtype="<f4")
        if not np.isfinite(data).all():
            raise ValueError("Invalid PCM")
        speech = float(np.mean(data**2)) > 1e-8
        if speech or previous_speech:
            output = convert(session.process_block(convert(data, session.block)), count)
            if not np.isfinite(output).all():
                raise ValueError("Inference failed")
            if not speech:
                # Flush converter delay, then fade the quiet tail to zero.
                tail = min(count - delay, round(rate * 0.02))
                output[delay:delay+tail] *= np.linspace(1, 0, tail)
                output[delay+tail:] = 0
                session.reset()
            block = np.clip(output, -1, 1).astype("<f4", copy=False).tobytes()
        else:
            block = bytes(count * 4)
        previous_speech = speech
        writer.write(block)
        writer.flush()


if __name__ == "__main__":
    out = sys.stdout.buffer
    with contextlib.redirect_stdout(sys.stderr):
        run(sys.argv[1], float(sys.argv[2]), sys.stdin.buffer, out)
