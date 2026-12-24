"""Local, one-way speaker transfer using Spark's disentangled BiCodec.

Only receives mono PCM and emits converted mono PCM. The offline exporter has
already computed a fixed speaker vector, so no text, LM or network is used at
runtime. The audio content always comes from the current input.
"""
import contextlib
import hashlib
import zipfile
from pathlib import Path
import struct
import sys

import mlx.core as mx
import mlx.nn as nn
import numpy as np
from scipy.signal import resample_poly
from scipy.ndimage import uniform_filter1d

ROOT = Path(__file__).resolve().parent / "models"


def dense(weights, name, x):
    return mx.addmm(weights[name + ".bias"], x, weights[name + ".weight"].T)


def norm(weights, name, x, eps=1e-5):
    return mx.fast.layer_norm(x, weights[name + ".weight"], weights[name + ".bias"], eps)


def conv(weights, name, x, **options):
    return mx.conv1d(x, weights[name + ".weight"], **options) + weights[name + ".bias"]


def projection(path, base):
    if not 1 <= path.stat().st_size <= 128 * 1024:
        raise ValueError("Unexpected adapter size")
    with zipfile.ZipFile(path) as z:
        entries = z.infolist()
        if (len(entries) != 3 or {e.filename for e in entries} !=
                {"base.npy", "weight.npy", "bias.npy"} or
                any(e.file_size > 64 * 1024 for e in entries)):
            raise ValueError("Unexpected adapter contents")
    with np.load(path, allow_pickle=False) as params:
        digest, w, b = params["base"], params["weight"], params["bias"]
    with base.open("rb") as handle:
        if (digest.dtype != np.uint8 or digest.shape != (32,) or
                digest.tobytes() != hashlib.file_digest(handle, "sha256").digest()):
            raise ValueError("Adapter and voice do not match")
    if (w.shape != (8, 1024) or b.shape != (8,) or
            w.dtype != np.float32 or b.dtype != np.float32 or
            not np.isfinite(w).all() or not np.isfinite(b).all()):
        raise ValueError("Invalid stream projection")
    return mx.array(w[:, None, :]), mx.array(b)


class BiCodec:
    def __init__(self, directory, role, stream=False):
        self.wav = mx.load(str(directory / "wav2vec.npz"))
        self.codec = mx.load(str(directory / "bicodec.npz"))
        base = directory / (role + ".npz")
        self.speaker = mx.load(str(base))["speaker"]
        if stream:
            weight, bias = projection(directory / (role + ".stream.npz"), base)
            self.codec["quantizer.in_project.weight"] = weight
            self.codec["quantizer.in_project.bias"] = bias
        if self.speaker.shape != (1, 1024) or not mx.isfinite(self.speaker).all().item():
            raise ValueError("Invalid speaker vector")
        self.style = {}
        w = self.codec
        book = w["quantizer.codebook.weight"]
        self.book = (book / mx.linalg.norm(book, axis=1, keepdims=True)).T
        for name in w:
            if name.endswith(".norm.scale.weight"):
                key = name.removesuffix(".scale.weight")
                self.style[key] = (dense(w, key + ".scale", self.speaker),
                                   dense(w, key + ".shift", self.speaker))
        mx.eval(self.style, self.book)

    def extract(self, audio):
        # XLSR-53 uses centered 25 ms receptive fields and a 20 ms frame step.
        w = self.wav
        x = audio[None, :, None]
        for layer, stride in enumerate((5, 2, 2, 2, 2, 2, 2)):
            key = f"feature_extractor.conv_layers.{layer}."
            x = conv(w, key + "conv", x, stride=stride)
            x = nn.gelu(norm(w, key + "layer_norm", x))
        x = norm(w, "feature_projection.layer_norm", x)
        x = dense(w, "feature_projection.projection", x)
        p = conv(w, "encoder.pos_conv_embed.conv", x, padding=64, groups=16)
        x = x + nn.gelu(p[:, :-1])
        states = []
        for i in range(16):
            key = f"encoder.layers.{i}."
            t = norm(w, key + "layer_norm", x)
            heads = [dense(w, key + "attention." + name + "_proj", t)
                     .reshape(1, -1, 16, 64).transpose(0, 2, 1, 3) for name in "qkv"]
            y = mx.fast.scaled_dot_product_attention(*heads, scale=0.125)
            y = y.transpose(0, 2, 1, 3).reshape(1, -1, 1024)
            x = x + dense(w, key + "attention.out_proj", y)
            t = norm(w, key + "final_layer_norm", x)
            t = nn.gelu(dense(w, key + "feed_forward.intermediate_dense", t))
            x = x + dense(w, key + "feed_forward.output_dense", t)
            if i + 1 in (11, 14, 16):
                states.append(x)
        return sum(states) / 3

    def backbone(self, name, layers, x):
        w = self.codec

        def normalize(key, signal):
            if key in self.style:
                scale, shift = self.style[key]
                return mx.fast.layer_norm(signal, None, None, 1e-6) * scale + shift
            return norm(w, key, signal, 1e-6)

        x = normalize(name + ".norm", conv(w, name + ".embed", x, padding=3))
        for i in range(layers):
            base = f"{name}.convnext.{i}."
            y = conv(w, base + "dwconv", x, padding=3, groups=384)
            y = normalize(base + "norm", y)
            y = nn.gelu(dense(w, base + "pwconv1", y))
            x = x + dense(w, base + "pwconv2", y) * w[base + "gamma"]
        return norm(w, name + ".final_layer_norm", x, 1e-6)

    def tokenize(self, features):
        w = self.codec
        x = self.backbone("encoder.encoder", 12, features)
        # Each unit-stride SamplingBlock sums three equal residual paths.
        for i in range(2):
            x = self.backbone(f"encoder.downsample.{i}.1", 2, 3 * x)
        x = dense(w, "encoder.project", x)
        queries = conv(w, "quantizer.in_project", x)
        return mx.argmax(queries @ self.book, axis=-1)

    def decode(self, tokens):
        w = self.codec
        x = conv(w, "quantizer.out_project", w["quantizer.codebook.weight"][tokens])
        x = dense(w, "prenet.linear_pre", x)
        for i in range(2):
            x = self.backbone(f"prenet.downsample.{i}.1", 2, 3 * x)
        x = self.backbone("prenet.vocos_backbone", 12, x)
        return dense(w, "prenet.linear", x) + self.speaker

    def waveform(self, features):
        w = self.codec

        def snake(name, x):
            alpha = w[name + ".alpha"]
            return x + mx.square(mx.sin(alpha * x)) / (alpha + 1e-9)

        x = conv(w, "decoder.model.0", features, padding=3)
        for i, (stride, pad) in enumerate(((8, 4), (5, 3), (4, 2), (2, 1)), start=1):
            base = f"decoder.model.{i}.block."
            x = snake(base + "0", x)
            x = mx.conv_transpose1d(x, w[base + "1.weight"], stride=stride,
                                    padding=pad) + w[base + "1.bias"]
            for j, dilation in enumerate((1, 3, 9), start=2):
                key = f"{base}{j}.block."
                y = conv(w, key + "1", snake(key + "0", x), padding=3*dilation, dilation=dilation)
                x = x + conv(w, key + "3", snake(key + "2", y))
        x = conv(w, "decoder.model.6", snake("decoder.model.5", x), padding=3)
        return mx.tanh(x)[0, :, 0]

    def __call__(self, audio):
        x = np.pad(audio, (40, 40), mode="reflect")
        x = (x - x.mean()) / np.sqrt(x.var() + 1e-7)
        tokens = self.tokenize(self.extract(mx.array(x.astype(np.float32, copy=False))))
        return np.asarray(self.waveform(self.decode(tokens)))


class Stream:
    block = 3200
    delay = 1600
    fade = 640
    radius = 128

    def __init__(self, codec):
        self.codec = codec
        self.history = np.zeros(9600, np.float32)
        self.mix = (0.5 - 0.5*np.cos(np.linspace(0, np.pi, self.fade))).astype(np.float32)
        self.tail = None

    def reset(self):
        self.history.fill(0)
        self.tail = None

    def convert(self, block):
        self.history[:-self.block] = self.history[self.block:]
        self.history[-self.block:] = block
        y = self.codec(self.history)
        if y.shape != self.history.shape or not np.isfinite(y).all():
            raise ValueError("BiCodec inference failed")
        start = len(y) - self.block - self.delay
        if self.tail is not None and np.dot(self.tail, self.tail) > 1e-5:
            region = y[start-self.radius:start+self.fade+self.radius]
            score = np.correlate(region, self.tail, mode="valid")
            energy = np.cumsum(np.r_[0., region**2], dtype=np.float64)
            score /= np.sqrt((energy[self.fade:] - energy[:-self.fade] + 1e-8) *
                             np.dot(self.tail, self.tail))
            start += int(np.argmax(score)) - self.radius
        part = y[start:start+self.block].copy()
        if self.tail is not None:
            part[:self.fade] = self.tail * (1 - self.mix) + part[:self.fade] * self.mix
        self.tail = y[start+self.block:start+self.block+self.fade].copy()
        # XLSR normalizes each window to unit variance. Match the input
        # envelope so that near-silence cannot become full-level speech.
        source = self.history.astype(np.float64)
        power = uniform_filter1d(source * source, size=1600)
        rms = np.sqrt(np.maximum(power, 0))
        gain = np.clip((rms - 0.003) / 0.008, 0, 1)
        gain = uniform_filter1d(gain * gain * (3 - 2 * gain), size=400)
        anchor = len(self.history) - self.block - self.delay
        part *= gain[anchor:anchor + self.block].astype(np.float32)
        return part


def run(role, rate, reader, writer, stream=False):
    if role != "huitailang" or not 8000 <= rate <= 192000:
        raise ValueError("Invalid role or sample rate")
    session = Stream(BiCodec(ROOT, role, stream))
    silent = np.zeros(session.block, np.float32)
    session.convert(silent)
    session.convert(silent)
    session.reset()
    count = int(rate / 5 + 0.5)
    delay = round(session.delay * rate / 16000)
    writer.write(struct.pack("<4sI", b"VLR1", delay))
    writer.flush()

    def resample(x, n):
        if n == len(x):
            return x
        return resample_poly(x, n, len(x)).astype(np.float32)

    active = False
    while True:
        packet = reader.read(4 * count)
        if not packet:
            break
        if len(packet) != 4 * count:
            raise ValueError("Truncated input")
        samples = np.frombuffer(packet, dtype="<f4")
        if not np.isfinite(samples).all():
            raise ValueError("Nonfinite input")
        speaking = np.mean(samples**2) > 1e-8
        if active or speaking:
            y = resample(session.convert(resample(samples, session.block)), count)
            if not np.isfinite(y).all():
                raise ValueError("Nonfinite output")
            if not speaking:
                fade = min(count - delay, round(rate * 0.02))
                y[delay:delay+fade] *= np.linspace(1, 0, fade)
                y[delay+fade:] = 0
                session.reset()
            packet = np.clip(y, -1, 1).astype("<f4", copy=False).tobytes()
        else:
            packet = bytes(4 * count)
        writer.write(packet)
        writer.flush()
        active = speaking


if __name__ == "__main__":
    output = sys.stdout.buffer
    with contextlib.redirect_stdout(sys.stderr):
        if len(sys.argv) < 3 or sys.argv[3:] not in ([], ["--stream"]):
            raise ValueError("Unexpected parameters")
        run(sys.argv[1], float(sys.argv[2]), sys.stdin.buffer, output, len(sys.argv) == 4)
