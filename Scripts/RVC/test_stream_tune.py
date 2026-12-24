"""Offline checks for RVC stream calibration. No recordings or MLX needed."""
import hashlib
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
import wave

import numpy as np
from stream_tune import fit, utterances
from worker import load_projection, ROLES, run


class CalibrationTest(unittest.TestCase):
    def test_projection_is_bound_to_pretrained_weights(self):
        with TemporaryDirectory() as tmp:
            model, tuned = Path(tmp) / "source.npz", Path(tmp) / "stream.npz"
            model.write_bytes(b"model")
            digest = np.frombuffer(hashlib.sha256(model.read_bytes()).digest(), np.uint8)
            w = np.zeros((192, 768), np.float32)
            np.savez(tuned, projection=w, base=digest)
            np.testing.assert_equal(load_projection(tuned, model), w)
            model.write_bytes(b"other")
            with self.assertRaises(ValueError):
                load_projection(tuned, model)
            model.write_bytes(b"model")
            for invalid in (w[:-1], w.astype(np.float64), w + np.inf):
                np.savez(tuned, projection=invalid, base=digest)
                with self.assertRaises(ValueError):
                    load_projection(tuned, model)

    def test_heldout_has_no_influence_on_fit(self):
        rng = np.random.default_rng(4)
        w = np.eye(5, dtype=np.float32)
        x = rng.normal(size=(128, 5)).astype(np.float32)
        data = {k: (x, 1.2*x) for k in ("train", "dev", "test")}
        tuned = fit(w, data)
        data["test"] = (x, -x)
        np.testing.assert_equal(tuned, fit(w, data))
        self.assertGreater(np.linalg.norm(tuned-w), 0.)
        self.assertLessEqual(np.linalg.norm(tuned-w)/np.linalg.norm(w), 0.10001)
        data["dev"] = (x, x)
        with self.assertRaises(ValueError):
            fit(w, data)

    def test_reject_duplicate_recordings(self):
        with TemporaryDirectory() as tmp:
            for i, split in enumerate(["train", "dev", "test"]):
                path = Path(tmp) / split
                path.mkdir()
                with wave.open(str(path / f"{i}.wav"), "wb") as f:
                    f.setparams((1, 2, 16000, 16000, "NONE", ""))
                    f.writeframes(bytes(32000))
            with self.assertRaisesRegex(ValueError, "different recording"):
                list(utterances(Path(tmp)))

    def test_role_validation_precedes_engine_loading(self):
        self.assertTrue({"labixiaoxin", "sunwukong", "xiongda", "xionger",
                         "guangtouqiang", "huitailang"}.issubset(ROLES))
        with self.assertRaises(ValueError):
            run("../sunwukong", 48000, None, None)


if __name__ == "__main__":
    unittest.main()
