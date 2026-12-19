"""Targeted regressions from the verified F01–F49 audit; no production data."""
import hashlib
import os

import numpy as np
import pytest
import soundfile as sf

from AudioEngine.worker_main import handle_request


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


@pytest.mark.parametrize("alias", ["same", "symlink", "hardlink", "other_source"])
def test_F01_worker_protects_source_identity(tmp_path, monkeypatch, alias):
    monkeypatch.delenv("AUDIOSTUDIO_LAUNCH_TOKEN", raising=False)
    source = tmp_path / "source.wav"
    mix = tmp_path / "master.wav"
    pcm = (0.2 * np.sin(2 * np.pi * 440 * np.arange(48000) / 48000)).astype("float32")
    sf.write(source, pcm, 48000)
    sf.write(mix, pcm * 0.5, 48000)
    target = source if alias in ("same", "other_source") else tmp_path / "alias.wav"
    if alias == "symlink":
        target.symlink_to(source)
    elif alias == "hardlink":
        os.link(source, target)
    before = digest(source)
    with pytest.raises(ValueError, match="Refusing to overwrite source"):
        handle_request({"op": "export.run", "inputPath": str(mix if alias == "other_source" else source), "destPath": str(target), "sourcePaths": [str(source)]})
    assert digest(source) == before
    assert not list(tmp_path.glob(".automix-export-*"))


def test_F01_normal_export_retains_source_and_verifies_output(tmp_path, monkeypatch):
    monkeypatch.delenv("AUDIOSTUDIO_LAUNCH_TOKEN", raising=False)
    source = tmp_path / "source.wav"
    destination = tmp_path / "export.wav"
    sf.write(source, np.zeros((48000, 2), dtype="float32"), 48000)
    before = digest(source)
    response = handle_request({"op": "export.run", "inputPath": str(source), "destPath": str(destination)})
    assert response["ok"] and response["export"]["verified"]
    assert sf.info(destination).frames == 48000
    assert digest(source) == before
    assert not list(tmp_path.glob(".automix-export-*"))

from AudioEngine.dsp import apply_effect
from AudioEngine.analyzer import extract_features, measure_loudness_bs1770
from AudioEngine.mastering import master_audio, compute_reference_similarity
from AudioEngine.mixer import mix_tracks
from AudioEngine.qc import run_qc
from AudioEngine.ai_adapters import run_dereverb_or_fallback


def tone(seconds=1.0, frequency=440, sr=48000):
    x = (0.2 * np.sin(2 * np.pi * frequency * np.arange(int(sr * seconds)) / sr)).astype("float32")
    return np.vstack([x, x])


def test_F13_offline_lookahead_keeps_last_impulse_and_timeline():
    x = np.zeros((2, 48000), dtype="float32")
    x[:, -40] = 0.5
    y, latency = apply_effect("limiter", x, 48000, {"limiter.lookahead": 2})
    assert y.shape == x.shape
    assert latency == 0  # Forward-looking offline gain is already time-aligned.
    assert np.argmax(np.abs(y[0])) == 48000 - 40
    assert y[0, -40] == pytest.approx(0.5)
    mastered = master_audio(x, 48000, "natural")["pcm"]
    assert mastered.shape == x.shape
    assert np.max(np.abs(mastered[:, -96:])) > 0.01


def test_F14_exact_antiphase_fails_qc_and_silence_is_not_measured():
    x = tone()
    x[1] *= -1
    features = extract_features(x, 48000)
    assert features["stereoMeasured"]
    assert features["correlation"] < -0.999
    assert features["monoLossDB"] > 100
    qc = run_qc(x, 48000)
    assert qc["overall"] == "FAIL"
    assert next(g for g in qc["gates"] if g["id"] == "mono_compatibility")["status"] == "FAIL"
    silence = run_qc(np.zeros_like(x), 48000)
    assert next(g for g in silence["gates"] if g["id"] == "stereo_correlation")["value"] == "not_measured"


def test_F15_percent_controls_and_consented_numeric_boundaries():
    x = tone()
    params = {"compressor.threshold": -30, "compressor.ratio": 4, "compressor.makeup": 0}
    wet, _ = apply_effect("compressor", x, 48000, {**params, "compressor.dryWet": 100})
    one_percent, _ = apply_effect("compressor", x, 48000, {**params, "compressor.dryWet": 1})
    assert np.allclose(one_percent, x * 0.99 + wet * 0.01, atol=1e-7)
    anti = x.copy(); anti[1] *= -1
    narrow, _ = apply_effect("stereo", anti, 48000, {"stereo.width": 3, "stereo.monoBass": False})
    assert np.allclose(narrow, anti * 0.03, atol=1e-7)
    unchanged, _ = apply_effect("timing", x, 48000, {"timing.stretch": 100}, permissions={"timing": True})
    assert np.array_equal(unchanged, x)
    boundary, _ = apply_effect("pitch", x, 48000, {"pitch.maxShift": 1200, "pitch.strength": 100}, permissions={"pitch": True})
    assert boundary.shape == x.shape and np.isfinite(boundary).all()
    # Boundary coverage only: pitch note/context correction has its own mandatory acceptance gate.


def test_F16_short_incompatible_reference_does_not_apply_eq():
    x = tone(frequency=80)
    reference = tone(frequency=10000)
    result = compute_reference_similarity(x, reference, 48000)
    assert not result["compatible"] and result["warning"] == "reference.tooShort"
    plain = master_audio(x, 48000, "natural")["pcm"]
    matched = master_audio(x, 48000, "natural", reference_pcm=reference)["pcm"]
    assert np.array_equal(plain, matched)
    long = tone(seconds=16)
    eligible = compute_reference_similarity(long, long, 48000, strength=0)
    assert eligible["compatible"]
    assert all(b["parametric_eq.gain"] == 0 for b in eligible["matchBands"])


def test_F24_worker_track_offset_is_applied(tmp_path, monkeypatch):
    monkeypatch.delenv("AUDIOSTUDIO_LAUNCH_TOKEN", raising=False)
    source = tmp_path / "offset-source.wav"
    sf.write(source, tone(seconds=0.5).T, 48000, subtype="FLOAT")
    outputs = []
    for offset in [0, 1000]:
        path = tmp_path / f"offset-{offset}.wav"
        response = handle_request({"op": "processing.mix", "qualityMode": "Fast", "tracks": [{"path": str(source), "id": "t", "offsetMs": offset}], "outputPath": str(path)})
        assert response["ok"]
        outputs.append(sf.read(path, always_2d=True)[0])
    assert len(outputs[1]) == len(outputs[0]) + 48000
    assert np.max(np.abs(outputs[1][:48000])) == 0
    assert np.allclose(outputs[1][48000:], outputs[0], atol=1e-6)


def test_F25_all_muted_preserves_timeline_length():
    pcm = tone(seconds=0.5)
    result = mix_tracks([{"id": "mute", "pcm": pcm, "muted": True}], 48000, quality_mode="Fast")
    assert result["pcm"].shape == pcm.shape
    assert not np.any(result["pcm"])


@pytest.mark.parametrize("shift", [20, -20, 48000, -48000])
def test_F26_signed_offset_does_not_wrap(shift):
    x = np.zeros((2, 48000), dtype="float32"); x[:, -5] = 0.5
    y, _ = apply_effect("offset_phase", x, 48000, {"offset_phase.offsetFrames": shift})
    assert y.shape == x.shape
    if shift > 0 or abs(shift) >= 48000:
        assert not np.any(y)
    else:
        assert np.argmax(y[0]) == 48000 - 5 + shift
        assert np.max(y) == 0.5


def test_F27_unmeasured_lra_is_never_fabricated():
    for pcm in [tone(), np.zeros((2, 48000), dtype="float32")]:
        gate = next(g for g in run_qc(pcm, 48000)["gates"] if g["id"] == "lra")
        assert gate["value"] == "not_measured"
        assert gate["status"] == "WARN"


@pytest.mark.parametrize("frames", [1, 16, 128, 256])
def test_F29_short_analysis_has_valid_windows_and_null_loudness(frames):
    x = np.full((2, frames), 0.1, dtype="float32")
    result = extract_features(x, 48000)
    assert result["frames"] == frames
    assert result["loudness"]["integratedLUFS"] is None
    assert result["loudness"]["reason"] == "clip_shorter_than_400ms"
    assert all(np.isfinite(result[k]) for k in ["truePeakDBTP", "rmsDBFS", "samplePeakDBFS"])


def test_F34_loudness_targets_are_used_and_reference_without_source_bypasses():
    x = tone(seconds=2)
    outputs = []
    for target in [-18, -10]:
        y, _ = apply_effect("loudness", x, 48000, {"loudness.targetLUFS": target})
        assert measure_loudness_bs1770(y, 48000)["integratedLUFS"] == pytest.approx(target, abs=0.01)
        outputs.append(y)
    assert not np.allclose(*outputs)
    bypass, latency = apply_effect("reference", x, 48000)
    assert latency == 0 and np.array_equal(x, bypass)


def test_F38_declip_dbfs_threshold_and_detect_only():
    x = np.clip(tone() * 6, -0.8, 0.8)
    repaired, _ = apply_effect("declip", x, 48000, {"declip.detectOnly": False, "declip.threshold": -2, "declip.strength": 100, "declip.headroom": 0})
    assert np.isfinite(repaired).all()
    assert np.max(np.abs(repaired - x)) > 0.01
    detected, _ = apply_effect("declip", x, 48000, {"declip.detectOnly": True})
    assert np.array_equal(detected, x)
    strength_zero, _ = apply_effect("declip", x, 48000, {"declip.detectOnly": False, "declip.strength": 0})
    assert np.array_equal(strength_zero, x)


@pytest.mark.parametrize("fmt", ["WAV", "FLAC"])
def test_F39_import_uses_real_format(tmp_path, monkeypatch, fmt):
    monkeypatch.delenv("AUDIOSTUDIO_LAUNCH_TOKEN", raising=False)
    source = tmp_path / ("source." + fmt.lower())
    sf.write(source, tone().T, 48000, format=fmt)
    result = handle_request({"op": "asset.import", "path": str(source)})
    assert result["format"] == fmt


def test_F40_dereverb_adapter_amount_is_canonical_percent():
    x = tone() + np.random.default_rng(42).normal(0, 0.01, (2, 48000)).astype("float32")
    off = run_dereverb_or_fallback(x, 48000, amount=0)["pcm"]
    actual = run_dereverb_or_fallback(x, 48000, amount=0.4)["pcm"]
    expected, _ = apply_effect("dereverb", x, 48000, {"dereverb.strength": 40})
    assert np.array_equal(off, x)
    assert np.allclose(actual, expected, atol=1e-7)
    assert np.max(np.abs(actual - x)) > 0.01
    with pytest.raises(ValueError):
        run_dereverb_or_fallback(x, 48000, amount=40)

@pytest.mark.parametrize("polarity,signs", [("normal", [1, 1]), ("invert_left", [-1, 1]), ("invert_right", [1, -1]), ("invert_all", [-1, -1])])
def test_S11_phase_polarity_uses_declared_enum(polarity, signs):
    x = tone()
    y, _ = apply_effect("offset_phase", x, 48000, {"offset_phase.polarity": polarity})
    assert np.array_equal(y, x * np.array(signs, dtype="float32")[:, None])

from AudioEngine.decision import detect_issues_and_plan


def test_F41_noise_and_click_producers_drive_real_detectors():
    sr = 48000
    rng = np.random.default_rng(42)
    noise = rng.normal(size=sr * 4).astype("float32")
    noise *= np.float32(10 ** (-35 / 20) / np.sqrt(np.mean(noise ** 2)))
    program = noise.copy()
    program[sr:] += tone(seconds=3)[0] * 0.5
    features = extract_features(np.vstack([program, program]), sr)
    assert features["noiseOnlyDurationSec"] >= 0.5
    assert features["noiseFloorDBFS"] == pytest.approx(-35, abs=1)
    assert features["snrDB"] < 25
    planned = detect_issues_and_plan("noise", "other", features)
    assert "noise_reduction" in {x["effect"] for x in planned["actions"]}
    clean = extract_features(tone(seconds=2), sr)
    assert clean["noiseFloorDBFS"] is None
    assert "noise_reduction" not in {x["effect"] for x in detect_issues_and_plan("clean", "other", clean)["actions"]}
    click = np.zeros((2, sr), dtype="float32")
    click[:, sr // 2:sr // 2 + 48] = 0.7
    clicks = extract_features(click, sr)
    assert clicks["clickCount"] == 1
    fixed, _ = apply_effect("declick", click, sr, {"declick.amount": 100, "declick.maxDuration": 5})
    assert np.max(np.abs(fixed)) < 0.01
    drum = np.zeros_like(click)
    t = np.arange(sr // 5) / sr
    drum[:, sr // 2:sr // 2 + len(t)] = 0.7 * np.exp(-t * 20) * np.cos(2 * np.pi * 100 * t)
    assert extract_features(drum, sr)["clickCount"] == 0

from AudioEngine.intent_parser import parse_intent

@pytest.mark.parametrize("text,goal,expected", [("không gian rộng hơn", "space", 65), ("bass 80%", "bass", 80), ("âm trầm mạnh hơn", "bass", 70), ("không tăng bass", "bass", 50), ("don't increase bass", "bass", 50), ("vocal 30%", "vocal", 30), ("space 75%", "space", 75)])
def test_F28_exact_intent_phrases_and_percentages(text, goal, expected):
    result = parse_intent(text)
    assert result["status"] == "INTENT_OK"
    assert result["goals"][goal] == expected
    assert result["styleTarget"] is None
    assert result["preservePitchTiming"]

@pytest.mark.parametrize("text", ["bass 101%", "bass -1%", "bass 80.5%", "program", "sample", "enable pitch timing"])
def test_F28_unsupported_input_never_changes_goals_or_consent(text):
    result = parse_intent(text)
    assert result["status"] == "INTENT_UNSUPPORTED"
    assert result["goals"] == dict(vocal=50, bass=50, space=50, punch=50)
    assert result["preservePitchTiming"]

from AudioEngine.plugin_probe import discover_plugins

def test_F45_custom_root_supports_both_registered_formats(tmp_path):
    for name in ["QA.vst3", "QA.component"]:
        (tmp_path / name).mkdir()
    items = [x for x in discover_plugins([str(tmp_path)]) if x["nativeId"].startswith(str(tmp_path))]
    assert {(x["name"], x["format"]) for x in items} == {("QA", "VST3"), ("QA", "AUv2")}


def test_V4_planner_declip_selects_repair_mode_and_preserves_detect_only():
    from AudioEngine.decision import detect_issues_and_plan
    from AudioEngine.dsp import clamp_params
    plan = detect_issues_and_plan('clipped', 'other', {'clipPlateaus': 12})
    action = next(a for a in plan['actions'] if a['effect'] == 'declip')
    assert clamp_params('declip', action['params'])['declip.detectOnly'] is False
    source = np.clip(tone(frequency=1000) * 8, -1, 1)
    original = source.copy()
    repaired, _ = apply_effect('declip', source, 48000, action['params'])
    assert not np.array_equal(repaired, source)
    assert np.isfinite(repaired).all() and repaired.shape == source.shape
    detected, _ = apply_effect('declip', source, 48000, {'declip.detectOnly': True})
    assert np.array_equal(detected, source) and np.array_equal(source, original)


def test_V4_planner_timing_uses_percent_and_does_not_enable_without_consent():
    from AudioEngine.decision import detect_issues_and_plan
    from AudioEngine.dsp import clamp_params
    features = {'clipPlateaus': 0}
    without = detect_issues_and_plan('track', 'lead_vocal', features)
    assert not any(a['effect'] in ('pitch', 'timing') for a in without['actions'])
    plan = detect_issues_and_plan('track', 'lead_vocal', features, permissions={'timing': True})
    action = next(a for a in plan['actions'] if a['effect'] == 'timing')
    assert action['params']['timing.stretch'] == 100
    assert clamp_params('timing', action['params'])['timing.stretch'] == 100
    source = tone(frequency=440)
    unchanged, _ = apply_effect('timing', source, 48000, action['params'], permissions={'timing': True})
    assert np.array_equal(unchanged, source)


def test_V5_pitch_max_shift_is_limit_and_preserves_in_tune_pcm():
    sr = 48000
    x = tone(seconds=1.0, frequency=440.0)
    y, lat = apply_effect("pitch", x, sr, {"pitch.maxShift": 200.0, "pitch.strength": 100.0}, permissions={"pitch": True})
    assert lat == 0 and y.shape == x.shape and np.isfinite(y).all()
    spec = np.abs(np.fft.rfft(y[0] * np.hanning(y.shape[1])))
    freqs = np.fft.rfftfreq(y.shape[1], 1.0 / sr)
    peak_hz = float(freqs[int(np.argmax(spec))])
    # maxShift caps correction; it must not force a +200c transposition.
    assert np.array_equal(y,x)
    assert abs(peak_hz-440.0)<1.0


def test_V5_mixer_masking_confidence_applies_only_on_time_overlap():
    sr = 48000
    vocal = tone(seconds=1.0, frequency=1200.0)
    # The masker must exceed the 0.30 threshold, not merely overlap in time.
    guitar = 2 * tone(seconds=1.0, frequency=1250.0)
    overlap_res = mix_tracks([
        {"id": "v", "pcm": vocal, "role": "lead_vocal", "offsetFrames": 0},
        {"id": "g", "pcm": guitar, "role": "guitar", "offsetFrames": 0},
    ], sr, quality_mode="Fast")
    assert any(f.get("confidence", 0) >= 0.8 for f in overlap_res["maskingFindings"])
    # A simultaneous resonance repair must not be doubled by another cut.
    repairs = [e for e in overlap_res["appliedEffects"] if e["targetId"] == "g"
               and e.get("type") in ("dynamic_eq", "parametric_eq") and e.get("origin") == "measured_plan"]
    assert len(repairs) == 1
    disjoint_res = mix_tracks([
        {"id": "v", "pcm": vocal, "role": "lead_vocal", "offsetFrames": 0},
        {"id": "g", "pcm": guitar, "role": "guitar", "offsetFrames": sr},
    ], sr, quality_mode="Fast")
    assert all(f.get("confidence", 0) < 0.8 for f in disjoint_res["maskingFindings"])


def test_V5_intent_giam_choi_and_bot_choi_supported():
    for phrase in ("giảm chói", "bớt chói", "less harsh"):
        parsed = parse_intent(phrase)
        assert parsed["status"] == "INTENT_OK"
        assert parsed["preservePitchTiming"] is True
        assert parsed["styleTarget"] == "Warm"


def test_V5_graph_non_gain_automation_and_eq_bands_no_double_apply():
    from AudioEngine.graph import render_processing_graph
    sr = 48000
    x = tone(seconds=0.5, frequency=1000.0)
    eff_bands = {
        "id": "e_eq", "type": "parametric_eq", "mode": "manual", "latencySamples": 0, "paramLocks": [],
        "params": {
            "parametric_eq.frequency": 1000.0, "parametric_eq.gain": 6.0, "parametric_eq.q": 1.0, "parametric_eq.filterType": "bell",
            "bands": [{"params": {"parametric_eq.frequency": 1000.0, "parametric_eq.gain": 6.0, "parametric_eq.q": 1.0, "parametric_eq.filterType": "bell"}}],
        },
    }
    out_bands, lat, _ = render_processing_graph(
        [{"id": "t1", "pcm": x, "groupBusId": "m", "effectIds": ["e_eq"], "gainDB": 0.0, "pan": 0.0}],
        sr, [{"id": "m", "type": "master", "parentBusId": None, "gainDb": 0.0, "pan": 0.0, "effectIds": []}],
        [eff_bands], [], [],
    )
    single_eq, _ = apply_effect("parametric_eq", x, sr, eff_bands["params"]["bands"][0]["params"], mode="manual")
    assert lat == 0 and np.allclose(out_bands, single_eq, atol=1e-5)

    eff_auto = {
        "id": "e_eq_auto", "type": "parametric_eq", "mode": "manual", "latencySamples": 0, "paramLocks": [],
        "params": {"parametric_eq.frequency": 1000.0, "parametric_eq.gain": 0.0, "parametric_eq.q": 1.0, "parametric_eq.filterType": "bell"},
    }
    lane = {
        "id": "l1", "effectId": "e_eq_auto", "targetParam": "parametric_eq.gain", "mode": "read",
        "bounds": [-18.0, 18.0], "smoothingMs": 25.0,
        "points": [{"frame": 0, "value": -6.0}, {"frame": x.shape[1] - 1, "value": 6.0}],
    }
    out_auto, _, _ = render_processing_graph(
        [{"id": "t1", "pcm": x, "groupBusId": "m", "effectIds": ["e_eq_auto"], "gainDB": 0.0, "pan": 0.0}],
        sr, [{"id": "m", "type": "master", "parentBusId": None, "gainDb": 0.0, "pan": 0.0, "effectIds": []}],
        [eff_auto], [], [lane],
    )
    assert out_auto.shape == x.shape and np.isfinite(out_auto).all()
    assert float(np.sqrt(np.mean(out_auto[:, -4000:] ** 2))) > float(np.sqrt(np.mean(out_auto[:, :4000] ** 2)))


def test_V5_snapshot_restore_only_produces_restored_audio(tmp_path):
    from AudioEngine.canonical_json import canonical_sha256
    from AudioEngine.snapshot_renderer import render_snapshot
    sr = 48000
    src_path = tmp_path / "noisy.wav"
    sig = tone(seconds=0.5, frequency=440.0) + 0.02
    sf.write(src_path, sig.T, sr, subtype="FLOAT")
    import hashlib
    sha = hashlib.sha256(src_path.read_bytes()).hexdigest()
    snap = {
        "schemaVersion": 5,
        "project": {"id": "p1", "sampleRate": sr},
        "assets": [{"id": "a1", "sha256": sha}],
        "tracks": [{"id": "t1", "assetId": "a1", "role": "lead_vocal", "gainDb": 0.0, "pan": 0.0, "renderMute": False, "groupBusId": "m", "effectIds": []}],
        "buses": [{"id": "m", "type": "master", "parentBusId": None, "gainDb": 0.0, "pan": 0.0, "effectIds": []}],
        "effects": [], "edges": [], "automation": [],
        "intent": {
            "task": "restore_only", "mode": "fast", "styleContext": "pop", "styleTarget": "natural",
            "intensity": 50, "preserveCharacter": True, "permissions": [],
            "loudness": {"targetLUFS": -14.0, "maxTruePeakDBTP": -1.0},
            "goals": {"vocal": 50, "bass": 50, "space": 50, "punch": 50},
        },
    }
    snap["snapshotHash"] = canonical_sha256(snap)
    res = render_snapshot(snap, {"a1": str(src_path)}, str(tmp_path / "out"))
    assert res["ok"] is True
    assert any(o["type"] == "restored_audio" for o in res["outputs"])
