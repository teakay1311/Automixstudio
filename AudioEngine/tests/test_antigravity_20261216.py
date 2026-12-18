"""Focused regressions for Antigravity findings, using disposable files and synthetic proof."""
import copy
import hashlib
import importlib.util
import sys
from pathlib import Path

import numpy as np
import pytest
import soundfile as sf

from AudioEngine import plugin_probe, worker_main
from Plugin_Engine import semantic_validator as semantic


@pytest.mark.parametrize("alias", ["direct", "symlink", "hardlink"])
def test_R20_mix_rejects_every_source_alias_before_processing(tmp_path, monkeypatch, alias):
    source = tmp_path / "source.wav"
    sf.write(source, np.zeros((64, 2), np.float32), 48000, subtype="FLOAT")
    before = source.read_bytes()
    target = source if alias == "direct" else tmp_path / "alias.wav"
    if alias == "symlink":target.symlink_to(source)
    if alias == "hardlink":target.hardlink_to(source)
    calls = []
    monkeypatch.setattr(worker_main, "mix_tracks", lambda *a, **k: calls.append(True))
    with pytest.raises(ValueError, match="source asset"):
        worker_main.handle_request({"op": "processing.mix", "tracks": [{"path": str(source)}], "outputPath": str(target)})
    assert source.read_bytes() == before
    assert calls == []


def test_R20_mix_write_failure_preserves_existing_output_and_cleans_temp(tmp_path, monkeypatch):
    source, output = tmp_path / "source.wav", tmp_path / "output.wav"
    sf.write(source, np.zeros((64, 2), np.float32), 48000, subtype="FLOAT")
    output.write_bytes(b"old export")
    monkeypatch.setattr(worker_main, "mix_tracks", lambda *a, **k: {"pcm": np.zeros((2, 64), np.float32)})
    def fail_write(path, *args, **kwargs):
        Path(path).write_bytes(b"partial")
        raise OSError("injected disk fault")
    monkeypatch.setattr(worker_main.sf, "write", fail_write)
    with pytest.raises(OSError, match="disk fault"):
        worker_main.handle_request({"op": "processing.mix", "tracks": [{"path": str(source)}], "outputPath": str(output)})
    assert output.read_bytes() == b"old export"
    assert sorted(p.name for p in tmp_path.iterdir()) == ["output.wav", "source.wav"]


def semantic_fixture(kind="gain"):
    # Reuse the reference fixture without making its flat module import a production dependency.
    folder = Path(__file__).resolve().parents[2] / "Plugin_Engine"
    spec = importlib.util.spec_from_file_location("_ag_semantic_fixture", folder / "test_semantic.py")
    module = importlib.util.module_from_spec(spec)
    sys.path.insert(0, str(folder))
    try:spec.loader.exec_module(module)
    finally:sys.path.pop(0)
    profile, records = module.fixture()
    if kind == "gain":return module, profile, records
    cap = profile["capabilities"][0]
    cap["effectType"] = kind
    canonical = "parametric_eq.gain" if kind == "parametric_eq" else "limiter.inputGain"
    cap["mappings"][0]["canonicalId"] = canonical
    cap["fixedCanonical"] = ({"parametric_eq.frequency": 1000, "parametric_eq.q": 1, "parametric_eq.filterType": "bell"}
                              if kind == "parametric_eq" else {"limiter.ceiling": -1})
    metrics = semantic.REC[kind]["metrics"]
    records = []
    mapping = cap["mappings"][0]
    mapping["evidenceIds"] = []
    for metric, expected in metrics.items():
        for value in ([-3, 0, 3] if metric == "mapping_roundtrip_normalized" else [None]):
            for repeat in [0, 1]:
                evidence = {"evidenceId": f"e{len(records)}", "installationId": "i", "fingerprint": module.H,
                    "environmentHash": profile["environmentHash"], "testId": "fixture", "outcome": "pass", "context": module.CTX,
                    "expected": expected, "actual": {"value": expected["min"], "unit": expected["unit"]}, "reason": None,
                    "logArtifactId": None, "createdAt": module.T, "baselineHash": module.H, "metricId": metric,
                    "stimulusHash": module.H, "recipeVersion": semantic.REC[kind]["version"], "repeatIndex": repeat,
                    "mappingKey": canonical if value is not None else None, "canonicalValue": value}
                records.append(evidence)
                if value is not None:mapping["evidenceIds"].append(evidence["evidenceId"])
    cap["evidenceIds"] = profile["evidenceIds"] = [e["evidenceId"] for e in records]
    module.rehash(profile)
    return module, profile, records


@pytest.mark.parametrize("kind", ["parametric_eq", "limiter"])
def test_R10_fixed_default_is_valid_but_variable_null_auto_range_is_rejected(kind):
    fixture, profile, records = semantic_fixture(kind)
    assert semantic.profile(profile, records, fixture.INST)
    cap = profile["capabilities"][0]
    key = "parametric_eq.frequency" if kind == "parametric_eq" else "limiter.ceiling"
    mapping = copy.deepcopy(cap["mappings"][0])
    mapping["canonicalId"] = key
    mapping["domain"] = {"min": 100, "max": 10000, "allowedValues": []} if kind == "parametric_eq" else {"min": -3, "max": -.1, "allowedValues": []}
    mapping["conversion"]["points"] = [{"plain": mapping["domain"]["min"], "normalized": 0}, {"plain": mapping["domain"]["max"], "normalized": 1}]
    with pytest.raises(ValueError, match="auto range"):
        semantic.mapping(mapping, {"g": fixture.DESC})


@pytest.mark.parametrize("value", [True, False])
def test_R32_numeric_bool_is_rejected_before_configuration_measurements(value):
    fixture, profile, records = semantic_fixture()
    with pytest.raises(ValueError, match="outside domain"):
        semantic.eligible_configuration(profile, records, fixture.INST, "c", fixture.CTX, {"gain.db": value}, [])
    assert not semantic.fixed_value(semantic.AL["gain.db"], value)
    assert semantic.fixed_value(semantic.AL["gain.db"], 0)
    assert not semantic.same_value(value, int(value))


def test_R12_rebinding_a_draft_preserves_old_profile_and_changes_hash_before_persistence():
    fixture, profile, _ = semantic_fixture()
    state_hash = profile["capabilities"][0]["baseline"]["stateHash"]
    original = copy.deepcopy(profile)
    rebound = plugin_probe.rebind_profile_state(profile, "existing-legacy-artifact", state_hash)
    assert profile == original
    assert rebound["capabilities"][0]["baseline"]["stateArtifactId"] == "existing-legacy-artifact"
    assert rebound["profileHash"] != original["profileHash"]
    assert rebound["profileHash"] == semantic.digest({k: v for k, v in rebound.items() if k != "profileHash"})
    with pytest.raises(ValueError, match="stateHashMismatch"):
        plugin_probe.rebind_profile_state(profile, "artifact", "b" * 64)

@pytest.mark.parametrize('text,bass,punch', [
    ('giảm đồng thời bass 30% và punch', 30, 35),
    ('giảm mạnh đồng thời bass và punch nhé', 30, 30),
    ('giảm nhẹ đồng thời bass và punch', 40, 40),
])
def test_shared_verb_and_polite_suffix(text, bass, punch):
    from AudioEngine.intent_parser import parse_intent
    result = parse_intent(text)
    assert result['status'] == 'INTENT_OK'
    assert result['goals']['bass'] == bass and result['goals']['punch'] == punch

@pytest.mark.parametrize('kind', ['delay', 'reverb'])
def test_time_automation_keeps_static_options_and_state(kind):
    from AudioEngine.dsp import apply_effect, apply_time_effect
    sr = 48000
    x = np.zeros((2, sr), np.float32); x[0, 0] = .8; x[1, 17] = .4
    key = np.ones_like(x) * .8
    params = {kind+'.dryWet': 75, kind+'.highPass': 180, kind+'.lowPass': 4000,
              kind+'.ducking': True, kind+'.send': -3}
    params.update({'delay.sync': True, 'delay.note': '1/8t', 'delay.stereoMode': 'ping_pong',
                   'delay.feedback': 51} if kind == 'delay' else {'reverb.type':'hall','reverb.damping':65,'reverb.decay':2.4})
    expected = apply_effect(kind, x, sr, params, sidechain_pcm=key)[0]
    for name in ('dryWet', 'feedback' if kind == 'delay' else 'decay', 'highPass'):
        actual = apply_time_effect(kind, x, sr, params, sidechain_pcm=key,
                                   envelopes={kind+'.'+name: np.full(sr, params[kind+'.'+name])})
        np.testing.assert_allclose(actual, expected, atol=1e-6)
    assert np.max(np.abs(expected)) > 0
    assert not np.allclose(expected, apply_effect(kind, x, sr, {**params,kind+'.ducking':False}, sidechain_pcm=key)[0])

def test_triplet_delay_and_past_only_gate_hold():
    from AudioEngine.dsp import apply_effect
    x = np.zeros((2, 48000), np.float32); x[:,0] = 1
    y = apply_effect('delay', x, 48000, {'delay.sync':True,'delay.note':'1/8t','delay.dryWet':100,'delay.feedback':0})[0]
    assert np.flatnonzero(abs(y[0]) > .1).tolist() == [8000]
    bed = np.full((2,4800), .001, np.float32);bed[:,2400:2450] = .7
    settings = {'gate.threshold':-20,'gate.range':60,'gate.attack':.1,'gate.release':1,'gate.hysteresis':0}
    held = apply_effect('gate', bed, 48000, {**settings,'gate.hold':20})[0]
    unheld = apply_effect('gate', bed, 48000, {**settings,'gate.hold':0})[0]
    np.testing.assert_array_equal(held[:,:2400],unheld[:,:2400])
    assert np.mean(abs(held[:,3600:3800])) > np.mean(abs(unheld[:,3600:3800]))


def test_repair_bounds_and_first_order_slope():
    from AudioEngine.dsp import apply_effect, processing_region
    from scipy.signal import freqz
    x = np.zeros((2,48000),np.float32); x[:,0]=1
    assert np.array_equal(apply_effect('dehum',x,48000,{'dehum.harmonics':0})[0],x)
    for kind in ('high_pass','low_pass'):
        y = apply_effect('parametric_eq',x,48000,{'parametric_eq.filterType':kind,'parametric_eq.frequency':1000,'parametric_eq.slope':6})[0]
        hz,response = freqz(y[0],worN=np.array([100.,1000.,10000.]),fs=48000)
        assert abs(20*np.log10(abs(response[1])) + 3.01) < .05
        assert (abs(response[0]) < abs(response[2])) == (kind == 'high_pass')
    assert processing_region(1000,{'pitch.region':{'startFrame':200,'endFrame':800}},
                             {'pitch_region':{'startFrame':400,'endFrame':900},'_trackBounds':(100,700)},'pitch') == (400,700)
    assert processing_region(1000,{'pitch.region':None},{'pitch_region':{'startFrame':200,'endFrame':300}},'pitch') == (200,300)
    with pytest.raises(ValueError): processing_region(1000,{'pitch.region':'selected'}, {},'pitch')

@pytest.mark.parametrize('mode', ['clean','soft_clip','tube','tape','exciter'])
def test_saturation_modes_are_distinct_and_obey_dry_gain(mode):
    from AudioEngine.dsp import apply_effect
    sr=48000; t=np.arange(sr)/sr
    x=np.stack([.3*np.sin(2*np.pi*3000*t)]*2).astype(np.float32)
    p={'saturation.mode':mode,'saturation.drive':65,'saturation.oversampling':2,'saturation.gainMatch':False}
    y=apply_effect('saturation',x,sr,p)[0]
    assert np.isfinite(y).all()
    if mode == 'clean': np.testing.assert_array_equal(y,x)
    else: assert not np.allclose(y,x,atol=1e-3)
    dry=apply_effect('saturation',x,sr,{**p,'saturation.dryWet':0,'saturation.outputGain':-6})[0]
    np.testing.assert_allclose(dry,x*10**(-6/20),atol=1e-7)

def test_role_ties_are_stable_across_hash_seeds():
    import os, subprocess, sys
    script = "from AudioEngine.role_classifier import classify_track_role; import json; print(json.dumps(classify_track_role('untitled.wav',{},classifier_scores={'piano':.5,'synth':.5}),sort_keys=True))"
    results = [subprocess.check_output([sys.executable,'-c',script],env={**os.environ,'PYTHONDONTWRITEBYTECODE':'1','PYTHONHASHSEED':str(seed)},text=True) for seed in (1,21,917)]
    assert len(set(results)) == 1 and '"role": "piano"' in results[0]

@pytest.mark.parametrize('kind', ['delay','reverb'])
def test_graph_drywet_automation_preserves_duck_key(kind):
    from AudioEngine.graph import apply_persisted_chain
    from AudioEngine.dsp import apply_effect
    sr=48000; x=np.zeros((2,sr),np.float32);x[:,0]=.8; key=np.full_like(x,.8)
    params={kind+'.dryWet':80,kind+'.ducking':True,kind+'.send':-3}
    node={'id':'fx','type':kind,'mode':'manual','params':params,'paramLocks':[]}
    lane={'bounds':[0,100],'mode':'read','effectId':'fx','targetParam':kind+'.dryWet','points':[{'frame':0,'value':80,'curve':'hold','locked':False}],'interpolation':'hold'}
    actual,_,_=apply_persisted_chain(x,sr,[node],[lane],sidechain=key)
    expected,_=apply_effect(kind,x,sr,params,sidechain_pcm=key)
    np.testing.assert_allclose(actual,expected,atol=1e-6)

def test_low_dc_cutoff_and_eighth_hum_harmonic_are_effective():
    from AudioEngine.dsp import apply_effect
    from scipy.signal import butter,sosfilt
    sr=48000; t=np.arange(sr)/sr
    x=np.stack([.3*np.sin(2*np.pi*400*t)]*2).astype(np.float32)
    settings={'dehum.frequency':50,'dehum.mode':'custom','dehum.range':30,'dehum.q':20}
    six=apply_effect('dehum',x,sr,{**settings,'dehum.harmonics':6})[0]
    eight=apply_effect('dehum',x,sr,{**settings,'dehum.harmonics':8})[0]
    assert np.std(eight[:,sr//2:]) < np.std(six[:,sr//2:])*.5
    dc=np.ones((2,sr),np.float32)*.1
    actual=apply_effect('dc_offset',dc,sr,{'dc_offset.cutoff':3})[0]
    expected=sosfilt(butter(2,3/(sr/2),btype='highpass',output='sos'),dc,axis=1)
    np.testing.assert_allclose(actual,expected,atol=1e-6)
