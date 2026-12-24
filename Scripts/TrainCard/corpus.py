"""Inspect isolated, single-speaker dialogue clips before card training."""

from collections import Counter
from dataclasses import dataclass
import hashlib
import math
from pathlib import Path
import random

import numpy as np
import onnxruntime as ort
from scipy import signal
import soundfile as sf

RATE = 16000
ENCODER = Path.home() / "Library/Application Support/VoxLoom/VoiceAI/speaker.int8.onnx"
ENCODER_SHA = "ccd31b45eb2162937b94921d6e64fdd2cf5bf77193ad6f738e85f06a914a95ca"


@dataclass
class Clip:
    digest: str
    pcm: np.ndarray
    pitch: float
    embedding: np.ndarray | None = None


def pitch_estimate(x):
    # Normalized autocorrelation over 48 ms windows. Use the first strong
    # peak near the best match to avoid counting multiples of the period.
    frames = np.lib.stride_tricks.sliding_window_view(x, 768)[::320].copy()
    frames -= frames.mean(1, keepdims=True)
    energy = np.cumsum(np.pad(frames**2, ((0, 0), (1, 0))), axis=1)
    frames = frames[energy[:, -1] > max(0.01, energy[:, -1].max() * 0.01)]
    if not len(frames):
        return 0.0
    lags = np.arange(22, 292)
    corr = np.fft.irfft(abs(np.fft.rfft(frames, n=1536))**2)[:, lags]
    scale = np.cumsum(np.pad(frames**2, ((0, 0), (1, 0))), axis=1)
    corr /= np.sqrt(scale[:, 768 - lags] * (scale[:, -1:] - scale[:, lags]) + 1e-12)
    peaks = ((corr[:, 1:-1] >= corr[:, :-2]) & (corr[:, 1:-1] > corr[:, 2:]) &
             (corr[:, 1:-1] >= np.maximum(0.62, corr.max(1, keepdims=True) * 0.91)))
    valid = peaks.any(1)
    if valid.sum() < 8:
        return 0.0
    return float(np.median(RATE / lags[1:-1][peaks[valid].argmax(1)]))


def read_clip(path):
    with sf.SoundFile(path) as audio:
        if not 1.2 <= audio.frames / audio.samplerate <= 10:
            return "length"
        if not 16000 <= audio.samplerate <= 192000 or audio.channels > 2:
            return "format"
        data = audio.read(dtype="float32", always_2d=True).mean(axis=1)
        if not np.isfinite(data).all() or np.mean(abs(data) > 0.999) > 0.005:
            return "clipping"
        gcd = math.gcd(RATE, audio.samplerate)
        x = signal.resample_poly(data, RATE // gcd, audio.samplerate // gcd)
    x -= x.mean()
    rms = np.sqrt(np.mean(x ** 2))
    if rms < 0.002:
        return "quiet"
    # Consistent levels for mel supervision. Preserve dynamics within a line.
    x *= min(0.1 / rms, 0.98 / abs(x).max())
    pitch = pitch_estimate(x)
    if not pitch:
        return "unvoiced"
    return Clip(hashlib.sha256(x.tobytes()).hexdigest(), x, pitch)


def fingerprint(x):
    # Low-rate waveform correlation detects excerpts of the same performance
    # even with different container, offset, gain and source sample rate.
    y = signal.resample_poly(x, 1, 4)
    band = signal.butter(2, [110, 1560], btype="bandpass", fs=4000, output="sos")
    y = signal.sosfiltfilt(band, y).astype(np.float32)
    return y / max(np.linalg.norm(y), 1e-9)


def duplicates(a, b):
    # Find the strongest lag. A second pass catches partial overlaps where
    # a word is included in two otherwise different cuts of the same scene.
    corr = signal.correlate(a, b, mode="full", method="fft")
    peak = np.argmax(abs(corr))
    if abs(corr[peak]) > 0.60:
        return True
    if abs(corr[peak]) < 0.08:
        return False
    lag = peak - len(b) + 1
    x, y = a[max(0, lag):], b[max(0, -lag):]
    n = min(len(x), len(y))
    x, y = x[:n], y[:n]

    def rolling(z):
        total = np.cumsum(np.r_[0., z], dtype=np.float64)
        return total[1920::120] - total[:-1920:120]  # 480 ms, stride 30 ms

    power = rolling(x*x) * rolling(y*y)
    return np.any(abs(rolling(x*y)) > 0.93 * np.sqrt(np.maximum(power, 1e-8)))


def gather(root):
    counts = Counter()
    clips = []
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.suffix.lower() not in (".wav", ".flac"):
            continue
        try:
            clip = read_clip(path)
        except sf.LibsndfileError:
            clip = "decode"
        if isinstance(clip, str):
            counts[clip] += 1
        else:
            clips.append(clip)
    kept, signatures = [], []
    for clip in sorted(clips, key=lambda c: (-len(c.pcm), c.digest)):
        signature = fingerprint(clip.pcm)
        if any(duplicates(signature, other) for other in signatures):
            counts["duplicate"] += 1
            continue
        kept.append(clip)
        signatures.append(signature)
    return kept, counts


def split(clips, seed):
    if len(clips) < 12:
        raise ValueError("Need at least 12 usable single-speaker clips")
    pool = sorted(clips, key=lambda c: c.digest)
    random.Random(seed).shuffle(pool)
    n = max(2, round(0.15 * len(pool)))
    return pool[2*n:], pool[n:2*n], pool[:n]


def speaker_session(path, threads):
    with path.open("rb") as f:
        if hashlib.file_digest(f, "sha256").hexdigest() != ENCODER_SHA:
            raise ValueError("Unexpected speaker encoder SHA-256")
    opts = ort.SessionOptions()
    opts.intra_op_num_threads = threads
    return ort.InferenceSession(str(path), sess_options=opts, providers=["CPUExecutionProvider"])


def encode(session, x):
    vector = session.run(None, {"wav": x[None, :]})[0].reshape(256)
    if not 0.1 < np.linalg.norm(vector) < 16:
        raise ValueError("Invalid speaker embedding")
    return vector


def filter_speaker(train):
    # Fit the outlier gate on training recordings only. Hold-out lines never
    # influence the speaker centroid, the threshold or the optimizer.
    matrix = np.stack([c.embedding for c in train])
    units = matrix / np.linalg.norm(matrix, axis=1, keepdims=True)
    direction = units.sum(0)
    similarity = np.sum(units * direction, axis=1) / max(np.linalg.norm(direction), 1e-8)
    median = np.median(similarity)
    mad = np.median(abs(similarity - median))
    if not median >= 0.50:
        raise ValueError("Speaker identity is inconsistent. Check the dialogue folder.")
    floor = max(0.42, median - max(0.12, 4 * mad))
    kept = [c for c, score in zip(train, similarity) if score >= floor]
    if len(kept) < 8:
        raise ValueError("Too few consistent clips after speaker filtering")
    return kept
