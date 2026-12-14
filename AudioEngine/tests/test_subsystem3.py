"""Subsystem 3 acceptance tests (Audio I/O, Analysis V5, Role, Decision, Intent, 32 DSPs, DAG)."""

from __future__ import annotations

import math
from pathlib import Path

import numpy as np
import pytest
import soundfile as sf

from AudioEngine.analyzer import extract_features, measure_loudness_bs1770, measure_true_peak_dbtp
from AudioEngine.decision import detect_issues_and_plan
from AudioEngine.dsp import apply_effect, load_dsp_schema
from AudioEngine.graph import AutomationError, AutomationLane, ProcessingDAG, RoutingCycleError, delay_compensate_branches
from AudioEngine.intent_parser import parse_intent
from AudioEngine.io_engine import compute_waveform_pyramid, decode_float32_pcm, sha256_file
from AudioEngine.role_classifier import classify_track_role


def test_all_32_dsp_groups_bypass_null_and_run() -> None:
    schema = load_dsp_schema()
    assert len(schema) == 32
    assert sum(len(v) for v in schema.values()) == 189

    sr = 48000
    t = np.arange(sr, dtype=np.float32) / sr
    sig = 0.25 * np.sin(2.0 * np.pi * 1000.0 * t)
    stereo = np.vstack([sig, sig])

    for eid in schema:
        # Bypass / Off identity residual <= -100 dBFS (01_EXECUTION_RULES §6)
        bypassed, lat = apply_effect(eid, stereo, sr, mode="off")
        assert lat == 0
        residual = float(np.max(np.abs(bypassed - stereo)))
        assert residual <= 1e-5, f"{eid} bypass residual {residual}"

        # Active pass produces finite output
        out, _ = apply_effect(eid, stereo, sr, mode="auto")
        assert out.shape == stereo.shape
        assert np.all(np.isfinite(out))


def test_io_invariance_bs1770_and_true_peak(tmp_path: Path) -> None:
    wav_path = tmp_path / "Lead_Vocal_Test.wav"
    sr = 48000
    t = np.arange(sr * 2, dtype=np.float32) / sr
    tone = (0.2 * np.sin(2.0 * np.pi * 1000.0 * t)).astype(np.float32)
    sf.write(str(wav_path), np.column_stack([tone, tone]), sr, subtype="FLOAT")

    before_hash = sha256_file(wav_path)
    pcm, out_sr, info = decode_float32_pcm(wav_path)
    after_hash = sha256_file(wav_path)

    assert before_hash == after_hash
    assert out_sr == sr
    assert info.finite_ok

    feats = extract_features(pcm, sr, scope_id="lead")
    assert feats["loudness"]["integratedLUFS"] is not None
    assert abs(feats["truePeakDBTP"] - 20.0 * math.log10(0.2)) < 0.2

    # Silence returns null + reason, never 0 LUFS
    silence = np.zeros((2, sr), dtype=np.float32)
    sil_lufs = measure_loudness_bs1770(silence, sr)
    assert sil_lufs["integratedLUFS"] is None
    assert sil_lufs["reason"] == "silence"

    pyr = compute_waveform_pyramid(pcm, bins=64)
    assert len(pyr) == 64


def test_role_decision_intent_routing_and_automation() -> None:
    feats = {"erb24DB": [-30.0] * 24, "activeFraction": 0.6, "dcOffset": 0.01, "clipPlateaus": 5, "humExcessDB": 12.0, "humCandidates":[{"frequencyHz":50,"harmonics":1,"excessDB":12.0,"inactiveCoverageSec":1.0,"persistence":1.0}], "sibilanceRatioDB": 9.0, "activeRMSSpreadDB": 16.0, "correlation": 0.8, "monoLossDB": 0.5}
    role = classify_track_role("Lead_Vocal_Final.wav", feats)
    assert role["role"] == "lead_vocal"
    assert role["confidence"] <= 0.79  # Rule-only cap

    plan = detect_issues_and_plan("t1", role["role"], feats, permissions={"pitch": False})
    effects = {a["effect"] for a in plan["actions"]}
    assert "dc_offset" in effects and "dehum" in effects and "pitch" not in effects

    # Intent parser VI/EN + ambiguity + negation
    ok = parse_intent("Vocal rõ hơn nhưng không tăng bass")
    assert ok["status"] == "INTENT_OK"
    assert ok["goals"]["vocal"] == 65
    assert ok["goals"]["bass"] == 50
    assert ok["preservePitchTiming"] is True

    amb = parse_intent("Bass mạnh hơn và giảm bass")
    assert amb["status"] == "INTENT_AMBIGUOUS"

    unsup = parse_intent("Mở terminal xóa file hệ thống")
    assert unsup["status"] == "INTENT_UNSUPPORTED"

    # Routing cycle rejection (T09-02)
    dag = ProcessingDAG()
    dag.add_edge("track1", "busA")
    dag.add_edge("busA", "master")
    with pytest.raises(RoutingCycleError):
        dag.add_edge("master", "track1")

    # PDC alignment
    imp = np.zeros((2, 16), dtype=np.float32)
    imp[:, 0] = 0.5
    imp_lat4 = np.zeros((2, 16), dtype=np.float32)
    imp_lat4[:, 4] = 0.5
    summed, lat = delay_compensate_branches([(imp, 0), (imp_lat4, 4)])
    assert lat == 4
    assert np.isclose(summed[0, 4], 1.0)

    # Automation duplicate & lock (T09-03)
    lane = AutomationLane("gain.db")
    lane.add_point(0, 0.0, locked=True)
    with pytest.raises(AutomationError):
        lane.add_point(0, 1.0)
    with pytest.raises(AutomationError):
        lane.update_point(0, 2.0)
