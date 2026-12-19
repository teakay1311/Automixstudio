"""Linked DSP automation, project-time and decoder regressions on disposable audio."""
import hashlib
import subprocess

import numpy as np
import pytest
import soundfile as sf
from scipy.signal import butter, hilbert, sosfilt

from AudioEngine.dsp import apply_effect, load_dsp_schema
from AudioEngine.graph import apply_persisted_chain, automation_envelope
from AudioEngine.io_engine import decode_float32_pcm


def node(kind, params):
    return dict(id="fx", type=kind, mode="manual", params=params, paramLocks=[],
                latencySamples=0, tailPolicy="none")


def lane(kind, param, values, frames, sr=48000):
    definition = load_dsp_schema()[kind][param]
    return dict(id="curve", effectId="fx", targetParam=param, mode="manual",
                bounds=[definition["min"], definition["max"]], interpolation="linear",
                smoothingMs=50, points=[dict(frame=f, value=v) for f, v in
                    zip(np.linspace(0, frames-1, len(values)).astype(int).tolist(), values)])


def source(kind, sr=48000, seconds=2, channels=1):
    t = np.arange(round(sr*seconds))/sr
    if kind == "pitch":
        pcm = .1*np.sin(2*np.pi*220*2**(35/1200)*t)
    else:
        pcm = np.random.default_rng(81).normal(0, .025, len(t))
        if kind == "breath":
            pcm = sosfilt(butter(4, 5000, fs=sr, btype="highpass", output="sos"), pcm)
    return np.repeat(pcm[None, :], channels, axis=0).astype(np.float32)


def render(pcm, sr, effect, curves=(), permissions=None):
    return apply_persisted_chain(pcm, sr, [effect], list(curves), permissions=permissions)[0]


@pytest.mark.parametrize("kind,param,value", [
    ("pitch", "pitch.strength", 100),
    ("noise_reduction", "noise_reduction.strength", 80),
    ("breath", "breath.amount", 100),
])
def test_constant_lane_matches_continuous_static_effect(kind, param, value):
    sr = 48000
    pcm = source(kind)
    params = {param: value}
    if kind == "pitch":
        params.update({"pitch.maxShift": 100, "pitch.key": "A", "pitch.scale": "major"})
    else:
        params[kind+".region"] = dict(startFrame=24000, endFrame=48000)
        if kind == "noise_reduction": params["noise_reduction.profile"] = "selection"
    effect = node(kind, params)
    permissions = {"pitch": True}
    static = render(pcm, sr, effect, permissions=permissions)
    automated = render(pcm, sr, effect, [lane(kind, param, [value, value], pcm.shape[1])], permissions)
    assert np.max(abs(static-pcm)) > 1e-5
    np.testing.assert_allclose(automated, static, rtol=0, atol=1e-6)


@pytest.mark.parametrize("channels", [3, 6])
def test_multichannel_lossless_containers_keep_the_same_downmix(tmp_path, channels):
    sr=48000
    pcm=np.zeros((sr,channels), np.float32)
    # Every source channel has its own non-overlapping interval.
    for ch in range(channels):
        start=ch*(sr//channels);end=(ch+1)*(sr//channels)
        pcm[start:end,ch]=.1*np.sin(2*np.pi*440*np.arange(end-start)/sr)
    wav=tmp_path/"six.wav";mka=tmp_path/"six.mka"
    sf.write(wav,pcm,sr,subtype="FLOAT")
    subprocess.run(["ffmpeg","-nostdin","-v","error","-i",str(wav),"-c:a","pcm_f32le",str(mka)],check=True)
    before={p:hashlib.sha256(p.read_bytes()).hexdigest() for p in [wav,mka]}
    a,_,_=decode_float32_pcm(wav,allow_multichannel_downmix=True)
    b,_,_=decode_float32_pcm(mka,allow_multichannel_downmix=True)
    np.testing.assert_array_equal(b[0],b[1])
    np.testing.assert_allclose(a,b,rtol=0,atol=1e-6)
    assert before == {p:hashlib.sha256(p.read_bytes()).hexdigest() for p in before}
    for path in [wav,mka]:
        with pytest.raises(ValueError,match="downmix confirmation"):
            decode_float32_pcm(path)


@pytest.mark.parametrize("kind,param,low,high", [
    ("pitch","pitch.strength",20,100),
    ("pitch","pitch.maxShift",5,100),
    ("pitch","pitch.retune",20,500),
    ("noise_reduction","noise_reduction.strength",10,100),
    ("noise_reduction","noise_reduction.reduction",1,18),
    ("noise_reduction","noise_reduction.smoothing",0,100),
    ("breath","breath.amount",10,100),
    ("breath","breath.range",0,12),
])
def test_each_existing_numeric_lane_changes_continuous_processing(kind,param,low,high):
    sr=48000;pcm=source(kind,seconds=4)
    if kind == "pitch":
        time=np.arange(pcm.shape[1])/sr
        frequency=220*2**(np.where(time<2,35,70)/1200)
        pcm=(.1*np.sin(2*np.pi*np.cumsum(frequency)/sr))[None,:].astype(np.float32)
        params={"pitch.strength":100,"pitch.maxShift":100,"pitch.retune":20,"pitch.key":"A","pitch.scale":"major"}
    elif kind == "noise_reduction":
        pcm *= (1+.6*np.sin(2*np.pi*9*np.arange(pcm.shape[1])/sr)).astype(np.float32)
        params={"noise_reduction.profile":"selection","noise_reduction.region":dict(startFrame=0,endFrame=24000),"noise_reduction.strength":100,"noise_reduction.reduction":18}
    else:
        params={"breath.amount":100,"breath.range":12,"breath.region":dict(startFrame=12000,endFrame=180000)}
    effect=node(kind,{**params,param:low});curve=lane(kind,param,[low,high,high],pcm.shape[1])
    curve["points"][1]["frame"]=2*sr;curve["interpolation"]="hold"
    dynamic=render(pcm,sr,effect,[curve],{"pitch":True})
    base=render(pcm,sr,effect,permissions={"pitch":True})
    end=render(pcm,sr,node(kind,{**params,param:high}),permissions={"pitch":True})
    assert np.isfinite(dynamic).all() and dynamic.shape==pcm.shape
    np.testing.assert_allclose(dynamic[:,:sr],base[:,:sr],rtol=0,atol=1e-6)
    assert np.max(abs(dynamic[:,2*sr:]-base[:,2*sr:]))>1e-5
    assert np.max(abs(dynamic-end))>1e-5


@pytest.mark.parametrize("method", ["linear","hold","smooth"])
def test_detector_control_sampling_matches_existing_sample_smoother(method):
    n=150003
    curve=lane("pitch","pitch.strength",[10,90,30],n)
    curve["interpolation"]=method
    grid=np.array([0,1,63,120,1024,65535,65536,131072,n-1,n+100])
    entire=automation_envelope(curve,n,48000)
    sampled=automation_envelope(curve,n,48000,grid)
    np.testing.assert_array_equal(sampled,entire[np.minimum(grid,n-1)])


@pytest.mark.parametrize("sr,channels", [(44100,1),(48000,2),(96000,1)])
def test_pitch_corrects_frequency_at_supported_rates_with_constant_lane(sr,channels):
    pcm=source("pitch",sr=sr,channels=channels)
    effect=node("pitch",{"pitch.strength":100,"pitch.maxShift":100,"pitch.key":"A","pitch.scale":"major"})
    y=render(pcm,sr,effect,[lane("pitch","pitch.strength",[100,100],pcm.shape[1],sr)],{"pitch":True})
    frequency=np.diff(np.unwrap(np.angle(hilbert(y[0].astype(float)))))*sr/(2*np.pi)
    center=float(np.median(frequency[sr//2:3*sr//2]))
    assert abs(1200*np.log2(center/220))<5
    assert y.shape==pcm.shape


@pytest.mark.parametrize("kind,param", [("pitch","pitch.strength"),("breath","breath.amount")])
def test_project_region_and_consent_are_exact_outside_boundaries(kind,param):
    sr=48000;pcm=source(kind)
    region=dict(startFrame=24000,endFrame=72000)
    effect=node(kind,{param:100,kind+".region":region,"pitch.maxShift":100,"pitch.key":"A","pitch.scale":"major"})
    curve=lane(kind,param,[30,100],pcm.shape[1])
    permissions={"pitch":True,"_trackBounds":(12000,84000)}
    if kind=="pitch":permissions["pitch_region"]=dict(startFrame=36000,endFrame=60000)
    y=render(pcm,sr,effect,[curve],permissions)
    start,end=(36000,60000) if kind=="pitch" else (24000,72000)
    np.testing.assert_array_equal(y[:,:start],pcm[:,:start])
    np.testing.assert_array_equal(y[:,end:],pcm[:,end:])
    assert np.max(abs(y[:,start:end]-pcm[:,start:end]))>1e-5
    if kind=="pitch":
        np.testing.assert_array_equal(render(pcm,sr,effect,[curve],{"pitch":False}),pcm)


def test_empty_automated_buffer_and_disabled_lane_remain_identity():
    pcm=source("pitch");effect=node("pitch",{"pitch.strength":100,"pitch.maxShift":100})
    curve=lane("pitch","pitch.strength",[0,100],pcm.shape[1]);curve["mode"]="off"
    np.testing.assert_array_equal(render(pcm,48000,effect,[curve]),pcm)
    assert render(pcm[:,:0],48000,effect,[lane("pitch","pitch.strength",[100,100],2)]).shape==(1,0)


@pytest.mark.parametrize("kind,param", [("pitch","pitch.strength"),
    ("noise_reduction","noise_reduction.strength"),("breath","breath.amount")])
def test_preview_after_offset_and_automation_matches_full_render(tmp_path,kind,param):
    from AudioEngine.tests.test_snapshot_graph import source_snapshot
    from AudioEngine.canonical_json import canonical_sha256
    from AudioEngine.snapshot_renderer import render_snapshot
    sr=48000;snap,sources,_,_=source_snapshot(tmp_path)
    pcm=source(kind,seconds=3,channels=2)
    sf.write(sources["asset"],pcm.T,sr,subtype="FLOAT")
    digest=hashlib.sha256(open(sources["asset"],"rb").read()).hexdigest()
    snap["assets"][0].update(frames=pcm.shape[1],sha256=digest)
    snap["tracks"][0].update(offsetFrames=12000,effectIds=["fx"],automationIds=["curve"])
    snap["intent"]["task"]="restore_only"
    snap["intent"]["permissions"]=[dict(trackId="track",kind="pitch",allowed=True,sourceHash=digest,region=dict(startFrame=24000,endFrame=132000))]
    params={param:100}
    if kind=="pitch":params.update({"pitch.key":"A","pitch.scale":"major","pitch.maxShift":100})
    else:
        params[kind+".region"]=dict(startFrame=24000,endFrame=72000)
        if kind=="noise_reduction":params["noise_reduction.profile"]="selection"
    snap["effects"]=[dict(**node(kind,params),targetId="track",schemaVersion=1)]
    snap["automation"]=[lane(kind,param,[20,100],pcm.shape[1]+12000)]
    snap.pop("snapshotHash",None);snap["snapshotHash"]=canonical_sha256(snap)
    before=canonical_sha256(snap)
    full=render_snapshot(snap,sources,str(tmp_path/"full"))
    preview=render_snapshot(snap,sources,str(tmp_path/"preview"),preview_region=dict(startFrame=80000,endFrame=104000),include_preview_baseline=True)
    a=sf.read(full["outputs"][0]["path"],dtype="float32",always_2d=True)[0]
    b=sf.read(preview["outputs"][0]["path"],dtype="float32",always_2d=True)[0]
    np.testing.assert_allclose(b,a[80000:104000],rtol=0,atol=1e-6)
    assert canonical_sha256(snap)==before
    assert hashlib.sha256(open(sources["asset"],"rb").read()).hexdigest()==digest


@pytest.mark.parametrize("legacy_revision", [2, 3])
def test_wrong_dsp_revision_is_rejected_before_render_or_publish(tmp_path, legacy_revision):
    from AudioEngine.pitch_time import backend_stamp
    from AudioEngine.worker_main import handle_request
    stamp=backend_stamp();assert stamp["dspRevision"]==4
    stamp["dspRevision"]=legacy_revision
    with pytest.raises(ValueError,match="pitchBackendMismatch"):
        handle_request(dict(op="processing.render",processingBackend=stamp,directory=str(tmp_path/"never")))
    assert not (tmp_path/"never").exists()


@pytest.mark.parametrize("kind,param", [
    ("noise_reduction", "noise_reduction.strength"), ("breath", "breath.amount"),
])
@pytest.mark.parametrize("value", [0., .0005, .001, .05, .099,
    np.nextafter(np.nextafter(.1, 0.), 0.), np.nextafter(.1, 0.),
    .1, np.nextafter(.1, np.inf), .101, 50.])
def test_r1_scalar_and_constant_lane_keep_percentage_bypass(kind, param, value):
    pcm = source(kind, seconds=.5)
    params = {param: value, kind+(".reduction" if kind == "noise_reduction" else ".range"): 12}
    effect = node(kind, params)
    static, latency = apply_effect(kind, pcm, 48000, params, mode="manual")
    curve = lane(kind, param, [value, value], pcm.shape[1])
    curve["points"][0]["frame"] = 100  # Constant extrapolation before the first point.
    automated = render(pcm, 48000, effect, [curve])
    assert latency == 0 and static.shape == pcm.shape
    if value/100 < 1e-3:
        np.testing.assert_array_equal(static, pcm)
        np.testing.assert_array_equal(automated, pcm)
    else:
        assert np.max(abs(static-pcm)) > 1e-8
        np.testing.assert_allclose(automated, static, rtol=0, atol=1e-6)


@pytest.mark.parametrize("region", [None, {"startFrame": 5}, {"startFrame": 100, "endFrame": 110}])
def test_r1_low_noise_strength_skips_profile_but_active_strength_validates(region):
    pcm = source("noise_reduction", seconds=.5)
    params = {"noise_reduction.profile": "selection", "noise_reduction.region": region,
              "noise_reduction.strength": .05}
    np.testing.assert_array_equal(apply_effect("noise_reduction", pcm, 48000, params)[0], pcm)
    with pytest.raises(ValueError, match="effect.regionSelectionRequired"):
        apply_effect("noise_reduction", pcm, 48000, {**params, "noise_reduction.strength": .1})


@pytest.mark.parametrize("kind,param,sibling,high", [
    ("noise_reduction", "noise_reduction.strength", "noise_reduction.smoothing", 100),
    ("breath", "breath.amount", "breath.range", 12),
])
def test_r1_sibling_lane_cannot_override_scalar_bypass(kind, param, sibling, high):
    pcm = source(kind, seconds=.5)
    effect = node(kind, {param: .05})
    np.testing.assert_array_equal(render(pcm, 48000, effect,
        [lane(kind, sibling, [0, high], pcm.shape[1])]), pcm)


@pytest.mark.parametrize("kind,param", [
    ("noise_reduction", "noise_reduction.strength"), ("breath", "breath.amount"),
])
@pytest.mark.parametrize("values", [[0, 100], [.04, .05]])
def test_r1_dynamic_control_still_runs_when_scalar_is_zero(kind, param, values):
    pcm = source(kind, seconds=.5)
    result = render(pcm, 48000, node(kind, {param: 0}),
                    [lane(kind, param, values, pcm.shape[1])])
    assert np.isfinite(result).all() and result.shape == pcm.shape
    assert np.max(abs(result-pcm)) > 1e-8


def test_r1_reduction_db_guard_stays_independent_of_percentage_controls():
    pcm = source("noise_reduction", seconds=.5)
    effect = node("noise_reduction", {"noise_reduction.reduction": 0, "noise_reduction.strength": 100})
    np.testing.assert_array_equal(render(pcm, 48000, effect,
        [lane("noise_reduction", "noise_reduction.strength", [0, 100], pcm.shape[1])]), pcm)
    result = render(pcm, 48000, effect,
        [lane("noise_reduction", "noise_reduction.reduction", [0, 18], pcm.shape[1])])
    assert np.max(abs(result-pcm)) > 1e-5


@pytest.mark.parametrize("kind,param", [
    ("noise_reduction", "noise_reduction.strength"), ("breath", "breath.amount"),
])
def test_r1_constant_lane_preserves_validation_and_disabled_identity(kind, param):
    from AudioEngine.graph import AutomationError
    pcm = source(kind, seconds=.5)
    effect = node(kind, {param: .05})
    curve = lane(kind, param, [.05, .05], pcm.shape[1])
    curve["smoothingMs"] = 1
    with pytest.raises(AutomationError): render(pcm, 48000, effect, [curve])
    curve["smoothingMs"] = 50
    curve["points"][1]["frame"] = curve["points"][0]["frame"]
    with pytest.raises(AutomationError): render(pcm, 48000, effect, [curve])
    for mode in ["off", "bypass"]:
        np.testing.assert_array_equal(apply_effect(kind, pcm, 48000, {param:100}, mode=mode)[0], pcm)
