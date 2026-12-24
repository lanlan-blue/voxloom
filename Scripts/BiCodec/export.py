"""Convert the exact public Spark checkpoints to local, inference-only NPZ files.

The LM is queried for its global speaker indices only. Never synthesize an
utterance, train on generated speech, or ship personal weights with the app.
Use Python 3.11, torch 2.10.0, transformers 4.52.4, numpy and safetensors.
"""
from pathlib import Path
import sys, os, hashlib, re
import numpy as np
import torch
from torch.nn.functional import linear, normalize
from safetensors.torch import load_file

ROOT = Path("models")
CODEC = Path("base/BiCodec/model.safetensors")
WAV = Path("base/wav2vec2-large-xlsr-53/pytorch_model.bin")
WOLF = Path("wolf/model.safetensors")
HASH = {
    CODEC: "e9940cd48d4446e4340ced82d234bf5618350dd9f5db900ebe47a4fdb03867ec",
    WAV: "314340227371a608f71adcd5f0de5933824fe77e55822aa4b24dba9c1c364dcb",
    WOLF: "8bf26fe84015f22df039dd6065cbd0f5ee71ece4f91fbe3db9466394faea4819",
}


def check(file):
    with file.open("rb") as handle:
        if hashlib.file_digest(handle, "sha256").hexdigest() != HASH[file]:
            raise ValueError("Unexpected checksum for " + str(file))


def pack(state, path, wav=False):
    result = {}
    for key, weight in state.items():
        if key.endswith("weight_g"):
            continue
        if key.endswith("weight_v"):
            gain = state[key[:-1] + "g"]
            weight = torch._weight_norm(weight, gain, 2 if wav else 0)
            key = key[:-2]
        if key.endswith(".alpha"):
            weight = weight.flatten()
        if weight.ndim == 3:
            transpose = re.fullmatch(r"decoder\.model\.[1-4]\.block\.1\.weight", key)
            weight = weight.permute(1, 2, 0) if transpose else weight.transpose(1, 2)
        result[key] = weight.contiguous().numpy()
    np.savez(ROOT / path, **result)
    print("Packed", len(result), "tensors for", path, flush=True)


def encoder():
    check(WAV)
    data = torch.load(WAV, weights_only=True, map_location="cpu")
    state = {}
    for k, v in data.items():
        if not k.startswith("wav2vec2."):
            continue
        k = k.removeprefix("wav2vec2.")
        if k.startswith("encoder.layers.") and int(k.split(".")[2]) >= 16:
            continue
        if k.startswith(("masked_spec_embed", "encoder.layer_norm")):
            continue
        state[k] = v
    pack(state, "wav2vec.npz", wav=True)


def codec():
    check(CODEC)
    data = load_file(CODEC)
    state = {k: v for k, v in data.items() if k.startswith(("encoder.", "quantizer.", "prenet.", "decoder."))}
    pack(state, "bicodec.npz")


def speaker(tokens, state):
    # Spark's global codebook uses six base-4 FSQ digits per code.
    steps = 4 ** torch.arange(6)
    codes = ((tokens[:, :, None] // steps) % 4 - 2).float() / 2
    def project(x, name):
        key = "speaker_encoder." + name
        return linear(x, state[key + ".weight"], state[key + ".bias"])
    z = project(codes, "quantizer.project_out").transpose(1, 2).flatten(1)
    return project(z, "project")


@torch.inference_mode()
def role():
    from transformers import AutoTokenizer, AutoModelForCausalLM
    check(CODEC)
    check(WOLF)
    base = WOLF.parent
    tok = AutoTokenizer.from_pretrained(base, local_files_only=True, padding_side="left")
    lm = AutoModelForCausalLM.from_pretrained(base, local_files_only=True,
                                              use_safetensors=True).eval()
    lines = ["你听到什么声音了吗？", "我仔细想过了，这次肯定行！", "今天的天气看起来不错。",
             "等等，你先听我说。", "我们要不要再试一次？", "刚才有人来过这里吗？",
             "我打算明天早上过来。", "好吧，那就说定了。"]
    query = ["<|task_tts|><|start_content|>" + line +
             "<|end_content|><|start_global_token|>" for line in lines]
    inputs = tok(query, return_tensors="pt", padding=True)
    first = tok.convert_tokens_to_ids("<|bicodec_global_0|>")
    assert first == 151665 and tok.convert_tokens_to_ids("<|bicodec_global_4095|>") == first + 4095
    # No semantic or waveform tokens are requested.
    output = lm.generate(**inputs, max_new_tokens=32, do_sample=False,
                         pad_token_id=tok.pad_token_id, use_cache=True)
    indices = output[:, inputs.input_ids.shape[1]:] - first
    valid = ((indices >= 0) & (indices < 4096)).all(dim=1)
    print("Valid 32-token sequences", int(valid.sum()), "/", len(lines), flush=True)
    if indices.shape[1] != 32 or not valid.any():
        raise ValueError("Checkpoint does not predict Spark global tokens")
    indices = indices[valid]
    d = speaker(indices, load_file(CODEC))
    cosine = normalize(d) @ normalize(d).T
    medoid = int(cosine.mean(dim=1).argmax())
    print("Unique sequences", len(torch.unique(indices, dim=0)), "median candidate index", medoid,
          "cosine matrix", cosine, flush=True)
    np.savez("speaker-audit.npz", codes=indices.numpy(), embeddings=d.numpy(), medoid=medoid)
    np.savez(ROOT / "huitailang.npz", speaker=d[medoid:medoid+1].numpy())


if __name__ == "__main__":
    ROOT.mkdir(exist_ok=True)
    torch.set_num_threads(4)
    for item in sys.argv[1:] or ("encoder", "codec", "role"):
        {"encoder": encoder, "codec": codec, "role": role}[item]()
