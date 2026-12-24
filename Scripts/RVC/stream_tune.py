"""Adapt a pre-trained RVC v2 phone projection to short microphone windows.

This matches internal activations of the same model with more context. No
generated speech, identity labels, target recordings or decoder updates.
Input: speaker-disjoint train/dev/test directories of real 16 kHz PCM WAVs.
"""
import argparse
import hashlib
from pathlib import Path
import wave

import numpy as np


def utterances(folder):
    """One speaker per stem, consistent across splits. Reject exact repeats."""
    speakers, seen = set(), set()
    for split in ("train", "dev", "test"):
        files = sorted((folder / split).glob("*.wav"))
        if not files:
            raise ValueError(f"No {split} recordings")
        for path in files:
            with wave.open(str(path)) as f:
                if (f.getframerate(), f.getnchannels(), f.getsampwidth()) != (16000, 1, 2):
                    raise ValueError(f"Expected mono 16 kHz PCM16: {path}")
                if not 16000 <= f.getnframes() <= 160000:
                    raise ValueError(f"Expected 1–10 seconds of speech: {path}")
                raw = f.readframes(f.getnframes())
            digest = hashlib.sha256(raw).digest()
            if digest in seen or path.stem in speakers:
                raise ValueError("Use a different recording and speaker for each file")
            speakers.add(path.stem)
            seen.add(digest)
            yield split, np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768


def pairs(model, samples):
    import mlx.core as mx
    from scipy.signal import butter, filtfilt

    # Mirror StreamProcessor's moving input window. Pad the teacher on the
    # left so both use the same 320-sample HuBERT frame grid.
    step, window = 3200, 9120
    audio = np.pad(samples, (window - step, (-len(samples)) % step))
    slices = np.lib.stride_tricks.sliding_window_view(audio, window)[::step]
    b, a = butter(5, 48, btype="high", fs=16000)

    def features(x):
        y = filtfilt(b, a, x.astype(np.float64), axis=-1).astype(np.float32)
        return np.asarray(model(mx.array(y), output_hidden_states=True))

    short = features(slices)
    long = features(audio[None, :])[0]
    # Retain 280 ms covering the 200 ms output, overlap and alignment search.
    frames = np.arange(short.shape[1] - 14, short.shape[1])
    aligned = frames[None, :] + np.arange(len(slices))[:, None] * (step // 320)
    # Silence is bypassed in the live worker.
    active = np.mean(slices[:, -step:] ** 2, axis=1) > 1e-8
    return short[active, -14:].reshape(-1, 768), long[aligned[active]].reshape(-1, 768)


def collect(hubert, folder):
    from rvc_mlx_rt.engine.mlx.hubert import HubertModel, HubertConfig
    model = HubertModel(HubertConfig(classifier_proj_size=256))
    model.load_weights(str(hubert), strict=False)
    model.eval()
    splits = {}
    for split, samples in utterances(folder):
        splits.setdefault(split, []).append(pairs(model, samples))
    result = {}
    for split, rows in splits.items():
        result[split] = tuple(np.concatenate(column) for column in zip(*rows))
        print(split, len(rows), "speakers,", len(result[split][0]), "frames", flush=True)
    return result


def fit(weight, splits):
    """Ridge regression of a residual on top of the frozen starting point."""
    x, target = (z.astype(np.float64) for z in splits["train"])
    start = weight.astype(np.float64)
    gram = x.T @ x
    rhs = x.T @ ((target - x) @ start.T)
    if not np.isfinite(gram).all() or not np.isfinite(rhs).all() or np.trace(gram) <= 0:
        raise ValueError("Invalid training features")

    def error(split, w):
        short, long = splits[split]
        return float(np.mean(np.square(short @ w.T - long @ weight.T)))

    best, original = weight, error("dev", weight)
    score = original
    for reg in (0.1, 1, 3, 10, 30, 100, 300):
        penalty = reg * np.trace(gram) / len(gram)
        delta = np.linalg.solve(gram + penalty * np.eye(len(gram)), rhs).T
        # Keep updates conservative, including for tiny training corpora.
        scale = min(1.0, 0.10 * np.linalg.norm(start) / max(1e-12, np.linalg.norm(delta)))
        candidate = (start + scale * delta).astype(np.float32)
        current = error("dev", candidate)
        if current < score:
            best, score = candidate, current
    print("dev MSE", original, "->", score)
    if not score < original:
        raise ValueError("No validation improvement, retaining original")
    print("held-out MSE", error("test", weight), "->", error("test", best))
    return best


def export(model_path, splits, target):
    with np.load(model_path, allow_pickle=False) as z:
        weight = z["enc_p.emb_phone.weight"].astype(np.float32)
    if weight.shape != (192, 768) or not np.isfinite(weight).all():
        raise ValueError("Expected RVC v2 192 x 768 projection")
    updated = fit(weight, splits)
    with model_path.open("rb") as f:
        digest = hashlib.file_digest(f, "sha256").digest()
    with target.open("xb") as f:
        np.savez(f, projection=updated, base=np.frombuffer(digest, np.uint8))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("speech", type=Path)
    parser.add_argument("models", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("roles", nargs="+")
    args = parser.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    splits = collect(args.models / "hubert.npz", args.speech)
    for role in args.roles:
        if not role.isascii() or not role.isalnum():
            raise ValueError("Invalid role")
        print(role)
        export(args.models / (role + ".npz"), splits, args.output / (role + ".stream.npz"))
