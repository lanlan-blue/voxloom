"""Rebuild and check VoxLoom's 40 ms MeanVC2 preset on CPU.

Adapted from kiarina's Apache-2.0 exporter, copyright 2026 kiarina.
Changes include the short-window ASR and DiT interfaces and pinned inputs.
See ThirdParty/MeanVC2/HostLoop-NOTICE.
"""

import argparse
import hashlib
import json
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

import onnx
import torch
from onnxruntime.quantization import QuantType, quantize_dynamic
from safetensors.torch import load_file

from verify import verify

ASLP = "13acf84c1bf135ea5edad9c245b345289b06b33e"
KIARINA = "2285344b29d23a1a76d8032a12fe38f5dbe21de4"
WEIGHTS = "39cdd19522fe896c227da691314d9a0e3b995486"
HF = f"https://huggingface.co/ASLP-lab/MeanVC2/resolve/{WEIGHTS}"
ASR = "fastu2pp_80ms.pt"
DIT = "meanvc2_40ms_40ms.safetensors"
INPUTS = {
    "m.tgz": (
        f"https://codeload.github.com/ASLP-lab/MeanVC2/tar.gz/{ASLP}",
        "1c7dad50d5f23be924cecd73890c8992ef11bb6d538355cdd242a2e1849dea73",
    ),
    "k.tgz": (
        f"https://codeload.github.com/kiarina/meanvc2_onnx/tar.gz/{KIARINA}",
        "3e3226e842fc0f052b4c897762d96cab5735e7611a0c7af736b8a773bd557433",
    ),
    ASR: (f"{HF}/{ASR}", "4338739bd13e0f7718276373e9547ce1f9aa02ec0867452860df9e837f90e4d2"),
    DIT: (f"{HF}/{DIT}", "01caafec9a3991a5514df9412952d24ae3370406358a01e20e03df41f2f5d515"),
}


def sha256(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def prepare(inputs, work, assets=INPUTS):
    inputs.mkdir(parents=True, exist_ok=True)
    for name, (url, expected) in assets.items():
        target = inputs / name
        if target.exists():
            if sha256(target) != expected:
                raise ValueError(f"SHA-256 mismatch in cache: {target}")
        else:
            tmp = work / name
            subprocess.run(["curl", "--proto", "=https", "-fsSL", "--retry", "3",
                            "--max-time", "900", "-o", str(tmp), url], check=True)
            if sha256(tmp) != expected:
                raise ValueError(f"SHA-256 mismatch: {url}")
            tmp.replace(target)
        if name.endswith(".tgz"):
            with tarfile.open(target) as archive:
                archive.extractall(work, filter="data")


def load_models(source, inputs, *, asr=ASR, checkpoint=DIT, chunk_ms=40):
    from stream_vc import _load_runtime

    config = json.loads((source / f"src/config/config_{chunk_ms}ms_40ms.json").read_text())
    dit = _load_runtime(source).DiT(**config["model"])
    weights = load_file(str(inputs / checkpoint))
    state = {k.removeprefix("ema_model."): v for k, v in weights.items()
             if k not in ("step", "initted")}
    # This preset uses per-layer K/V caches. The legacy cache_embed is unused.
    missing, extra = dit.load_state_dict(state, strict=False)
    if sorted(missing) != ["cache_embed.bias", "cache_embed.weight"] or extra:
        raise ValueError(f"Checkpoint mismatch: {missing=}, {extra=}")
    return torch.jit.load(str(inputs / asr), map_location="cpu").eval(), dit.float().eval()


def export(folder, asr, dit):
    from export_onnx import DiTStep, Gtm

    def save(name, model, args, inputs, outputs, axes=None):
        graph = folder / f"{name}.onnx"
        with torch.inference_mode():
            torch.onnx.export(model, args, str(graph), opset_version=17, input_names=inputs,
                              output_names=outputs, dynamic_axes=axes, do_constant_folding=True)
        onnx.checker.check_model(str(graph))
        if name != "gtm40":
            quantized = folder / f"{name}.int8.onnx"
            quantize_dynamic(str(graph), str(quantized), weight_type=QuantType.QInt8,
                             op_types_to_quantize=["MatMul", "Gemm"], per_channel=True)
            onnx.checker.check_model(str(quantized))
            graph = quantized
        print(f"{sha256(graph)}  {graph.name}")

    save("gtm40", Gtm(dit).eval(), (torch.randn(1, 256),), ["spks"], ["k_mem", "v_mem"])
    # K/V sequence lengths grow from zero and saturate at different times by layer.
    cache = [torch.randn(1, 2, 4, 64) for _ in range(8)]
    kv = [f"{name}_cache{i}" for i in range(4) for name in ("k", "v")]
    new_kv = [f"new_{name}" for name in kv]
    axes = {name: {2: f"cache_len{i//2}"} for i, name in enumerate(kv)}
    axes.update({name: {2: f"new_cache_len{i//2}"} for i, name in enumerate(new_kv)})
    args = (torch.randn(1, 8, 80), torch.tensor([1.0]), torch.tensor([0.5]),
            torch.randn(1, 8, 256), torch.randn(1, 256), torch.randn(1, 32, 256),
            torch.randn(1, 32, 256), torch.tensor(8), *cache)
    save("dit40", DiTStep(dit).eval(), args,
         ["x", "t", "r", "cond", "spks", "k_mem", "v_mem", "offset", *kv], ["u", *new_kv], axes)
    args = (torch.randn(1, 11, 80), torch.tensor(4), torch.tensor(4),
            torch.zeros(6, 4, 4, 128), torch.zeros(6, 1, 256, 8))
    save("asr80", asr, args, ["xs", "offset", "required_cache_size", "att_cache", "cnn_cache"],
         ["bn", "new_att_cache", "new_cnn_cache"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, default=Path(".build/export40"))
    parser.add_argument("--check-only", action="store_true", help="Check previously exported graphs")
    args = parser.parse_args()
    root = args.work.resolve()
    inputs, folder = root / "inputs", root / "graphs"
    root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root) as temp:
        work = Path(temp)
        prepare(inputs, work)
        sys.path.insert(0, str(work / f"meanvc2_onnx-{KIARINA}/tool"))
        torch.manual_seed(0)
        torch.set_num_threads(2)
        asr, dit = load_models(work / f"MeanVC2-{ASLP}", inputs)
        if not args.check_only:
            folder.mkdir(exist_ok=True)
            export(folder, asr, dit)
        verify(folder, asr, dit)


if __name__ == "__main__":
    main()
