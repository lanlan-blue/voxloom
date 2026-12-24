"""Calibrate BiCodec's pre-quantization projection for 600 ms windows.
Use three speaker-disjoint folders of genuine 16 kHz mono WAVs. The teacher is the original
encoder on complete recordings, and no waveform is synthesized for training.
Only speech content is adapted; the speaker vector and decoder stay frozen.
"""
from pathlib import Path
import argparse
import hashlib
import numpy as np
from scipy.io import wavfile
import mlx.core as mx
from worker import BiCodec, ROOT, Stream, dense


def project(model, pcm):
    x = np.pad(pcm, (40, 40), mode="reflect")
    x = (x - x.mean()) / np.sqrt(x.var() + 1e-7)
    x = model.extract(mx.array(x.astype(np.float32)))
    x = model.backbone("encoder.encoder", 12, x)
    for i in range(2):
        x = model.backbone(f"encoder.downsample.{i}.1", 2, x * 3)
    x = dense(model.codec, "encoder.project", x)
    return np.array(x[0])


def features(model, folder):
    files=sorted(Path(folder).glob("*.wav"))
    if not files:
        raise ValueError("No input waveforms")
    data = []
    for i, path in enumerate(files):
        data.append(phrase(model,path))
        if i%8==0: print("processed",folder,i+1,len(files),flush=True)
    return [np.vstack(items) for items in zip(*data)]


def phrase(model, path):
    rate, audio = wavfile.read(path)
    if rate != 16000 or audio.dtype != np.int16 or audio.ndim != 1:
        raise ValueError("Expected 16kHz 16-bit PCM speech")
    if len(audio) < 3200 or not np.any(audio):
        raise ValueError("Expected a nonempty speech clip at least 200 ms long")
    audio = audio.astype(np.float32) / 32768
    audio = np.pad(audio, (0, (-len(audio)) % 320))
    expected = project(model, audio)
    frame = 320
    block = Stream.block // frame
    delay = Stream.delay // frame
    window = len(Stream(model).history) // frame
    short = np.pad(audio, ((window - block) * frame, (block + delay) * frame))
    target, query = [], []
    # Score the actual streaming windows. Exclude the partial tail used solely
    # to flush output when a live call stops.
    for end in range(block, len(expected) + delay + 1, block):
        left = max(0, end - delay - block)
        right = min(end - delay, len(expected))
        pcm = short[(end-block)*frame:(end-block+window)*frame]
        if np.mean(audio[left*frame:right*frame]**2) < 1e-7:
            continue
        start = window - end + left
        query.append(project(model, pcm)[start:start+right-left])
        target.append(expected[left:right])
    return np.vstack(query), np.vstack(target)


def metrics(pair, offset, book=None):
    x, y = pair
    x = x + offset
    sim = (x * y).sum(1) / (np.linalg.norm(x,axis=1) * np.linalg.norm(y,axis=1) + 1e-10)
    if book is None:
        return np.mean(sim)
    def quantize(z):
        return book[:, np.concatenate([(z[i:i+512] @ book).argmax(1)
                                        for i in range(0, len(z), 512)])]
    a, b = quantize(x), quantize(y)
    return np.mean(sim), np.mean((a*b).sum(0)), np.mean(np.all(a == b, axis=0))


def update(model, data):
    # Learn the residual of the final 1x1 convolution by regularized least squares.
    # The full-utterance teacher shares the same speech and microphone input as
    # the streaming student. No speech is synthesized for either side.
    layer = "quantizer.in_project"
    base = np.array(model.codec[layer + ".weight"])[:,0]
    bias = np.array(model.codec[layer + ".bias"])
    book = np.array(model.book)
    train, valid, test = data

    def teacher(features):
        return features @ base.T + bias

    x = train[0].astype(np.float64)
    y = (teacher(train[1])-teacher(train[0])).astype(np.float64)
    xm, ym = x.mean(axis=0), y.mean(axis=0)
    a, b = x - xm, y - ym
    gram = a.T @ a
    cross = a.T @ b
    std = np.trace(gram) / len(gram)
    validation = (teacher(valid[0]), teacher(valid[1]))
    score = metrics(validation, 0)
    best = None
    for factor in [100., 30., 10., 3., 1., .3, .1, .03, .01]:
        delta = np.linalg.solve(gram + np.eye(len(gram)) * (std * factor), cross)
        adj = ym - xm @ delta
        result = valid[0] @ delta + adj
        cos = metrics(validation, result)
        print("Validation", factor, "cosine", cos)
        if cos > score:
            score, best = cos, (delta.astype("f"), adj.astype("f"), factor)

    if best is None:
        raise ValueError("No candidate improved the validation score")
    delta, adj, factor = best
    print("Selected ridge",factor, "relative weight update",np.linalg.norm(delta)/np.linalg.norm(base))
    for name, (local, full) in zip(("train","valid","test"),data):
        pair = (teacher(local), teacher(full))
        print(name,len(local), metrics(pair, 0, book), "->",
              metrics(pair, local @ delta + adj, book))
    with (ROOT/"huitailang.npz").open("rb") as h:
        digest = np.frombuffer(hashlib.file_digest(h, "sha256").digest(), dtype=np.uint8)
    np.savez(ROOT/"huitailang.stream.npz", base=digest, weight=base+delta.T, bias=bias+adj)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("train")
    parser.add_argument("valid")
    parser.add_argument("test")
    args = parser.parse_args()
    model = BiCodec(ROOT, "huitailang")
    data = [features(model,p) for p in (args.train,args.valid,args.test)]
    update(model, data)
