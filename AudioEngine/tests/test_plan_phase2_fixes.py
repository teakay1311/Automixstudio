"""Phase 2 regression tests for REG-01, REG-06, BUG-08, BUG-09, BUG-11, BUG-12, BUG-19, BUG-31, and snapshot peaks64/preview."""

from __future__ import annotations

import hashlib
import json
import time
from pathlib import Path

import numpy as np
import pytest
import soundfile as sf

from AudioEngine.ai_adapters import run_separation_or_fallback, verify_local_model_sha256
from AudioEngine.canonical_json import canonical_sha256
from AudioEngine.dsp import apply_effect
from AudioEngine.graph import apply_persisted_chain
from AudioEngine.intent_parser import parse_intent
from AudioEngine.mixer import mix_tracks
from AudioEngine.plugin_probe import bundle_sha256, discover_plugins
from AudioEngine.snapshot_renderer import render_snapshot


def test_reg01_discover_plugins_computes_real_bundle_sha256(tmp_path: Path) -> None:
    plugin_bundle = tmp_path / "DemoEQ.vst3"
    (plugin_bundle / "Contents" / "MacOS").mkdir(parents=True)
    (plugin_bundle / "Contents" / "MacOS" / "DemoEQ").write_bytes(b"binary-payload-v1")
    found = discover_plugins(custom_roots=[str(tmp_path)])
    matches = [p for p in found if p["name"] == "DemoEQ"]
    assert len(matches) == 1
    assert matches[0]["availability"] == "present"
    assert matches[0]["fingerprint"] == bundle_sha256(plugin_bundle)


def test_reg06_ai_adapter_unsupported_format_and_empty_subdirs(tmp_path: Path) -> None:
    bad_file = tmp_path / "model.bin"
    bad_file.write_bytes(b"not-a-model")
    sha = hashlib.sha256(b"not-a-model").hexdigest()
    pcm = np.zeros((2, 512), dtype=np.float32)
    with pytest.raises(ValueError, match="model.unsupportedFormat"):
        run_separation_or_fallback(pcm, 48000, model_path=str(bad_file), expected_sha256=sha)

    empty_bundle = tmp_path / "empty.mlpackage"
    (empty_bundle / "Data" / "sub").mkdir(parents=True)
    ver = verify_local_model_sha256(str(empty_bundle), sha)
    assert ver["ok"] is False and ver["state"] == "CORRUPTED"


def test_bug08_mono_centered_mix_responds_to_space_goal() -> None:
    sr = 48000
    t = np.arange(sr // 2, dtype=np.float32) / sr
    sig = (0.2 * np.sin(2 * np.pi * 440.0 * t))[None, :]
    tracks = [
        {"id": "t1", "role": "lead_vocal", "pcm": sig, "gainDb": 0.0, "pan": 0.0},
        {"id": "t2", "role": "bass", "pcm": sig * 0.5, "gainDb": 0.0, "pan": 0.0},
    ]
    base = mix_tracks(tracks, sr, quality_mode="Fast", goals={"vocal": 50, "bass": 50, "space": 50, "punch": 50})["pcm"]
    wide = mix_tracks(tracks, sr, quality_mode="Fast", goals={"vocal": 50, "bass": 50, "space": 100, "punch": 50})["pcm"]
    assert float(np.max(np.abs(wide - base))) > 1e-4


def test_bug09_non_drywet_delay_and_reverb_automation_produces_signal() -> None:
    sr = 48000
    pcm = np.zeros((2, 24000), dtype=np.float32)
    pcm[:, 0] = 0.8

    delay_chain = [{"id": "d1", "type": "delay", "mode": "manual", "params": {"delay.time": 120.0, "delay.feedback": 40.0, "delay.dryWet": 100.0}, "paramLocks": [], "latencySamples": 0}]
    delay_lanes = [{"effectId": "d1", "targetParam": "delay.feedback", "mode": "manual", "interpolation": "linear", "smoothingMs": 20, "bounds": [0, 85], "points": [{"frame": 0, "value": 40.0}, {"frame": 23999, "value": 60.0}]}]
    d_out, _, _ = apply_persisted_chain(pcm, sr, delay_chain, delay_lanes)
    assert float(np.max(np.abs(d_out))) > 0.2

    rev_chain = [{"id": "r1", "type": "reverb", "mode": "manual", "params": {"reverb.decay": 1.8, "reverb.dryWet": 100.0}, "paramLocks": [], "latencySamples": 0}]
    rev_lanes = [{"effectId": "r1", "targetParam": "reverb.decay", "mode": "manual", "interpolation": "linear", "smoothingMs": 20, "bounds": [0.1, 8.0], "points": [{"frame": 0, "value": 1.2}, {"frame": 23999, "value": 2.4}]}]
    r_out, _, _ = apply_persisted_chain(pcm, sr, rev_chain, rev_lanes)
    assert float(np.max(np.abs(r_out))) > 0.05


def test_bug11_pitch_key_scale_snaps_out_of_scale_note_and_core_params_actuate() -> None:
    sr = 48000
    t = np.arange(sr, dtype=np.float32) / sr
    # C#4 (~277.18 Hz) is NOT in C major; scale-aware pitch correction must shift it toward C4 or D4
    csharp = (0.3 * np.sin(2 * np.pi * 277.1826 * t))[None, :]
    out_c_maj, _ = apply_effect(
        "pitch",
        csharp,
        sr,
        {"pitch.key": "C", "pitch.scale": "major", "pitch.maxShift": 150.0, "pitch.strength": 100.0},
        mode="auto",
        permissions={"pitch": True},
    )
    assert float(np.max(np.abs(out_c_maj - csharp))) > 1e-2

    # Saturation modes produce distinct harmonic shapes
    sat_tape, _ = apply_effect("saturation", np.vstack([csharp, csharp]), sr, {"saturation.drive": 60.0, "saturation.mode": "tape"})
    sat_tube, _ = apply_effect("saturation", np.vstack([csharp, csharp]), sr, {"saturation.drive": 60.0, "saturation.mode": "tube"})
    assert float(np.max(np.abs(sat_tape - sat_tube))) > 1e-3

    # De-esser wideband vs split mode differ
    sib = (0.2 * np.sin(2 * np.pi * 6500.0 * t) + 0.2 * np.sin(2 * np.pi * 300.0 * t))[None, :]
    de_split, _ = apply_effect("deesser", sib, sr, {"deesser.threshold": -30.0, "deesser.range": 10.0, "deesser.mode": "split"})
    de_wide, _ = apply_effect("deesser", sib, sr, {"deesser.threshold": -30.0, "deesser.range": 10.0, "deesser.mode": "wide"})
    assert float(np.max(np.abs(de_split - de_wide))) > 1e-3


def test_bug19_bare_not_louder_does_not_increase_loudness() -> None:
    res = parse_intent("not louder")
    assert res.get("loudnessDeltaLU", 0) == 0


def test_bug31_limiter_accelerated_and_respects_ceiling() -> None:
    sr = 48000
    rng = np.random.default_rng(7)
    pcm = (0.8 * rng.standard_normal((2, sr * 5))).astype(np.float32)
    t0 = time.perf_counter()
    out, lat = apply_effect("limiter", pcm, sr, {"limiter.ceiling": -1.0, "limiter.inputGain": 6.0})
    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    assert lat == 0 and np.isfinite(out).all()
    assert float(np.max(np.abs(out))) <= 10.0 ** (-1.0 / 20.0) + 1e-4
    assert elapsed_ms < 250.0, f"Limiter took too long: {elapsed_ms:.1f} ms"


def test_snapshot_renderer_emits_peaks64_and_supports_preview_region(tmp_path: Path) -> None:
    sr = 48000
    t = np.arange(sr * 2, dtype=np.float32) / sr
    wav = tmp_path / "src.wav"
    pcm = np.vstack([0.3 * np.sin(2 * np.pi * 440.0 * t), 0.3 * np.sin(2 * np.pi * 440.0 * t)]).T
    sf.write(wav, pcm, sr, subtype="FLOAT")
    sha = hashlib.sha256(wav.read_bytes()).hexdigest()
    snap_body = {
        "schemaVersion": 1,
        "project": {"id": "p1", "name": "Demo", "sampleRate": sr, "revision": 1},
        "intent": {
            "task": "mix_master",
            "mode": "fast",
            "styleTarget": "balanced",
            "intensity": 50,
            "goals": {"vocal": 50, "bass": 50, "space": 50, "punch": 50},
            "loudness": {"targetLUFS": -14.0, "maxTruePeakDBTP": -1.0},
            "permissions": [],
            "referenceId": None,
            "referenceStrength": 50,
        },
        "assets": [{"id": "a1", "sha256": sha, "channels": 2, "sampleRate": sr, "frames": sr * 2}],
        "tracks": [{"id": "tr1", "assetId": "a1", "role": "lead_vocal", "gainDb": 0.0, "pan": 0.0, "renderMute": False, "offsetFrames": 0, "groupBusId": "bus-master", "effectIds": []}],
        "buses": [{"id": "bus-master", "type": "master", "parentBusId": None, "gainDb": 0.0, "pan": 0.0, "effectIds": []}],
        "effects": [],
        "edges": [],
        "automation": [],
    }
    snap_body["snapshotHash"] = canonical_sha256(snap_body)
    res = render_snapshot(
        snap_body,
        {"a1": str(wav)},
        str(tmp_path / "out"),
        preview_region={"startFrame": 0, "endFrame": 24000},
        force_fast=True,
    )
    assert res["ok"] is True
    by_type = {o["type"]: o for o in res["outputs"]}
    assert len(by_type["mix"]["peaks64"]) == 64
    assert len(by_type["master"]["peaks64"]) == 64
    assert by_type["master"]["frames"] <= 24000
