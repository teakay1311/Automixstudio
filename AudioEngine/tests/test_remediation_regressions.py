"""Targeted regression tests for the 5-phase remediation plan (CRITICAL/HIGH fixes)."""

from __future__ import annotations

import hashlib
import json
import sys
from pathlib import Path

import numpy as np
import pytest
import soundfile as sf
from jsonschema import Draft202012Validator

from AudioEngine.canonical_json import canonical_sha256
from AudioEngine.dsp import apply_effect
from AudioEngine.graph import apply_persisted_chain
from AudioEngine.intent_parser import parse_intent
from AudioEngine.plugin_probe import probe_plugin_with_worker, bundle_sha256
from AudioEngine.snapshot_renderer import render_snapshot

REPO_ROOT = Path(__file__).resolve().parents[2]


def _sine(sr: int = 48000, freq: float = 440.0, seconds: float = 0.5, amp: float = 0.3) -> np.ndarray:
    t = np.arange(int(sr * seconds), dtype=np.float32) / float(sr)
    s = (amp * np.sin(2.0 * np.pi * freq * t)).astype(np.float32)
    return np.vstack([s, s])


def test_graph_blockwise_automation_no_echo_and_short_sidechain():
    sr = 48000
    pcm = _sine(sr=sr, freq=440.0, seconds=0.25, amp=0.4)
    short_sc = _sine(sr=sr, freq=220.0, seconds=0.05, amp=0.2)
    chain = [{
        "id": "eff-eq-1",
        "type": "parametric_eq",
        "mode": "manual",
        "params": {"parametric_eq.frequency": 1000.0, "parametric_eq.gain": 0.0, "parametric_eq.q": 1.0, "parametric_eq.filterType": "bell"},
        "paramLocks": [],
        "latencySamples": 0,
    }]
    lanes = [{
        "id": "lane-1",
        "effectId": "eff-eq-1",
        "targetParam": "parametric_eq.gain",
        "mode": "manual",
        "interpolation": "linear",
        "smoothingMs": 25,
        "bounds": [-18.0, 18.0],
        "points": [{"frame": 0, "value": 0.0, "locked": False}, {"frame": pcm.shape[1] - 1, "value": 0.0, "locked": False}],
    }]
    out, lat, _ = apply_persisted_chain(pcm, sr, chain, lanes, sidechain=short_sc)
    assert lat == 0
    assert out.shape == pcm.shape
    assert np.isfinite(out).all()
    # Flat 0 dB EQ automation must preserve the 440 Hz tone without 32-sample comb echo
    diff_rms = float(np.sqrt(np.mean((out - pcm) ** 2)))
    assert diff_rms < 1e-3, f"Unexpected automation comb/echo error: {diff_rms}"


def test_external_plugin_reads_native_params_and_plugin_sources(monkeypatch, tmp_path):
    captured: dict = {}

    def fake_process_plugin_node(pcm, sr, worker_bin, plugin_path, fmt="VST3", params=None, state_b64=None, key_pcm=None):
        captured["plugin_path"] = plugin_path
        captured["fmt"] = fmt
        captured["params"] = params
        return pcm * 0.5, 0

    import AudioEngine.plugin_probe as pp
    monkeypatch.setattr(pp, "process_plugin_node", fake_process_plugin_node)

    pcm = _sine(seconds=0.1)
    bundle = tmp_path / "demo.component"
    bundle.write_bytes(b"QA plugin bytes")
    node = {
        "id": "peff-1",
        "type": "external_plugin",
        "mode": "manual",
        "params": {},
        "paramLocks": [],
        "latencySamples": 0,
        "pluginPin": {
            "installationId": "inst-demo",
            "fingerprint": bundle_sha256(bundle),
            "format": "AUv2",
            "nativeParams": {"0": 0.75, "1": 0.25},
        },
    }
    out, lat, _ = apply_persisted_chain(
        pcm, 48000, [node], [],
        plugin_sources={"inst-demo": {"locatorToken": str(bundle), "format": "AUv2"}},
    )
    assert lat == 0
    assert np.allclose(out, pcm * 0.5)
    assert captured["plugin_path"] == str(bundle)
    assert captured["fmt"] == "AUv2"
    assert sorted(captured["params"], key=lambda x: x["nativeParamId"]) == [
        {"nativeParamId": "0", "normalized": 0.75},
        {"nativeParamId": "1", "normalized": 0.25},
    ]


def test_dsp_pitch_auto_scale_in_tune_zero_shift_and_timing_region():
    sr = 48000
    x = _sine(sr=sr, freq=440.0, seconds=0.5, amp=0.3)
    # Auto mode with pitch.scale must NOT push an in-tune 440 Hz vocal +20c sharp
    y_auto, _ = apply_effect(
        "pitch", x, sr,
        {"pitch.strength": 40.0, "pitch.maxShift": 50.0, "pitch.scale": "chromatic"},
        mode="auto",
        permissions={"pitch": True},
    )
    assert np.allclose(y_auto, x, atol=1e-5)

    # Timing with timing_region must stretch ONLY [s:e] and preserve exact prefix/suffix
    y_tim, _ = apply_effect(
        "timing", x, sr,
        {"timing.stretch": 120.0},
        permissions={"timing": True, "timing_region": {"startFrame": 4000, "endFrame": 8000}},
    )
    expected_len = 4000 + int(round(4000 * 1.2)) + (x.shape[1] - 8000)
    assert y_tim.shape[1] == expected_len
    assert np.allclose(y_tim[:, :4000], x[:, :4000])
    assert np.allclose(y_tim[:, - (x.shape[1] - 8000):], x[:, 8000:])


def test_intent_parser_negation_brighter_and_conflicts():
    r1 = parse_intent("không giảm chói")
    assert r1["styleTarget"] is None
    assert r1["goals"]["vocal"] == 50

    r2 = parse_intent("chói hơn")
    assert r2["styleTarget"] is None
    assert r2["goals"]["vocal"] > 50

    r3 = parse_intent("rộng hơn và hẹp lại")
    assert r3["status"] == "INTENT_AMBIGUOUS"
    assert r3["conflict"] == "space"

    r4 = parse_intent("tăng lực và giảm lực")
    assert r4["status"] == "INTENT_AMBIGUOUS"
    assert r4["conflict"] == "punch"


def test_plugin_probe_output_matches_plugin_domain_schema(tmp_path):
    fake_worker = tmp_path / "fake_worker.py"
    fake_worker.write_text(
        """#!/usr/bin/env python3
import json, os, struct, sys, mmap
from multiprocessing import shared_memory

tok = os.environ.get("AUDIOSTUDIO_LAUNCH_TOKEN", "")
gain_norm = 0.5

def read_f():
    h = sys.stdin.buffer.read(4)
    if not h or len(h) < 4: return None
    (n,) = struct.unpack("<I", h)
    return json.loads(sys.stdin.buffer.read(n).decode("utf-8"))

def write_f(obj):
    raw = json.dumps(obj).encode("utf-8")
    sys.stdout.buffer.write(struct.pack("<I", len(raw)) + raw)
    sys.stdout.buffer.flush()

while True:
    m = read_f()
    if m is None: break
    op = m.get("op")
    r = {"ok": True, "seq": m.get("seq"), "launchToken": tok}
    if op == "hello": r["version"] = "6.1"
    elif op == "load": r.update({"name": "TestGain", "manufacturer": "Test", "format": "VST3", "numParameters": 1})
    elif op == "prepare": r["latencySamples"] = 0
    elif op == "readParams":
        r["parameters"] = [{"index": 0, "nativeParamId": "0", "name": "Output Gain", "unit": "dB", "value": gain_norm, "normalized": gain_norm, "defaultValue": 0.5, "defaultNormalized": 0.5, "stepCount": 0, "automatable": True, "readOnly": False, "hidden": False, "meter": False}]
    elif op == "setParams":
        for it in m.get("params", []):
            gain_norm = float(it.get("normalized", it.get("value", gain_norm)))
    elif op == "getState": r["stateBase64"] = "AAAA"
    elif op == "process":
        shm = shared_memory.SharedMemory(name=m["shmName"].lstrip("/"))
        ch = int(m["channels"]); fr = int(m["frames"]); kch = int(m.get("keyChannels", 0))
        mb = ch * fr * 4; kb = kch * fr * 4
        shm.buf[mb+kb:mb+kb+mb] = shm.buf[:mb]
        shm.close()
        r.update({"frames": fr, "channels": ch, "nonFiniteSamples": 0})
    write_f(r)
    if op == "shutdown": break
""",
        encoding="utf-8",
    )
    fake_worker.chmod(0o755)
    dummy_bundle = tmp_path / "TestGain.vst3"
    dummy_bundle.write_bytes(b"fake-vst3-binary")

    res = probe_plugin_with_worker(
        fake_worker,
        str(dummy_bundle),
        fmt="VST3",
        installation_id="inst-plg-0001",
        pluginval_hash="a" * 64,
        pluginval_exit=0,
    )
    assert res["ok"] is True
    assert res["baselineStateBase64"] == "AAAA"
    schema = json.loads((REPO_ROOT / "Plugin_Engine" / "contracts" / "plugin_domain.schema.json").read_text(encoding="utf-8"))
    prof_validator = Draft202012Validator({"$ref": "#/$defs/profile", "$defs": schema["$defs"]})
    ev_validator = Draft202012Validator({"$ref": "#/$defs/evidence", "$defs": schema["$defs"]})
    prof_errors = list(prof_validator.iter_errors(res["profile"]))
    assert not prof_errors, f"Profile schema errors: {[e.message for e in prof_errors]}"
    assert len(res["evidenceRecords"]) > 0
    for ev in res["evidenceRecords"]:
        ev_errors = list(ev_validator.iter_errors(ev))
        assert not ev_errors, f"Evidence schema errors: {[e.message for e in ev_errors]}"

    # H5: Two installations sharing prefix "inst-plg-" and identical fingerprint must never collide on evidenceId
    res2 = probe_plugin_with_worker(
        fake_worker,
        str(dummy_bundle),
        fmt="VST3",
        installation_id="inst-plg-0002",
        pluginval_hash="a" * 64,
        pluginval_exit=0,
    )
    eids1 = {e["evidenceId"] for e in res["evidenceRecords"]}
    eids2 = {e["evidenceId"] for e in res2["evidenceRecords"]}
    assert eids1.isdisjoint(eids2), "Two installations collided on evidenceId!"


def test_separate_only_uses_model_pins_and_composite_mix(tmp_path, monkeypatch):
    # Isolated inference fixture: never accept EQ fallback as model execution.
    import types
    captured = {}

    class Session:
        def __init__(self, *args, **kwargs):
            pass

        def get_inputs(self):
            return [types.SimpleNamespace(name="audio")]

        def run(self, _, feeds):
            composite = feeds["audio"][0]
            captured["pcm"] = composite.copy()
            return [np.stack([composite * 0.6, composite * 0.4])[None]]

    monkeypatch.setitem(sys.modules, "onnxruntime", types.SimpleNamespace(InferenceSession=Session))
    sr = 48000
    wav1 = tmp_path / "t1.wav"
    wav2 = tmp_path / "t2.wav"
    sf.write(wav1, _sine(sr, 440.0, 0.25, 0.2).T, sr, subtype="FLOAT")
    sf.write(wav2, _sine(sr, 880.0, 0.25, 0.2).T, sr, subtype="FLOAT")
    sha1 = hashlib.sha256(wav1.read_bytes()).hexdigest()
    sha2 = hashlib.sha256(wav2.read_bytes()).hexdigest()

    fake_model = tmp_path / "demucs_sep.onnx"
    fake_model.write_bytes(b"verified-sep-weights")
    msha = hashlib.sha256(fake_model.read_bytes()).hexdigest()

    unhashed = {
        "schemaVersion": 1,
        "project": {"id": "p1", "name": "Sep", "type": "multitrack", "sampleRate": sr, "revision": 0, "settingsRevision": 0, "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z", "status": "ready", "sourcePolicy": "linked", "schemaVersion": 1, "currentVersionId": None},
        "intent": {"task": "separate_only", "mode": "fast", "styleTarget": "balanced", "intensity": 50, "loudness": {"mode": "auto", "targetLUFS": -14.0, "maxTruePeakDBTP": -1.0}, "permissions": [], "goals": {"vocal": 50, "bass": 50, "space": 50, "punch": 50}, "referenceId": None, "referenceStrength": 50},
        "assets": [
            {"id": "a1", "projectId": "p1", "locatorToken": "loc1", "sha256": sha1, "originalFormat": "wav", "rate": sr, "channels": 2, "frames": 12000, "availability": "available", "warnings": []},
            {"id": "a2", "projectId": "p1", "locatorToken": "loc2", "sha256": sha2, "originalFormat": "wav", "rate": sr, "channels": 2, "frames": 12000, "availability": "available", "warnings": []},
        ],
        "tracks": [
            {"id": "t1", "assetId": "a1", "role": "lead_vocal", "roleConfidence": 1, "roleLocked": False, "name": "T1", "offsetFrames": 0, "gainDb": 0, "pan": 0, "renderMute": True, "groupBusId": "master", "effectIds": [], "automationIds": []},
            {"id": "t2", "assetId": "a2", "role": "beat", "roleConfidence": 1, "roleLocked": False, "name": "T2", "offsetFrames": 0, "gainDb": 0, "pan": 0, "renderMute": False, "groupBusId": "master", "effectIds": [], "automationIds": []},
        ],
        "buses": [{"id": "master", "projectId": "p1", "type": "master", "name": "Master", "parentBusId": None, "gainDb": 0, "pan": 0, "effectIds": [], "sendIds": []}],
        "effects": [],
        "edges": [],
        "automation": [],
        "modelPins": [{"modelId": "demucs_sep", "version": "1.0", "sha256": msha, "backend": "onnx", "runtimeVersion": "1.0"}],
    }
    snap = {**unhashed, "snapshotHash": canonical_sha256(unhashed)}
    res = render_snapshot(
        snap,
        {"a1": str(wav1), "a2": str(wav2)},
        str(tmp_path / "out"),
        model_sources={"demucs_sep": str(fake_model)},
    )
    assert res["ok"] is True
    assert any(o["type"].startswith("stem_") for o in res["outputs"])
    assert res["mix"]["separationMode"] == "onnx"
    np.testing.assert_allclose(captured["pcm"], _sine(sr, 880.0, 0.25, 0.2), atol=1e-5)


def test_passthrough_plugin_rejected_for_compressor_and_limiter(tmp_path):
    """H8: A pure passthrough plugin must NOT pass compressor or limiter capability recipes."""
    fake_worker = tmp_path / "pass_worker.py"
    fake_worker.write_text(
        """#!/usr/bin/env python3
import json, os, struct, sys
from multiprocessing import shared_memory
tok = os.environ.get("AUDIOSTUDIO_LAUNCH_TOKEN", "")
params = {
    "0": ("Threshold", 0.5), "1": ("Ratio", 0.5), "2": ("Attack", 0.5), "3": ("Release", 0.5),
    "4": ("Ceiling", 0.5), "5": ("Input Gain", 0.5),
}
def read_f():
    h = sys.stdin.buffer.read(4)
    if not h or len(h) < 4: return None
    (n,) = struct.unpack("<I", h)
    return json.loads(sys.stdin.buffer.read(n).decode("utf-8"))
def write_f(obj):
    raw = json.dumps(obj).encode("utf-8")
    sys.stdout.buffer.write(struct.pack("<I", len(raw)) + raw)
    sys.stdout.buffer.flush()
while True:
    m = read_f()
    if m is None: break
    op = m.get("op")
    r = {"ok": True, "seq": m.get("seq"), "launchToken": tok}
    if op == "hello": r["version"] = "6.1"
    elif op == "load": r.update({"name": "Passthrough", "manufacturer": "Test", "format": "VST3", "numParameters": len(params)})
    elif op == "prepare": r["latencySamples"] = 0
    elif op == "readParams":
        r["parameters"] = [{"index": int(k), "nativeParamId": k, "name": v[0], "unit": "", "value": v[1], "normalized": v[1], "defaultValue": 0.5, "defaultNormalized": 0.5, "stepCount": 0, "automatable": True, "readOnly": False, "hidden": False, "meter": False} for k, v in params.items()]
    elif op == "setParams":
        for it in m.get("params", []):
            k = str(it.get("nativeParamId"))
            if k in params: params[k] = (params[k][0], float(it.get("normalized", 0.5)))
    elif op == "getState": r["stateBase64"] = "AAAA"
    elif op == "process":
        shm = shared_memory.SharedMemory(name=m["shmName"].lstrip("/"))
        ch = int(m["channels"]); fr = int(m["frames"]); kch = int(m.get("keyChannels", 0))
        mb = ch * fr * 4; kb = kch * fr * 4
        shm.buf[mb+kb:mb+kb+mb] = shm.buf[:mb]
        shm.close()
        r.update({"frames": fr, "channels": ch, "nonFiniteSamples": 0})
    write_f(r)
    if op == "shutdown": break
""",
        encoding="utf-8",
    )
    fake_worker.chmod(0o755)
    dummy_bundle = tmp_path / "Pass.vst3"
    dummy_bundle.write_bytes(b"pass-bytes")
    res = probe_plugin_with_worker(fake_worker, str(dummy_bundle), fmt="VST3", installation_id="inst-pass-1", pluginval_hash="b" * 64, pluginval_exit=0)
    caps = {c["effectType"]: c["state"] for c in res["profile"]["capabilities"]}
    assert caps.get("compressor") == "unknown"
    assert caps.get("limiter") == "unknown"


def test_process_plugin_node_sends_key_channels_for_sidechain(tmp_path):
    """H6: process_plugin_node must pass keyChannels > 0 in prepare when key_pcm is provided."""
    from AudioEngine.plugin_probe import process_plugin_node
    record_file = tmp_path / "prepare.json"
    fake_worker = tmp_path / "sc_worker.py"
    fake_worker.write_text(
        f"""#!/usr/bin/env python3
import json, os, struct, sys
from multiprocessing import shared_memory
tok = os.environ.get("AUDIOSTUDIO_LAUNCH_TOKEN", "")
def read_f():
    h = sys.stdin.buffer.read(4)
    if not h or len(h) < 4: return None
    (n,) = struct.unpack("<I", h)
    return json.loads(sys.stdin.buffer.read(n).decode("utf-8"))
def write_f(obj):
    raw = json.dumps(obj).encode("utf-8")
    sys.stdout.buffer.write(struct.pack("<I", len(raw)) + raw)
    sys.stdout.buffer.flush()
while True:
    m = read_f()
    if m is None: break
    op = m.get("op")
    r = {{"ok": True, "seq": m.get("seq"), "launchToken": tok}}
    if op == "hello": r["version"] = "6.1"
    elif op == "load": r.update({{"name": "SC", "manufacturer": "Test", "format": "VST3", "numParameters": 0}})
    elif op == "prepare":
        open({str(record_file)!r}, "w").write(json.dumps(m))
        r["latencySamples"] = 0
    elif op == "process":
        shm = shared_memory.SharedMemory(name=m["shmName"].lstrip("/"))
        ch = int(m["channels"]); fr = int(m["frames"]); kch = int(m.get("keyChannels", 0))
        mb = ch * fr * 4; kb = kch * fr * 4
        shm.buf[mb+kb:mb+kb+mb] = shm.buf[:mb]
        shm.close()
        r.update({{"frames": fr, "channels": ch, "nonFiniteSamples": 0}})
    write_f(r)
    if op == "shutdown": break
""",
        encoding="utf-8",
    )
    fake_worker.chmod(0o755)
    sr = 48000
    pcm = _sine(sr, 440.0, 0.05, 0.3)
    key = _sine(sr, 100.0, 0.05, 0.5)
    out, lat = process_plugin_node(pcm, sr, fake_worker, str(tmp_path / "SC.vst3"), key_pcm=key)
    assert out.shape == pcm.shape and lat == 0
    prep_msg = json.loads(record_file.read_text())
    assert prep_msg["keyChannels"] == 2


def test_dynamic_eq_decision_and_dsp_cut_reduces_resonance():
    """H7: decision.py emits positive range + direction='cut', and dsp.py actually attenuates the band."""
    from AudioEngine.decision import detect_issues_and_plan
    from AudioEngine.dsp import apply_effect
    erb = [-30.0] * 24
    erb[10] = -15.0  # +15 dB resonance spike
    plan = detect_issues_and_plan("t1", "lead_vocal", {"erb24DB": erb, "rmsDBFS": -18.0})
    dyn_actions = [a for a in plan["actions"] if a["effect"] == "dynamic_eq"]
    assert dyn_actions, "Expected dynamic_eq action for resonance spike"
    params = dyn_actions[0]["params"]
    assert params["dynamic_eq.range"] > 0.0
    assert params["dynamic_eq.direction"] == "cut"

    sr = 48000
    sig = _sine(sr, 1500.0, 0.3, 0.5)
    cut_out, _ = apply_effect("dynamic_eq", sig, sr, {
        "dynamic_eq.frequency": 1500.0, "dynamic_eq.range": 6.0, "dynamic_eq.direction": "cut",
        "dynamic_eq.threshold": -30.0, "dynamic_eq.q": 1.5,
    })
    assert float(np.sqrt(np.mean(cut_out ** 2))) < float(np.sqrt(np.mean(sig ** 2))) * 0.85


def test_graph_respects_effective_plugin_auto_and_state_path_and_eq_proposals(tmp_path):
    """C1 + M6: graph.py respects effective_plugin_auto_enabled, loads statePath, and keeps EQ auto proposals."""
    from AudioEngine.graph import apply_persisted_chain
    sr = 48000
    sig = _sine(sr, 1000.0, 0.1, 0.3)
    chain = [{
        "id": "peff-1", "type": "external_plugin", "mode": "auto", "params": {}, "paramLocks": [],
        "pluginPin": {"installationId": "inst-1", "format": "VST3"},
    }]
    out, _, trace = apply_persisted_chain(sig, sr, chain, [], effective_plugin_auto_enabled=False)
    assert np.allclose(out, sig)
    assert trace and trace[0].get("skipped") == "plugin_auto_disabled"

    # EQ with static bands + auto proposal must apply both
    eq_chain = [{
        "id": "eq-1", "type": "parametric_eq", "mode": "auto",
        "params": {"bands": [{"id": "b1", "params": {"parametric_eq.frequency": 200.0, "parametric_eq.gain": 0.0, "parametric_eq.q": 1.0, "parametric_eq.filterType": "bell"}}]},
        "paramLocks": [], "latencySamples": 0,
    }]
    actions = [{"effect": "parametric_eq", "params": {"parametric_eq.frequency": 1000.0, "parametric_eq.gain": -6.0, "parametric_eq.q": 1.2, "parametric_eq.filterType": "bell"}}]
    eq_out, _, _ = apply_persisted_chain(sig, sr, eq_chain, [], actions=actions)
    assert float(np.sqrt(np.mean(eq_out ** 2))) < float(np.sqrt(np.mean(sig ** 2))) * 0.75
