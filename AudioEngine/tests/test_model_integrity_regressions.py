import hashlib
import sys
import types

import numpy as np
import pytest

from AudioEngine.ai_adapters import run_separation_or_fallback, verify_local_model_sha256


def test_c18_directory_model_hash_verifies_contents_and_detects_change(tmp_path):
    bundle = tmp_path / "QA.mlpackage"
    bundle.mkdir()
    weights = bundle / "weights.bin"
    weights.write_bytes(b"original")
    expected = hashlib.sha256(b"weights.bin" + b"original").hexdigest()
    assert verify_local_model_sha256(str(bundle), expected)["ok"] is True
    weights.write_bytes(b"changed")
    assert verify_local_model_sha256(str(bundle), expected)["state"] == "CORRUPTED"


def test_c18_directory_model_cannot_follow_external_symlink(tmp_path):
    bundle = tmp_path / "QA.mlpackage"
    bundle.mkdir()
    outside = tmp_path / "outside"
    outside.write_bytes(b"outside")
    (bundle / "weights.bin").symlink_to(outside)
    expected = hashlib.sha256(b"weights.bin" + b"outside").hexdigest()
    assert verify_local_model_sha256(str(bundle), expected)["ok"] is False


@pytest.mark.parametrize("failure", ["runtime", "inference", "nan", "shape"])
def test_c18_pinned_model_errors_never_report_dsp_as_ai(tmp_path, monkeypatch, failure):
    path = tmp_path / "QA.onnx"
    path.write_bytes(b"QA weights")
    if failure == "runtime":
        monkeypatch.setitem(sys.modules, "onnxruntime", None)
    else:
        class Session:
            def __init__(self, *a, **kw):
                if failure == "inference":
                    raise RuntimeError("QA backend failure")

            def get_inputs(self):
                return [types.SimpleNamespace(name="audio")]

            def run(self, *a):
                return [np.full((1, 2, 2, 128), np.nan, dtype=np.float32) if failure == "nan" else np.zeros((1, 4, 2, 128), dtype=np.float32)]

        monkeypatch.setitem(sys.modules, "onnxruntime", types.SimpleNamespace(InferenceSession=Session))
    with pytest.raises(ValueError, match="model\\."):
        run_separation_or_fallback(np.ones((2, 128), dtype=np.float32), 48000, str(path), hashlib.sha256(path.read_bytes()).hexdigest())


def test_c18_pinned_missing_model_never_falls_back(tmp_path):
    with pytest.raises(ValueError, match="model\\."):
        run_separation_or_fallback(np.ones((2, 128), dtype=np.float32), 48000, str(tmp_path / "missing.onnx"), "a" * 64)
