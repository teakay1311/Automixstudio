"""Measured regressions for the approved existing audio/intent contracts."""
import json
from pathlib import Path

import numpy as np
import pytest
import soundfile as sf

from AudioEngine.analyzer import ERB_EDGES_HZ, measure_true_peak_dbtp
from AudioEngine.decision import detect_issues_and_plan
from AudioEngine.intent_parser import parse_intent
from AudioEngine.io_engine import compute_waveform_pyramid
from AudioEngine.mastering import master_audio
from AudioEngine.role_classifier import classify_track_role
from AudioEngine.worker_main import handle_request


@pytest.mark.parametrize("band", [2, 10, 21])
def test_c10_resonance_cuts_the_measured_erb_band(band):
    erb = [-50.0] * 24
    erb[band] = -30.0
    plan = detect_issues_and_plan("track", "other", {"erb24DB": erb})
    action = next(a for a in plan["actions"] if a["effect"] == "dynamic_eq")
    assert action["params"]["dynamic_eq.frequency"] == pytest.approx(float(np.mean(ERB_EDGES_HZ[band:band + 2])))


@pytest.mark.parametrize("text", ["don't make it louder", "không lớn hơn", "do not make it warm", "không đổi sang tự nhiên"])
def test_c19_negation_never_changes_loudness_or_style(text):
    intent = parse_intent(text)
    assert intent.get("loudnessDeltaLU", 0) == 0
    assert intent["styleTarget"] is None


def test_c19_partial_goals_and_unsupported_pitch_clause():
    result = parse_intent("more bass and correct pitch", {"vocal": 70})
    assert result["goals"]["vocal"] == 70
    assert result["goals"]["bass"] > 50
    assert result["status"] == "INTENT_PARTIAL"
    assert result["preservePitchTiming"] is True


@pytest.mark.parametrize("filename", ["silence.wav", "woodwind.wav"])
def test_c19_classifier_only_returns_registered_roles(filename):
    roles = json.loads((Path(__file__).parents[2] / "registries/role_profiles.json").read_text())
    assert classify_track_role(filename, {})["role"] in roles


def test_c19_processing_plan_only_locks_explicit_role_and_uses_intensity(monkeypatch):
    import AudioEngine.worker_main as worker
    calls = []
    monkeypatch.setattr(worker, "decode_float32_pcm", lambda *a, **k: (np.zeros((1, 100)), 48000, None))
    monkeypatch.setattr(worker, "extract_features", lambda *a, **k: {})
    original = worker.detect_issues_and_plan

    def capture(*args, **kwargs):
        calls.append((args, kwargs))
        return original(*args, **kwargs)

    monkeypatch.setattr(worker, "detect_issues_and_plan", capture)
    result = handle_request({"op": "processing.plan", "tracks": [{"id": "track", "path": "lead_vocal.wav", "role": "other", "roleLocked": False}], "intent": {"intensity": 0}})
    assert result["plans"][0]["role"] == "lead_vocal"
    assert calls[0][1]["intensity"] == 0


def test_d07_import_waveform_has_peaks_consumed_by_swift(tmp_path):
    pcm = np.zeros(4801, dtype=np.float32)
    pcm[-1] = 0.75
    path = tmp_path / "peak-at-end.wav"
    sf.write(path, pcm, 48000, subtype="FLOAT")
    result = handle_request({"op": "asset.import", "path": str(path)})
    waveform = result["waveform"]
    assert isinstance(waveform, dict)
    assert len(waveform["peaks64"]) == 64
    assert waveform["peaks64"][-1] == pytest.approx(0.75)
    assert max(pair[1] for pair in waveform["minMax240"]) == pytest.approx(0.75)


def test_d07_waveform_never_discards_tail_samples():
    pcm = np.zeros((1, 481), dtype=np.float32)
    pcm[0, -1] = 0.75
    assert max(pair[1] for pair in compute_waveform_pyramid(pcm)) == pytest.approx(0.75)


def test_c19_master_reports_the_last_target_actually_attempted(monkeypatch):
    import AudioEngine.mastering as mastering
    monkeypatch.setattr(mastering, "compute_lufs_and_tp", lambda *a, **k: (-14.0, 0.0))
    result = master_audio(np.full((2, 1024), 0.1, dtype=np.float32), 48000, target_lufs_override=-14)
    assert result["safeLoudnessTargetLUFS"] == -20.0


def test_c19_master_enforces_measured_intersample_true_peak():
    rng = np.random.default_rng(42)
    pcm = rng.uniform(-0.9, 0.9, size=(2, 24000)).astype(np.float32)
    result = master_audio(pcm, 48000, target_lufs_override=-9.0, tp_max_override=-1.0)
    measured = measure_true_peak_dbtp(result["pcm"], 48000)
    assert measured <= -1.0 + 0.001
    assert result["truePeakDBTP"] == pytest.approx(measured, abs=0.011)
