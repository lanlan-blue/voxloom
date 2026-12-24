"""Check the exported graphs against PyTorch with independent streaming caches.

Adapted from kiarina's Apache-2.0 export_onnx.check_all, copyright 2026 kiarina.
Changes include short-window interpolation and multi-step trajectories.
"""

import numpy as np
import onnxruntime as ort
import torch
from torchaudio.compliance import kaldi


def compare(label, actual, expected, quantized=False):
    a, b = (np.stack(seq).astype(np.float64) for seq in (actual, expected))
    if a.shape != b.shape or not (np.isfinite(a).all() and np.isfinite(b).all()):
        raise ValueError(f"{label}: inconsistent shapes or nonfinite output")
    error = np.abs(a - b)
    cosine = np.sum(a * b) / np.sqrt(np.sum(a * a) * np.sum(b * b))
    print(f"{label:<26} cos={cosine:.8f} meanAbs={error.mean():.7g} maxAbs={error.max():.7g}")
    if not (cosine > 0.995 if quantized else error.max() < 1e-4):
        raise ValueError(f"{label}: numerical parity check failed")


def interpolate(chunks):
    # Match the native engine, retaining the preceding endpoint across chunks.
    frames = []
    for i, chunk in enumerate(chunks):
        values = np.concatenate([chunks[i - 1][:, -1:], chunk], axis=1) if i else chunk
        last = values.shape[1] - 1
        for j in range(1, 9):
            pos = j * last / 8
            k = min(int(pos), last - 1)
            w = np.float32(pos - k)
            frames.append((1 - w) * values[:, k] + w * values[:, k + 1])
    return np.stack(frames, axis=1)


def encode(asr, graph, fb, quantized):
    att, cnn = torch.zeros(6, 4, 4, 128), torch.zeros(6, 1, 256, 8)
    o_att, o_cnn = att.numpy(), cnn.numpy()
    ref, got = [], []
    for i in range(0, len(fb) - 10, 8):
        xs = fb[i:i + 11].unsqueeze(0)
        offset = 4 + i // 4
        y, att, cnn = asr(xs, torch.tensor(offset), torch.tensor(4), att, cnn)
        o_y, o_att, o_cnn = graph.run(None, {
            "xs": xs.numpy(), "offset": np.array(offset, np.int64),
            "required_cache_size": np.array(4, np.int64), "att_cache": o_att, "cnn_cache": o_cnn,
        })
        ref.append((y.numpy(), att.numpy(), cnn.numpy()))
        got.append((o_y, o_att, o_cnn))
    for label, a, b in zip(("ASR", "attention", "convolution"), zip(*got), zip(*ref)):
        compare(label, a, b, quantized)
    return interpolate([y[0] for y in ref]), interpolate([y[0] for y in got])


def decode(dit, graph, cond, o_cond, noise, spk, memory, o_memory, steps, quantized):
    cache = None
    o_cache = [np.zeros((1, 2, 0, 64), np.float32) for _ in range(8)]
    ref, got = [], []
    for off in range(0, cond.shape[1] - 4, 4):
        x = noise[:, off:off + 8].clone()
        o_x = x.numpy().copy()
        feed = {
            "cond": o_cond[:, off:off + 8], "spks": spk.numpy(), "k_mem": o_memory[0],
            "v_mem": o_memory[1], "offset": np.array(off, np.int64),
        }
        for j in range(4):
            feed[f"k_cache{j}"], feed[f"v_cache{j}"] = o_cache[2*j:2*j + 2]
        for i in range(steps):
            t = torch.tensor([1 - i / steps])
            r = (t - 1 / steps).clamp_min(0)
            u, result = dit(x, t, r, cache=None, cond=torch.from_numpy(cond[:, off:off + 8]),
                            spks=spk, offset=off, is_inference=True, kv_cache=cache, gtm_kv=memory)
            feed.update(x=o_x, t=t.numpy(), r=r.numpy())
            o_u, *o_result = graph.run(None, feed)
            x, o_x = x - u / steps, o_x - o_u / steps
        # Only the last ODE step advances the cache.
        cache, o_cache = result, o_result
        if [tuple(v.shape) for pair in cache for v in pair] != [v.shape for v in o_cache]:
            raise ValueError(f"K/V cache shape mismatch at frame {off}")
        ref.append(x[:, :4].numpy())
        got.append(o_x[:, :4])
    compare(f"ASR + DiT, steps={steps}", got, ref, quantized)


@torch.inference_mode()
def verify(folder, asr, dit):
    torch.set_num_threads(1)
    options = ort.SessionOptions()
    options.intra_op_num_threads = options.inter_op_num_threads = 1

    def graph(name):
        return ort.InferenceSession(str(folder / f"{name}.onnx"), options,
                                    providers=["CPUExecutionProvider"])

    generator = torch.Generator().manual_seed(123)
    n = 16
    samples = torch.randn(1, 400 + 160 * (10 + 8 * (n - 1)), generator=generator)
    fb = kaldi.fbank(samples * 0.1 * 32768, num_mel_bins=80, energy_floor=0.0, dither=0.0)
    spk = torch.randn(1, 256, generator=generator)
    noise = torch.randn(1, 8*n, 80, generator=generator)
    memory = dit.gtm(spk)
    o_memory = graph("gtm40").run(None, {"spks": spk.numpy()})
    compare("GTM", o_memory, [v.numpy() for v in memory])
    for suffix in ("", ".int8"):
        print("INT8" if suffix else "FP32")
        cond, o_cond = encode(asr, graph("asr80" + suffix), fb, bool(suffix))
        flow = graph("dit40" + suffix)
        for steps in (1, 3):
            decode(dit, flow, cond, o_cond, noise, spk, memory, o_memory, steps, bool(suffix))
