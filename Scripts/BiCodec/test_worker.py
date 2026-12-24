"""Offline safety and stream tests. No voice models or audio devices required."""
from pathlib import Path
import hashlib
from tempfile import TemporaryDirectory
import unittest
import numpy as np
from worker import projection, Stream


class BiCodecWorkerTests(unittest.TestCase):
    def test_adapter_is_bound_to_one_voice(self):
        with TemporaryDirectory() as root:
            base = Path(root) / "base.npz"
            adapter = Path(root) / "local.npz"
            base.write_bytes(b"local model")
            digest = np.frombuffer(hashlib.sha256(base.read_bytes()).digest(), dtype=np.uint8)
            weight = np.zeros((8, 1024), np.float32)
            np.savez(adapter, base=digest, weight=weight, bias=np.zeros(8, np.float32))
            w, b = projection(adapter, base)
            self.assertEqual(tuple(w.shape), (8, 1, 1024))
            self.assertEqual(tuple(b.shape), (8,))
            base.write_bytes(b"other model")
            with self.assertRaises(ValueError):
                projection(adapter, base)
            base.write_bytes(b"local model")
            weight[0, 2] = np.nan
            np.savez(adapter, base=digest, weight=weight, bias=np.zeros(8, np.float32))
            with self.assertRaises(ValueError):
                projection(adapter, base)
            np.savez(adapter, base=digest, weight=weight[:, :32], bias=np.zeros(8, np.float32))
            with self.assertRaises(ValueError):
                projection(adapter, base)

    def test_quiet_input_never_amplifies_into_speech(self):
        stream = Stream(lambda x: np.full_like(x, 0.5))
        for _ in range(3):
            y = stream.convert(np.full(3200, 0.001, np.float32))
            self.assertEqual(y.shape, (3200,))
            self.assertLess(float(np.abs(y).max()), 1e-6)
        stream.reset()
        self.assertIsNone(stream.tail)
        self.assertFalse(stream.history.any())

    def test_numerical_failure_aborts(self):
        stream = Stream(lambda x: np.full_like(x, np.nan))
        with self.assertRaises(ValueError):
            stream.convert(np.zeros(3200, np.float32))


if __name__ == "__main__":
    unittest.main()
