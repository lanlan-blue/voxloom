"""Fine-tune the GTM output biases in both pretrained MeanVC2 checkpoints on CPU."""

import argparse
import base64
import json
import math
import os
from pathlib import Path
import random
import re
import sys
import tempfile

import numpy as np
import torch
from torch import nn
import torchaudio

from corpus import ENCODER, RATE, encode, filter_speaker, gather, speaker_session, split

# Share the exporter's SHA-256-pinned source archives, EMA weights and ASR.
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Export40"))
from export import ASLP, KIARINA, HF, INPUTS, load_models, prepare

WINDOW = 96
BATCH = 4
# Relative lag measured on training speech. Preserve the real-time ASR clock.
LAG = 3


QUALITY_ASR = "fastu2pp_160ms.pt"
QUALITY_DIT = "meanvc2_120ms_40ms.safetensors"
ASSETS = {
    **INPUTS,
    QUALITY_ASR: (f"{HF}/{QUALITY_ASR}", "9a372c1b7178f564a15da1cd36901d7d0c9081a2fabf53cb6cc0d971deca4928"),
    QUALITY_DIT: (f"{HF}/{QUALITY_DIT}", "04ea21a4fb55400469e6004ae842c3e7f059f759e92946fb95123418cad5d818"),
}


def load_backbones(cache):
    with tempfile.TemporaryDirectory(dir=cache.parent) as temp:
        work = Path(temp)
        prepare(cache, work, ASSETS)
        sys.path.insert(0, str(work / f"meanvc2_onnx-{KIARINA}/tool"))
        source = work / f"MeanVC2-{ASLP}"
        for chunk, options in [(4, {}), (12, dict(asr=QUALITY_ASR, checkpoint=QUALITY_DIT, chunk_ms=120))]:
            asr, dit = load_models(source, cache, **options)
            yield chunk, asr, dit.requires_grad_(False)


def interpolate(chunks, stride):
    # Match VLNeural.encode, which prepends the previous BN endpoint and
    # drops the first interpolated frame. The initial chunk has no history.
    result = []
    for i, item in enumerate(chunks):
        bn = torch.cat((chunks[i-1][:, -1:], item), dim=1) if i else item
        up = nn.functional.interpolate(bn.transpose(1, 2), size=stride+1,
                                      mode="linear", align_corners=True)
        result.append(up[0, :, 1:].T)
    return torch.cat(result)


@torch.no_grad()
def features(asr, clips, chunk):
    stride = 8 if chunk == 4 else 16
    context = stride // 2
    # ASLP-lab/MeanVC2 preConfiged16K_10ms, centered Hann window, Slaney
    # magnitude mel, min level -115 dB, reference level +20 dB.
    transform = torchaudio.transforms.MelSpectrogram(
        RATE, n_fft=1024, win_length=640, hop_length=160, n_mels=80,
        pad_mode="constant", power=1., norm="slaney", mel_scale="slaney")
    rows = []
    for i, clip in enumerate(clips):
        pcm = torch.from_numpy(clip.pcm)
        amp = transform(pcm[:len(pcm)//160*160]).T
        target = (2 * (20 * amp.clamp_min(1e-6).log10() + 95) / 115 - 1).clamp(-1, 1)
        # Carry the same preceding 240 samples as VLNeural.encode. Start a
        # fresh attention history for every line, never across data splits.
        wav = nn.functional.pad(pcm, (240, 0))
        fb = torchaudio.compliance.kaldi.fbank(
            wav[None, :] * 32768, sample_frequency=RATE, num_mel_bins=80,
            frame_length=25, frame_shift=10, energy_floor=0, dither=0)
        att, cnn = torch.zeros(6, 4, context, 128), torch.zeros(6, 1, 256, 8)
        chunks = []
        for off in range(0, len(fb) - stride - 2, stride):
            bn, att, cnn = asr(fb[None, off:off+stride+3], torch.tensor(context + off//4),
                               torch.tensor(context), att, cnn)
            chunks.append(bn)
        cond = interpolate(chunks, stride)
        rows.append((cond, target[:len(cond)].contiguous()))
        if (i + 1) % 40 == 0:
            print(f"Content features {i+1}/{len(clips)}", flush=True)
    return rows


def predict(dit, speaker, cond, x):
    # Backpropagate through all three flow steps, including GTM. Train with
    # the model's parallel chunk mask. The native audio worker retains KV.
    spks = speaker.expand(len(cond), -1)
    memory = dit.gtm(spks)
    for i in range(3):
        t = torch.full((len(cond),), 1 - i / 3)
        u, _ = dit(x, t, (t - 1/3).clamp_min(0), cond=cond, spks=spks, gtm_kv=memory)
        x = x - u / 3
    return x


@torch.no_grad()
def stream(dit, speaker, cond, noise, chunk):
    # Match the streaming worker and export verification. Advance keys and
    # values only after the third flow step. Reuse noise in the lookahead.
    spks = speaker.expand(len(cond), -1)
    memory = dit.gtm(spks)
    cache, result = None, []
    for start in range(0, cond.shape[1] - chunk - 3, chunk):
        x = noise[:, start:start+chunk+4]
        block = cond[:, start:start+chunk+4]
        for i in range(3):
            t = torch.full((len(cond),), 1 - i / 3)
            u, next_cache = dit(x, t, (t - 1/3).clamp_min(0), cond=block,
                                spks=spks, offset=start, is_inference=True,
                                kv_cache=cache, gtm_kv=memory)
            x = x - u / 3
        result.append(x[:, :chunk])
        cache = next_cache
    return torch.cat(result, dim=1)


@torch.no_grad()
def evaluate(dit, speaker, rows, seed, chunk):
    # Group similar lengths for speed. Independent rows have no shared
    # attention. Ignore padding and uncommitted lookahead frames per line.
    rng = torch.Generator().manual_seed(seed)
    rows = sorted(rows, key=lambda item: len(item[0]))
    total = 0.
    for start in range(0, len(rows), 12):
        group = rows[start:start+12]
        inputs, targets = zip(*group)
        cond = nn.utils.rnn.pad_sequence(inputs, batch_first=True)
        x = torch.randn((*cond.shape[:2], 80), generator=rng)
        estimates = stream(dit, speaker, cond, x, chunk)
        for y, target in zip(estimates, targets):
            end = (len(target) - 4) // chunk * chunk
            total += (y[LAG:end] - target[:end-LAG]).abs().mean().item()
    return total / len(rows)


def fit(dit, speaker, train, validation, steps, seed, chunk):
    rng = random.Random(seed)
    # BitFit: optimize two existing output biases. Start from the EMA
    # checkpoint values, with all other weights and speaker input frozen.
    params = [dit.gtm.mlp_k[2].bias, dit.gtm.mlp_v[2].bias]
    anchors = [p.detach().clone() for p in params]
    for p in params:
        p.requires_grad_(True)
    opt = torch.optim.Adam(params, lr=0.0015)
    schedule = torch.optim.lr_scheduler.CosineAnnealingLR(opt, steps, eta_min=0.00008)
    best = evaluate(dit, speaker, validation, seed + 1, chunk)
    print(f"Validation MAE before training {best:.7f}", flush=True)
    best_weights, best_step = None, 0
    pool = []
    for step in range(1, steps + 1):
        batch = []
        for _ in range(BATCH):
            if not pool:
                pool = train.copy()
                rng.shuffle(pool)
            cond, mel = pool.pop()
            start = rng.randint(0, (len(cond) - WINDOW)//chunk) * chunk
            batch.append((cond[start:start+WINDOW], mel[start:start+WINDOW]))
        content, target = (torch.stack(values) for values in zip(*batch))
        opt.zero_grad(set_to_none=True)
        y = predict(dit, speaker, content, torch.randn_like(target))
        # Warm-up frames supply context. Fit both frame detail and average
        # spectral shape while keeping the shared speaker space well behaved.
        diff = y[:, 12:-4] - target[:, 12-LAG:-4-LAG]
        loss = diff.abs().mean() + 0.4 * diff.mean(1).abs().mean()
        loss = loss + 2.0 * sum((p - a).square().mean() for p, a in zip(params, anchors))
        loss.backward()
        nn.utils.clip_grad_norm_(params, 1., error_if_nonfinite=True)
        opt.step()
        schedule.step()
        with torch.no_grad():
            for p, anchor in zip(params, anchors):
                p.copy_(anchor + (p - anchor).clamp(-0.025, 0.025))
        if step % max(1, steps // 8) == 0 or step == steps:
            score = evaluate(dit, speaker, validation, seed + 1, chunk)
            print(f"Step {step}/{steps} validation MAE {score:.7f}", flush=True)
            if score < best:
                best_weights, best_step, best = [p.detach().clone() for p in params], step, score
    if best_weights is None:
        raise ValueError("Validation did not improve. No card exported.")
    with torch.no_grad():
        for p, weight in zip(params, best_weights):
            p.copy_(weight)
    return best_step


@torch.no_grad()
def pack_memory(dit, speaker):
    # Each card fixes one identity. Cache exactly the two tensors the
    # fine-tuned GTM emits, so the live engine needs no new model session.
    keys, values = dit.gtm(speaker[None])
    kv = torch.stack((keys, values))
    flat = kv.flatten(1)
    if (kv.shape != (2, 1, 32, 256) or not flat.abs().max() <= 16 or
            flat.square().mean(dim=1).max() > 16 or flat.std(dim=1, correction=0).min() < 0.01):
        raise ValueError("Invalid GTM output")
    return base64.b64encode(kv.numpy().astype("<f4").tobytes()).decode("ascii")


def build_card(role, vector, pitch, stats, memories):
    for before, after in [("baseline", "loss"), ("qualityBaseline", "qualityLoss")]:
        if not (math.isfinite(stats[before]) and 0 < stats[after] < stats[before]):
            raise ValueError("Held-out test did not improve. No card exported.")
    if vector.shape != (256,) or not 0.1 < vector.norm().item() < 16 or not 50 <= pitch <= 750:
        raise ValueError("Invalid trained identity")
    return dict(format="voxloom.meanvc2.v1", role=role, vector=vector.tolist(),
                referenceHz=pitch, training=stats, memory40=memories[4], memory120=memories[12])


def write_new(path, obj):
    data = json.dumps(obj, ensure_ascii=False, indent=2, allow_nan=False)
    path.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", encoding="utf-8") as f:
        f.write(data + "\n")
        f.flush()
        os.link(f.name, path)  # 0600, fails atomically if the name already exists


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dialogue", type=Path, help="Folder of isolated WAV or FLAC lines")
    parser.add_argument("--role", required=True, help="VoxLoom voice ID")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--encoder", type=Path, default=ENCODER)
    parser.add_argument("--cache", type=Path, default=Path(".build/export40/inputs"))
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--steps", type=int, default=200)
    parser.add_argument("--seed", type=int, default=2026)
    args = parser.parse_args()
    if not re.fullmatch(r"[a-z0-9_-]{1,64}", args.role) or args.steps < 1:
        parser.error("Expected a voice ID and a positive step count")
    if args.out.suffix != ".voxvoice" or args.out.exists():
        parser.error("Choose a new .voxvoice destination")
    torch.set_num_threads(args.threads)
    torch.manual_seed(args.seed)
    clips, rejected = gather(args.dialogue)
    train, val, test = split(clips, args.seed)
    print(f"Distinct clips {len(clips)}. Rejected {dict(rejected)}", flush=True)
    session = speaker_session(args.encoder, args.threads)
    for i, clip in enumerate(train):
        clip.embedding = encode(session, clip.pcm)
        if (i + 1) % 25 == 0:
            print(f"Training speaker features {i+1}/{len(train)}", flush=True)
    del session
    train = filter_speaker(train)
    print(f"Train {len(train)}, validation {len(val)}, test {len(test)}", flush=True)
    initial = torch.from_numpy(np.stack([c.embedding for c in train]).mean(0))
    pitch = float(np.median([c.pitch for c in train]))
    seconds = sum(len(c.pcm) for c in train + val + test) / RATE
    stats = dict(train=len(train), validation=len(val), test=len(test), seconds=round(seconds, 3))
    memories = {}
    args.cache.mkdir(parents=True, exist_ok=True)
    for chunk, asr, dit in load_backbones(args.cache.resolve()):
        print(f"Fine-tuning pretrained {chunk*10} ms GTM", flush=True)
        train_rows = features(asr, train, chunk)
        val_rows = features(asr, val, chunk)
        original = {k: v.clone() for k, v in dit.gtm.state_dict().items()}
        step = fit(dit, initial, train_rows, val_rows, args.steps, args.seed, chunk)
        # Evaluate only after selection. Same input vector and test utterances.
        test_rows = features(asr, test, chunk)
        loss = evaluate(dit, initial, test_rows, args.seed + 2, chunk)
        memories[chunk] = pack_memory(dit, initial)
        dit.gtm.load_state_dict(original)
        baseline = evaluate(dit, initial, test_rows, args.seed + 2, chunk)
        if chunk == 4:
            stats.update(steps=step, baseline=baseline, loss=loss)
        else:
            stats.update(qualitySteps=step, qualityBaseline=baseline, qualityLoss=loss)
        print(json.dumps(stats), flush=True)
    write_new(args.out, build_card(args.role, initial, pitch, stats, memories))
    print(f"Saved {args.out}", flush=True)


if __name__ == "__main__":
    main()
