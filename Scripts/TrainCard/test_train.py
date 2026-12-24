"""Numerical tests. No microphone, recordings or downloads required."""
import base64
import os
from pathlib import Path
import tempfile
import unittest

import numpy as np
import torch

from corpus import Clip, duplicates, filter_speaker, split
from train import build_card, interpolate, write_new, load_backbones, pack_memory, predict, stream


class DataTests(unittest.TestCase):
    def test_dedupe_handles_shift_and_gain(self):
        rng = np.random.default_rng(2)
        values = rng.normal(size=12000)
        unit = lambda a: a / np.linalg.norm(a)
        self.assertTrue(duplicates(unit(values), unit(values[17:9000] * -0.7)))
        self.assertFalse(duplicates(unit(values), unit(rng.normal(size=8700))))

    def test_split_and_outliers(self):
        clips = [Clip(str(i), np.zeros(1), 200, np.ones(256)) for i in range(36)]
        a, b, c = split(clips, 42)
        self.assertEqual(len(set(x.digest for x in a + b + c)), 36)
        self.assertEqual([len(a), len(b), len(c)], [26, 5, 5])
        a[-1].embedding *= -1
        self.assertEqual(len(filter_speaker(a)), 25)
        with self.assertRaises(ValueError):
            split(a[:11], 0)

    def test_interpolation_clock(self):
        for step in (8, 16):
            a = torch.arange(step//2).float().reshape(2, 1, -1, 1)
            x = interpolate(a, step)
            self.assertEqual(tuple(x.shape), (step * 2, 1))
            self.assertEqual(x[step-1].item(), step//4 - 1)
            self.assertAlmostEqual(x[step].item(), step//4 - 0.75, places=5)
            self.assertEqual(x[-1].item(), step//2 - 1)

    def test_reject_regression_and_overwrite(self):
        scores = dict(baseline=0.22, loss=0.21, qualityBaseline=0.2, qualityLoss=0.2)
        with self.assertRaises(ValueError):
            build_card("a", torch.ones(256) / 16, 180., scores, {})
        scores.update(qualityLoss=float("nan"))
        with self.assertRaises(ValueError):
            build_card("a", torch.ones(256) / 16, 180., scores, {})
        with tempfile.TemporaryDirectory() as t:
            p = Path(t) / "a.voxvoice"
            write_new(p, {"first": True})
            self.assertEqual(p.stat().st_mode & 0o777, 0o600)
            with self.assertRaises(FileExistsError):
                write_new(p, {"second": True})
            self.assertIn("first", p.read_text())

    @unittest.skipUnless(os.getenv("VOXLOOM_TEST_CHECKPOINTS"), "Requires both cached checkpoints")
    def test_real_pretrained_layers(self):
        torch.manual_seed(7)
        torch.set_num_threads(2)
        for chunk, _, dit in load_backbones(Path(".build/export40/inputs").resolve()):
            speaker = torch.randn(256) / 8
            cond = torch.randn(1, 48, 256)
            x = torch.randn(1, 48, 80)
            self.assertFalse(any(p.requires_grad for p in dit.parameters()))
            self.assertEqual(len(base64.b64decode(pack_memory(dit, speaker))), 65536)
            for module in (dit.gtm.mlp_k, dit.gtm.mlp_v):
                module[2].bias.requires_grad_(True)
            predict(dit, speaker, cond, x).square().mean().backward()
            changed = {k for k, p in dit.named_parameters() if p.grad is not None and p.grad.norm() > 0}
            self.assertEqual(changed, {"gtm.mlp_k.2.bias", "gtm.mlp_v.2.bias"})
            y = stream(dit, speaker, cond, x, chunk)
            self.assertEqual(y.shape[1], (48-4)//chunk*chunk)
            self.assertTrue(torch.isfinite(y).all())


if __name__ == "__main__":
    unittest.main()
