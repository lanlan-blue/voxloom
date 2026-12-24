"""Local adapter for an independently installed rvc-mlx-realtime engine.

Use local NPZ assets only. No device access, network, pickle or model manager.
The parent supplies exactly 200 ms of mono float32 PCM per request.
"""

import contextlib
import hashlib
from pathlib import Path
import struct
import sys


ROLES = {"haimianbaobao", "paidaxing", "lanyangyang", "sunwukong", "labixiaoxin",
         "xiongda", "xionger", "guangtouqiang", "huitailang"}


def load_projection(path, base):
    import numpy as np
    import zipfile

    with zipfile.ZipFile(path) as z:
        files = z.infolist()
        if (len(files) != 2 or {f.filename for f in files} != {"base.npy", "projection.npy"}
                or any(f.file_size > 600_000 for f in files)):
            raise ValueError("Unexpected stream adapter format")
    with np.load(path, allow_pickle=False) as values:
        w, digest = values["projection"], values["base"]
    with base.open("rb") as f:
        if (digest.shape != (32,) or digest.dtype != np.uint8
                or digest.tobytes() != hashlib.file_digest(f, "sha256").digest()):
            raise ValueError("Adapter and model do not match")
    if w.shape != (192, 768) or w.dtype != np.float32 or not np.isfinite(w).all():
        raise ValueError("Invalid projection")
    return w


class SpeechGate:
    """Align soft gain to the input time of each converted output sample."""

    def __init__(self, rate, count, delay):
        import numpy as np
        self.rms = round(rate * 0.080)
        self.fade = round(rate * 0.022)
        self.delay = delay
        # The converter already holds enough future input for both centered
        # filters. A full preceding block supplies history at every boundary.
        margin = (self.rms + self.fade + 1) // 2
        if not margin <= delay <= count - margin:
            raise ValueError("Insufficient context for gain alignment")
        self.samples = np.zeros(2 * count, np.float64)

    def gain(self, data):
        import numpy as np
        from scipy.ndimage import uniform_filter1d
        n = len(data)
        self.samples[:n] = self.samples[n:]
        self.samples[n:] = data
        energy = uniform_filter1d(self.samples ** 2, size=self.rms)
        rms = np.sqrt(np.maximum(energy, 0))
        # Keep normal speech at unity and fade low-level breaths smoothly.
        x = np.clip((rms - 0.0025) / 0.006, 0, 1)
        gain = uniform_filter1d(x * x * (3 - 2 * x), size=self.fade)
        return gain[n-self.delay:2*n-self.delay].clip(0, 1).astype(np.float32)


def run(role, rate, reader, writer, tuned=False):
    if role not in ROLES or not 8000 <= rate <= 192000:
        raise ValueError("Invalid role or rate")
    import numpy as np
    from scipy.signal import resample_poly
    from rvc_mlx_rt.engine.rvc_engine import RVCEngine
    from rvc_mlx_rt.realtime.stream import StreamProcessor

    directory = Path(__file__).resolve().parent / "models"
    engine = RVCEngine(str(directory / (role + ".npz")), str(directory / (role + ".json")),
                       str(directory / "hubert.npz"), str(directory / "rmvpe.npz"),
                       f0_method="rmvpe", synth_fp16=True)
    if tuned:
        import mlx.core as mx
        projection = load_projection(directory / (role + ".stream.npz"), directory / (role + ".npz"))
        layer = engine.net_g.enc_p.emb_phone
        if (tuple(layer.weight.shape) != projection.shape or
                np.linalg.norm(projection - np.asarray(layer.weight, dtype=np.float32)) >
                0.11 * np.linalg.norm(np.asarray(layer.weight, dtype=np.float32))):
            raise ValueError("Excessive projection change")
        layer.weight = mx.array(projection, dtype=layer.weight.dtype)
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

    gate = SpeechGate(rate, count, delay)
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
        gain = gate.gain(data)
        speech = float(np.mean(data**2)) > 1e-8
        if speech or previous_speech:
            output = convert(session.process_block(convert(data, session.block)), count)
            if not np.isfinite(output).all():
                raise ValueError("Inference failed")
            output = output * gain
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
        run(sys.argv[1], float(sys.argv[2]), sys.stdin.buffer, out, sys.argv[3:] == ["--stream"])
