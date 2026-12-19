"""Local AI Model Adapters & Graceful DSP Fallback (`00_MASTER_SPEC.md`, `01_EXECUTION_RULES.md`)."""

from __future__ import annotations

import hashlib
import os
from pathlib import Path
from typing import Any

import numpy as np

from .dsp import apply_effect


def verify_local_model_sha256(file_path: str, expected_sha256: str) -> dict[str, Any]:
    """Verify a local model artifact's SHA-256 without ever fabricating URLs or hashes."""
    path = Path(file_path)
    if path.is_symlink():
        return {"ok": False, "state": "CORRUPTED", "error": "model.invalidBundle"}
    if not path.exists():
        return {"ok": False, "state": "MISSING", "error": "model.fileNotFound"}
    h = hashlib.sha256()
    try:
        if path.is_dir():
            files = sorted(path.rglob("*"))
            regular_files = [file for file in files if file.is_file() and not file.is_symlink()]
            if not regular_files or any(file.is_symlink() for file in files):
                raise ValueError("model.invalidBundle")
            for file in regular_files:
                h.update(file.relative_to(path).as_posix().encode("utf-8"))
                with file.open("rb") as handle:
                    while chunk := handle.read(1 << 20):
                        h.update(chunk)
        else:
            with path.open("rb") as handle:
                while chunk := handle.read(1 << 20):
                    h.update(chunk)
    except (OSError, ValueError):
        return {"ok": False, "state": "CORRUPTED", "error": "model.unreadableArtifact"}
    actual = h.hexdigest().lower()
    matched = actual == expected_sha256.lower()
    return {
        "ok": matched,
        "state": "VERIFIED" if matched else "CORRUPTED",
        "actualSha256": actual,
        "expectedSha256": expected_sha256.lower(),
    }


def run_separation_or_fallback(
    pcm: np.ndarray,
    sr: int,
    model_path: str | None = None,
    expected_sha256: str | None = None,
) -> dict[str, Any]:
    """Run verified local ONNX/CoreML stem separation if available, else deterministic DSP fallback."""
    arr = pcm.astype(np.float32) if pcm.ndim == 2 else np.vstack([pcm, pcm]).astype(np.float32)
    if arr.shape[0] == 1:
        arr = np.vstack([arr, arr])

    if model_path is not None or expected_sha256 is not None:
        if not model_path or not expected_sha256:
            raise ValueError("model.verifiedArtifactRequired")
        if not verify_local_model_sha256(model_path, expected_sha256).get("ok"):
            raise ValueError("model.sha256Mismatch")
        ext = os.path.splitext(model_path)[1].lower()
        if ext not in (".onnx", ".mlpackage", ".mlmodelc", ".mlmodel"):
            raise ValueError("model.unsupportedFormat")
        try:
            if ext == ".onnx":
                import onnxruntime as ort  # type: ignore[import-not-found]
                sess = ort.InferenceSession(model_path, providers=["CPUExecutionProvider"])
                inp = sess.get_inputs()[0]
                values = sess.run(None, {inp.name: arr[None, :, :].astype(np.float32)})
                raw_out = values[0] if values else None
                backend = "onnx"
            else:
                import coremltools as ct  # type: ignore[import-not-found]
                model = ct.models.MLModel(model_path)
                spec = model.get_spec()
                pred = model.predict({spec.description.input[0].name: arr[None, :, :].astype(np.float32)})
                raw_out = next(iter(pred.values()), None)
                backend = "coreml"
        except ImportError as exc:
            raise ValueError("model.runtimeUnavailable") from exc
        except Exception as exc:
            raise ValueError("model.inferenceFailed") from exc
        # The current adapter's contract is vocals + instrumental. Reject other
        # layouts instead of inventing labels, replacing NaNs, or copying input.
        if not isinstance(raw_out, np.ndarray) or not np.isfinite(raw_out).all():
            raise ValueError("model.invalidOutput")
        if raw_out.ndim in (3, 4) and raw_out.shape[0] == 1:
            raw_out = raw_out[0]
        if raw_out.ndim not in (2, 3) or raw_out.shape[0] != 2 or raw_out.shape[-1] != arr.shape[-1]:
            raise ValueError("model.invalidOutput")
        if raw_out.ndim == 3 and raw_out.shape[1] not in (1, arr.shape[0]):
            raise ValueError("model.invalidOutput")
        return {"mode": backend, "stems": {"vocals": raw_out[0].astype(np.float32), "instrumental": raw_out[1].astype(np.float32)}}

    mid = 0.5 * (arr[0] + arr[1])
    side = 0.5 * (arr[0] - arr[1])
    vocal_band, _ = apply_effect("parametric_eq", mid[None, :], sr, {
        "parametric_eq.frequency": 2500.0,
        "parametric_eq.gain": 2.0,
        "parametric_eq.q": 0.8,
        "parametric_eq.filterType": "bell",
    })
    return {
        "mode": "dsp_fallback",
        "stems": {
            "vocals": vocal_band[0],
            "instrumental": (0.5 * (arr[0] + arr[1]) - 0.35 * vocal_band[0] + side).astype(np.float32),
        },
    }


def run_dereverb_or_fallback(pcm: np.ndarray, sr: int, amount: float = 0.4) -> dict[str, Any]:
    if not np.isfinite(amount) or not 0.0 <= amount <= 1.0:
        raise ValueError("dereverb.amount must be between 0 and 1")
    out, lat = apply_effect("dereverb", pcm, sr, {"dereverb.strength": amount * 100.0})
    return {"mode": "dsp_fallback", "pcm": out, "latencySamples": lat}
