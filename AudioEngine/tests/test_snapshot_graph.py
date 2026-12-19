"""Audio assertions for persisted graph inputs, using isolated deterministic fixtures."""
import copy
import hashlib
import json
from pathlib import Path
import numpy as np
import pytest
import soundfile as sf
from AudioEngine.canonical_json import canonical_sha256
from AudioEngine.graph import automation_envelope, pan_and_gain
from AudioEngine.snapshot_renderer import render_snapshot

SR = 48000


def source_snapshot(tmp_path):
    fixture = json.loads((Path(__file__).resolve().parents[2] / "contracts/snapshot.example.json").read_text())
    n = 4800
    signal = np.sin(2 * np.pi * 1000 * np.arange(n) / SR).astype("float32")
    pcm = np.column_stack([signal * 0.1, signal * 0.05])
    source = tmp_path / "source.wav"
    sf.write(source, pcm, SR, subtype="FLOAT")
    checksum = hashlib.sha256(source.read_bytes()).hexdigest()
    fixture["project"].update(id="project", revision=0, sampleRate=SR)
    fixture["intent"].update(task="mix_only", mode="fast", intensity=0)
    fixture["assets"] = [{"id":"asset", "projectId":"project", "locatorToken":"source", "sha256":checksum,
                           "originalFormat":"wav", "rate":SR, "channels":2, "frames":n, "availability":"available", "warnings":[]}]
    fixture["tracks"] = [{"id":"track", "assetId":"asset", "name":"Tone", "role":"other", "roleConfidence":0,
                           "roleLocked":False, "offsetFrames":0, "gainDb":0, "pan":0, "renderMute":False,
                           "groupBusId":"master", "effectIds":[], "automationIds":[]}]
    fixture["buses"] = [{"id":"master", "projectId":"project", "type":"master", "name":"Master", "parentBusId":None,
                          "gainDb":0, "pan":0, "effectIds":[], "sendIds":[]}]
    fixture.update(effects=[], edges=[], automation=[], modelPins=[])
    return fixture, {"asset":str(source)}, pcm, checksum


def execute(snapshot, sources, destination):
    frozen = copy.deepcopy(snapshot)
    frozen.pop("snapshotHash", None)
    frozen["snapshotHash"] = canonical_sha256(frozen)
    result = render_snapshot(frozen, sources, str(destination))
    pcm, sr = sf.read(result["outputs"][0]["path"], dtype="float32", always_2d=True)
    assert sr == SR
    return pcm, result


def gain_node(identity, target, value, mode="manual"):
    return {"id":identity, "targetId":target, "type":"gain", "mode":mode, "params":{"gain.db":value},
            "paramLocks":["gain.db"], "schemaVersion":1, "latencySamples":0, "tailPolicy":"none"}


@pytest.mark.parametrize("change", ["gain", "automation", "mute", "offset"])
def test_V4_master_only_uses_frozen_graph_before_mastering(tmp_path, monkeypatch, change):
    snapshot, sources, original, checksum = source_snapshot(tmp_path)
    snapshot["intent"]["task"] = "master_only"
    expected = original.copy()
    if change in ("gain", "automation"):
        snapshot["effects"] = [gain_node("master-gain", "master", -6)]
        snapshot["buses"][0]["effectIds"] = ["master-gain"]
        if change == "gain":
            snapshot["tracks"][0]["gainDb"] = -3
            expected *= 10 ** (-9 / 20)
        else:
            snapshot["automation"] = [{"id":"master-lane", "effectId":"master-gain", "targetParam":"gain.db",
                "interpolation":"linear", "bounds":[-24,24], "smoothingMs":20, "mode":"manual",
                "points":[{"frame":0,"value":-12,"locked":True},{"frame":4799,"value":0,"locked":False}]}]
            expected *= np.power(10, automation_envelope(snapshot["automation"][0], len(original), SR)[:, None] / 20)
    elif change == "mute":
        snapshot["tracks"][0]["renderMute"] = True
        expected *= 0
    else:
        snapshot["tracks"][0]["offsetFrames"] = 480
        expected = np.pad(expected, ((480,0),(0,0)))
    captured = []
    def master(pcm, sr, **kwargs):
        captured.append(pcm.copy())
        return {"pcm":pcm, "safeLoudnessTargetLUFS":-14}
    monkeypatch.setattr("AudioEngine.snapshot_renderer.master_audio", master)
    frozen = copy.deepcopy(snapshot)
    output, result = execute(snapshot, sources, tmp_path / "master-only")
    assert len(captured) == 1
    assert captured[0].shape == expected.T.shape
    assert np.allclose(captured[0].T, expected, atol=1e-7)
    assert np.allclose(output, expected, atol=1e-7)
    assert [item["type"] for item in result["outputs"]] == ["master"]
    assert result["mix"]["candidatesEvaluated"] == 0
    assert snapshot == frozen
    assert hashlib.sha256(Path(sources["asset"]).read_bytes()).hexdigest() == checksum


@pytest.mark.parametrize("strength", [0, 50, 100])
def test_V4_snapshot_reference_is_verified_and_passed_without_mixing(tmp_path, monkeypatch, strength):
    snapshot, sources, original, checksum = source_snapshot(tmp_path)
    reference = tmp_path / "reference.wav"
    ref_pcm = (original * 0.3).astype("float32")
    sf.write(reference, ref_pcm, SR, subtype="FLOAT")
    snapshot["assets"].append({**snapshot["assets"][0], "id":"reference", "sha256":hashlib.sha256(reference.read_bytes()).hexdigest()})
    snapshot["intent"].update(task="mix_master", referenceId="reference", referenceStrength=strength)
    sources["reference"] = str(reference)
    captured = []
    def master(pcm, sr, **kwargs):
        captured.append(kwargs)
        assert np.allclose(pcm.T, original, atol=1e-7), "Reference is not a timeline track"
        return {"pcm":pcm, "safeLoudnessTargetLUFS":-14}
    monkeypatch.setattr("AudioEngine.snapshot_renderer.master_audio", master)
    execute(snapshot, sources, tmp_path / "with-reference")
    assert len(captured) == 1
    assert captured[0]["reference_strength"] == strength
    if strength:
        assert np.allclose(captured[0]["reference_pcm"].T, ref_pcm, atol=1e-7)
    else:
        assert captured[0]["reference_pcm"] is None
    assert hashlib.sha256(Path(sources["asset"]).read_bytes()).hexdigest() == checksum
    if strength:
        sf.write(reference, ref_pcm * 0.5, SR, subtype="FLOAT")
        with pytest.raises(ValueError, match="snapshot.referenceChanged"):
            execute(snapshot, sources, tmp_path / "changed-reference")
        assert not (tmp_path / "changed-reference").exists()


@pytest.mark.parametrize("mode,preserve,cap", [("off", False, 4), ("manual", True, 3), ("manual", False, 4)])
def test_master_reference_binding_respects_bypass_and_dynamics(tmp_path, monkeypatch, mode, preserve, cap):
    snapshot, sources, original, _ = source_snapshot(tmp_path)
    ref = tmp_path / "reference.wav"
    sf.write(ref, original * 0.25, SR, subtype="FLOAT")
    snapshot["assets"].append({**snapshot["assets"][0], "id":"ref", "sha256":hashlib.sha256(ref.read_bytes()).hexdigest()})
    sources["ref"] = str(ref)
    snapshot["intent"].update(task="master_only", referenceId="ref", referenceStrength=75)
    snapshot["effects"] = [{**gain_node("binding", "master", 0, mode), "type":"reference", "paramLocks":[],
                            "params":{"reference.referenceId":"ref", "reference.maxCorrection":4,
                                      "reference.strength":35, "reference.preserveDynamics":preserve}}]
    snapshot["buses"][0]["effectIds"] = ["binding"]
    if mode != "off":
        snapshot["effects"].append({**snapshot["effects"][0], "id":"inactive-binding", "mode":"off"})
        snapshot["buses"][0]["effectIds"].append("inactive-binding")
    calls = []
    def master(pcm, sr, **kwargs):
        calls.append(kwargs)
        return {"pcm":pcm, "safeLoudnessTargetLUFS":-14}
    monkeypatch.setattr("AudioEngine.snapshot_renderer.master_audio", master)
    audio, _ = execute(snapshot, sources, tmp_path / "result")
    assert np.allclose(audio, original, atol=1e-7)
    assert len(calls) == 1
    assert calls[0]["reference_strength"] == (0 if mode == "off" else 35)
    assert (calls[0]["reference_pcm"] is None) == (mode == "off")
    assert calls[0]["reference_max_correction"] == cap


@pytest.mark.parametrize("reason", ["missing", "timeline"])
def test_V4_snapshot_reference_rejects_invalid_scope_before_publication(tmp_path, reason):
    snapshot, sources, _, _ = source_snapshot(tmp_path)
    snapshot["intent"].update(task="master_only", referenceId="absent" if reason == "missing" else "asset", referenceStrength=50)
    with pytest.raises(ValueError, match="snapshot.referenceMissing" if reason == "missing" else "snapshot.referenceCannotBeTimelineSource"):
        execute(snapshot, sources, tmp_path / "rejected")
    assert not (tmp_path / "rejected").exists()


def test_F08_persisted_manual_parameters_and_off_mode_change_actual_audio(tmp_path):
    snapshot, sources, original, checksum = source_snapshot(tmp_path)
    snapshot["effects"] = [gain_node("gain", "track", -6, mode="off")]
    snapshot["tracks"][0]["effectIds"] = ["gain"]
    bypass, _ = execute(snapshot, sources, tmp_path / "off")
    assert np.allclose(bypass, original, atol=1e-7)
    snapshot["effects"][0]["mode"] = "manual"
    processed, result = execute(snapshot, sources, tmp_path / "manual")
    assert np.allclose(processed, original * 10 ** (-6 / 20), atol=1e-7)
    assert result["mix"]["appliedEffects"][0]["id"] == "gain"
    assert hashlib.sha256(Path(sources["asset"]).read_bytes()).hexdigest() == checksum


def test_F08_nested_bus_effect_and_pre_post_send_are_connected(tmp_path):
    snapshot, sources, original, _ = source_snapshot(tmp_path)
    snapshot["tracks"][0]["gainDb"] = -6
    fx = {**snapshot["buses"][0], "id":"fx", "type":"fx", "parentBusId":"master", "effectIds":["fx-gain"]}
    snapshot["buses"].append(fx)
    snapshot["effects"] = [gain_node("fx-gain", "fx", -6)]
    edge = {"id":"send", "sourceId":"track", "destId":"fx", "type":"send", "gainDb":-6, "prePost":"pre", "enabled":True}
    snapshot["edges"] = [edge]
    pre, _ = execute(snapshot, sources, tmp_path / "pre")
    gain = 10 ** (-6 / 20)
    assert np.allclose(pre, original * (gain + gain ** 2), atol=1e-7)
    snapshot["edges"][0]["prePost"] = "post"
    post, _ = execute(snapshot, sources, tmp_path / "post")
    assert np.allclose(post, original * (gain + gain ** 3), atol=1e-7)


def test_F08_gain_automation_uses_saved_points_and_smoothing(tmp_path):
    snapshot, sources, original, _ = source_snapshot(tmp_path)
    snapshot["effects"] = [gain_node("gain", "track", 0)]
    snapshot["tracks"][0]["effectIds"] = ["gain"]
    lane = {"id":"lane", "effectId":"gain", "targetParam":"gain.db", "interpolation":"linear", "bounds":[-24,24],
            "smoothingMs":20, "mode":"manual", "points":[{"frame":0,"value":-12,"locked":True},{"frame":2400,"value":0,"locked":False}]}
    snapshot["automation"] = [lane]
    processed, _ = execute(snapshot, sources, tmp_path / "automated")
    expected = original * np.power(10, automation_envelope(lane, len(original), SR)[:, None] / 20)
    assert np.allclose(processed, expected, atol=1e-7)
    assert snapshot["automation"][0]["points"][0] == {"frame":0,"value":-12,"locked":True}


def test_F08_detector_edge_changes_detection_without_adding_key_audio(tmp_path):
    snapshot, sources, original, _ = source_snapshot(tmp_path)
    key_pcm = np.sin(2 * np.pi * 2000 * np.arange(len(original)) / SR).astype("float32") * 0.8
    key_path = tmp_path / "key.wav"; sf.write(key_path, key_pcm, SR, subtype="FLOAT")
    key_asset = {**snapshot["assets"][0], "id":"key-asset", "channels":1,
                 "sha256":hashlib.sha256(key_path.read_bytes()).hexdigest()}
    snapshot["assets"].append(key_asset);sources["key-asset"] = str(key_path)
    snapshot["tracks"].append({**snapshot["tracks"][0], "id":"key-track", "assetId":"key-asset", "groupBusId":"key-bus"})
    snapshot["buses"].append({**snapshot["buses"][0], "id":"key-bus", "type":"fx", "parentBusId":None})
    node = {**gain_node("duck", "track", 0), "type":"sidechain", "paramLocks":[],
            "params":{"sidechain.threshold":-10,"sidechain.ratio":8,"sidechain.attack":1,"sidechain.release":20}}
    snapshot["effects"] = [node];snapshot["tracks"][0]["effectIds"] = ["duck"]
    dry, _ = execute(snapshot, sources, tmp_path / "no-key")
    snapshot["edges"] = [{"id":"key-edge","sourceId":"key-bus","destId":"track","type":"detector","gainDb":0,"prePost":"post","enabled":True}]
    ducked, _ = execute(snapshot, sources, tmp_path / "keyed")
    assert np.sqrt(np.mean(ducked ** 2)) < 0.8 * np.sqrt(np.mean(dry ** 2))
    assert np.max(np.abs(dry)) <= np.max(np.abs(original)) + 1e-6


@pytest.mark.parametrize("pan", [-1, 0, 1])
def test_S11_mono_panning_preserves_power_and_stereo_balance_preserves_other_channel(pan):
    mono = np.full((1, 100), 0.1, dtype="float32")
    output = pan_and_gain(mono, 0, pan)
    assert np.allclose(np.sum(output ** 2, axis=0), mono[0] ** 2, atol=1e-8)
    stereo = np.full((2, 100), 0.1, dtype="float32")
    balanced = pan_and_gain(stereo, 0, pan)
    assert np.array_equal(balanced[1 if pan >= 0 else 0], stereo[0])

from AudioEngine.analyzer import extract_features
from AudioEngine.decision import detect_issues_and_plan
from AudioEngine.dsp import apply_effect

@pytest.mark.parametrize("mains", [50,60])
def test_S03_hum_needs_inactive_local_peak_evidence_and_uses_measured_frequency(mains):
    time = np.arange(SR * 3) / SR
    hum = 0.001 * np.sin(2 * np.pi * mains * time) + 0.0003 * np.sin(2 * np.pi * mains * 2 * time)
    program = hum.copy()
    program[SR:] += 0.1 * np.sin(2 * np.pi * 1000 * time[SR:])
    features = extract_features(program[None,:].astype("float32"), SR)
    plan = detect_issues_and_plan("hum", "other", features, intensity=0)
    action = next(action for action in plan["actions"] if action["effect"] == "dehum")
    assert action["params"]["dehum.frequency"] == mains
    assert action["params"]["dehum.harmonics"] >= 2
    clean = np.sin(2 * np.pi * 1000 * time).astype("float32")[None,:] * 0.1
    no_hum = extract_features(clean, SR)
    assert not no_hum["humCandidates"]
    assert "dehum" not in {action["effect"] for action in detect_issues_and_plan("clean", "other", no_hum)["actions"]}


def test_F34_dehum_range_zero_is_identity_and_requested_depth_is_bounded():
    time = np.arange(SR * 2) / SR
    pcm = np.sin(2 * np.pi * 50 * time).astype("float32")[None,:] * 0.1
    dry,_ = apply_effect("dehum", pcm, SR, {"dehum.frequency":50,"dehum.harmonics":1,"dehum.range":0})
    assert np.array_equal(dry,pcm)
    processed,_ = apply_effect("dehum", pcm, SR, {"dehum.frequency":50,"dehum.harmonics":1,"dehum.range":6})
    ratio = np.sqrt(np.mean(processed[:,-SR:] ** 2) / np.mean(pcm[:,-SR:] ** 2))
    assert 20 * np.log10(ratio) == pytest.approx(-6, abs=0.1)


def test_followup_detector_reference_is_scheduled_without_becoming_audio_send(tmp_path):
    snapshot, sources, original, checksum = source_snapshot(tmp_path)
    # A muted route still supplies the selected detector's pre/post output; use a
    # silent bus as the audible sink so detector audio cannot enter the master.
    detector=copy.deepcopy(snapshot['tracks'][0]);detector.update(id='detector',name='Detector',gainDb=20,groupBusId='discard')
    snapshot['tracks'].append(detector)
    snapshot['buses'].append({'id':'discard','projectId':'project','type':'group','name':'Discard','parentBusId':None,'gainDb':0,'pan':0,'effectIds':[],'sendIds':[]})
    node={'id':'parallel','targetId':'track','type':'parallel_compression','mode':'manual',
          'params':{'parallel_compression.source':'detector','parallel_compression.threshold':-24,'parallel_compression.ratio':10,'parallel_compression.attack':1,'parallel_compression.dryWet':100},
          'paramLocks':[],'schemaVersion':1,'latencySamples':0,'tailPolicy':'none'}
    snapshot['tracks'][0]['effectIds']=['parallel'];snapshot['effects']=[node]
    output,_=execute(snapshot,sources,tmp_path/'with-detector')
    node['params']['parallel_compression.source']=None
    self_detected,_=execute(snapshot,sources,tmp_path/'self-detector')
    assert np.sqrt(np.mean(output**2)) < .4*np.sqrt(np.mean(self_detected**2))
    assert hashlib.sha256(Path(sources['asset']).read_bytes()).hexdigest()==checksum
    node['params']['parallel_compression.source']='master'
    with pytest.raises(ValueError,match='cycle|Cycle'):
        execute(snapshot,sources,tmp_path/'cycle')
    node['params']['parallel_compression.source']='deleted'
    with pytest.raises(ValueError,match='sourceUnavailable'):
        execute(snapshot,sources,tmp_path/'missing')
