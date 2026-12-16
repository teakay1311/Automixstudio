"""Subsystem 4 Verification: Mixing (M_ij + Optimizer), Mastering (9 Profiles + Reference), QC (10 Gates), Export (WAV/FLAC/MP3/AAC + TPDF), & AI Fallback."""

from __future__ import annotations

import hashlib
import os
import tempfile

import numpy as np

from AudioEngine.ai_adapters import run_dereverb_or_fallback, run_separation_or_fallback, verify_local_model_sha256
from AudioEngine.exporter import export_audio
from AudioEngine.mastering import MASTERING_PROFILES, compute_reference_similarity, master_audio
from AudioEngine.mixer import mix_tracks
from AudioEngine.qc import run_qc


def _make_tone(sr: int = 48000, dur_s: float = 1.5, freq: float = 440.0, amp: float = 0.25) -> np.ndarray:
    t = np.arange(int(sr * dur_s), dtype=np.float32) / float(sr)
    sig = (amp * np.sin(2.0 * np.pi * freq * t)).astype(np.float32)
    return np.vstack([sig, sig])


def test_mixer_masking_and_bounded_optimizer() -> None:
    sr = 48000
    vocal = _make_tone(sr, 1.5, 1200.0, 0.3)
    guitar = _make_tone(sr, 1.5, 1250.0, 0.60)  # Masks vocal around 1.2 kHz
    tracks = [
        {"id": "t_vox", "pcm": vocal, "role": "lead_vocal", "gainDB": 0.0, "pan": 0.0},
        {"id": "t_gtr", "pcm": guitar, "role": "guitar", "gainDB": 0.0, "pan": 0.2},
    ]
    res_fast = mix_tracks(tracks, sr, quality_mode="Fast")
    res_smart = mix_tracks(tracks, sr, quality_mode="Smart", goals={"vocal": 70})
    assert res_fast["candidatesEvaluated"] == 1
    assert 1 <= res_smart["candidatesEvaluated"] <= 6
    assert len(res_smart["maskingFindings"]) >= 1
    assert res_smart["score"]["total"] > 0.0


def test_mastering_9_profiles_reference_and_qc() -> None:
    sr = 48000
    mix = _make_tone(sr, 2.0, 220.0, 0.25) + _make_tone(sr, 2.0, 2000.0, 0.12)
    ref = _make_tone(sr, 2.0, 220.0, 0.25) + _make_tone(sr, 2.0, 2500.0, 0.15)
    assert len(MASTERING_PROFILES) == 9

    for name in MASTERING_PROFILES:
        res = master_audio(mix, sr, profile_name=name)
        assert res["truePeakDBTP"] <= res["tpMaxDB"] + 0.05

    ref_sim = compute_reference_similarity(mix, ref, sr)
    assert 0.0 <= ref_sim["similarity"] <= 1.0
    assert len(ref_sim["matchBands"]) == 4

    mastered = master_audio(mix, sr, profile_name="streaming_balanced", reference_pcm=ref)
    qc = run_qc(mastered["pcm"], sr, target_lufs=mastered["safeLoudnessTargetLUFS"], tp_max_db=-1.0)
    assert qc["gateCount"] == 10
    assert qc["overall"] in {"PASS", "WARN", "FAIL"}


def test_V4_master_reference_strength_reaches_existing_bounded_matcher(monkeypatch) -> None:
    from AudioEngine import mastering
    original = mastering.compute_reference_similarity
    received = []
    def matcher(*args, **kwargs):
        received.append(kwargs.get("strength"))
        return original(*args, **kwargs)
    monkeypatch.setattr(mastering, "compute_reference_similarity", matcher)
    pcm = _make_tone(dur_s=0.5)
    baseline = master_audio(pcm, 48000)
    for strength in (0, 50, 100):
        result = master_audio(pcm, 48000, reference_pcm=pcm, reference_strength=strength)
        if strength == 0:
            assert np.array_equal(result["pcm"], baseline["pcm"])
        else:
            assert received[-1] == strength
            assert all(abs(band["parametric_eq.gain"]) <= 3 * strength / 100 for band in result["reference"]["matchBands"])
    assert received == [50, 100]


def test_export_all_formats_atomic_and_ai_fallback() -> None:
    sr = 48000
    pcm = _make_tone(sr, 1.0, 440.0, 0.3)
    with tempfile.TemporaryDirectory() as tmp:
        for fmt, ext, target_sr, bits in [
            ("WAV", "wav", 48000, 24),
            ("FLAC", "flac", 44100, 16),
            ("MP3", "mp3", 48000, 24),
            ("AAC", "m4a", 48000, 24),
        ]:
            out = os.path.join(tmp, f"master.{ext}")
            info = export_audio(pcm, sr, out, fmt=fmt, target_sr=target_sr, bit_depth=bits, tp_max_db=-1.0)
            assert os.path.isfile(out)
            assert info["verified"] is True
            assert info["bytes"] > 0

        # Model SHA-256 verification
        dummy = os.path.join(tmp, "weights.bin")
        with open(dummy, "wb") as f:
            f.write(b"automix-model-weights")
        sha = hashlib.sha256(b"automix-model-weights").hexdigest()
        assert verify_local_model_sha256(dummy, sha)["ok"] is True
        assert verify_local_model_sha256(dummy, "0" * 64)["ok"] is False

    sep = run_separation_or_fallback(pcm, sr)
    assert sep["mode"] == "dsp_fallback"
    assert "vocals" in sep["stems"] and "instrumental" in sep["stems"]
    derev = run_dereverb_or_fallback(pcm, sr)
    assert derev["mode"] == "dsp_fallback"
