"""Regressions for the verified AM-01–09 audio findings."""
import numpy as np
import pytest

from AudioEngine.analyzer import analyze_audio, measure_loudness_bs1770
from AudioEngine.dsp import apply_effect
from AudioEngine.intent_parser import parse_intent
from AudioEngine.mastering import compute_reference_similarity, master_audio
from AudioEngine.mixer import mix_tracks, compute_masking_matrix

SR = 48000


def tone(frequency=1000, duration=1, level=.1, sr=SR):
    wave = level * np.sin(2 * np.pi * frequency * np.arange(int(sr * duration)) / sr)
    return np.stack([wave, wave]).astype(np.float32)


@pytest.mark.parametrize("first,second,up,down", [
    ("tăng vocal", "giảm bass", 65, 35), ("giảm vocal", "tăng bass", 35, 65),
    ("tang nhe vocal", "giam manh bass", 60, 30), ("tăng giọng", "bớt bass", 65, 35),
    ("increase voice", "reduce bass", 65, 35), ("decrease voice", "increase bass", 35, 65),
    ("không tăng vocal", "giảm bass", 50, 35), ("tăng vocal", "đừng giảm bass", 65, 50),
    ("tăng vocal 80%", "giảm bass 25%", 80, 25), ("more vocal", "less bass", 65, 35),
])
@pytest.mark.parametrize("separator", [" ", ", ", " và ", " and "])
def test_scoped_intent(first, second, up, down, separator):
    result = parse_intent(first + separator + second)
    assert result["status"] == "INTENT_OK"
    assert result["goals"] == dict(vocal=up, bass=down, space=50, punch=50)


@pytest.mark.parametrize("mode", ["Fast", "Smart", "Professional"])
def test_vocal_balance(mode):
    tracks = [dict(id="v", role="lead_vocal", pcm=tone()), dict(id="b", role="beat", pcm=tone(500))]
    def render(value, **kwargs):
        return mix_tracks(tracks, SR, mode, {"vocal": value}, intensity=0, **kwargs)["pcm"]
    def ratio(pcm):
        power = abs(np.fft.rfft(pcm[0]))
        return 20 * np.log10(power[1000] / power[500])
    baseline = ratio(render(50))
    for value in [0, 35, 65, 100]:
        assert ratio(render(value)) - baseline == pytest.approx((value - 50) * .06, abs=.1)
    tracks[0]["effects"] = [dict(id="gain", type="gain", mode="manual", paramLocks=["gain.db"],
                                 params={"gain.db": -2}, latencySamples=0)]
    np.testing.assert_array_equal(render(50), render(100))
    tracks.pop(0)
    np.testing.assert_array_equal(render(0), render(100))


@pytest.mark.parametrize("frames", [0, 2, 10, 19, 20, 40])
def test_mask_duration_and_release(frames, monkeypatch):
    # A pure tone also triggers independent resonance repair. Isolate masking.
    monkeypatch.setattr("AudioEngine.mixer.detect_issues_and_plan", lambda *a, **kw: {"actions": []})
    v, b = tone(1650, 4), tone(1650, 4, .25)
    v[:, frames * SR // 20:] = 0
    tracks = [dict(id="v", role="lead_vocal", pcm=v), dict(id="b", role="beat", pcm=b)]
    result = mix_tracks(tracks, SR, "Fast")
    assert bool(result["maskingFindings"]) == (frames >= 20)
    np.testing.assert_allclose(result["pcm"][:, -SR // 2:], b[:, -SR // 2:], atol=1e-5)
    if frames >= 20:
        assert any(e["type"] == "parametric_eq" for e in result["appliedEffects"])
    dry = mix_tracks(tracks, SR, "Fast", intensity=0)
    assert not any(e["type"] == "parametric_eq" for e in dry["appliedEffects"])


def test_mask_threshold_and_limits():
    bands = {k: [-50] * 24 for k in "V12345"}
    env = {k: np.ones(25) for k in bands}
    assert not compute_masking_matrix(bands, {"V": "lead_vocal"}, env)
    bands["V"] = [-60] * 24
    assert len(compute_masking_matrix(bands, {"V": "lead_vocal"}, env)) == 3


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
def test_decay_uses_seconds(sr):
    x = tone(sr=sr) * np.exp(-np.arange(sr) / (.3 * sr))
    x = x.astype(np.float32)
    def run(strength, seconds):
        return apply_effect("dereverb", x, sr, {"strength": strength, "decay": seconds})[0]
    np.testing.assert_array_equal(run(0, .5), x)
    results = [run(75, tau) for tau in (.1, .5, 1, 2, 5)]
    assert all(np.isfinite(y).all() for y in results)
    assert all(np.max(abs(a - b)) > 1e-5 for a, b in zip(results, results[1:]))


def test_channel_energy_and_dc():
    x = tone()
    x[1] *= -1
    assert analyze_audio(x, SR)["crestDB"] == pytest.approx(3.01, abs=.01)
    x += np.array([[.05], [-.05]])
    assert abs(analyze_audio(x, SR)["dcOffset"]) == pytest.approx(.05, abs=1e-6)


@pytest.mark.parametrize("levels,duration,expected", [((-10,-45,-10),10,4.8), ((-12,-60,-12),15,3),
                                                     ((-20,-10,-20),10,10)])
def test_short_term_gates(levels, duration, expected):
    x = np.concatenate([tone(duration=duration, level=10 ** (db / 20)) for db in levels], axis=1)
    assert measure_loudness_bs1770(x, SR)["lraLU"] == pytest.approx(expected, abs=.5)


def test_reference_energy():
    x = tone(duration=17)
    assert compute_reference_similarity(x, x * .5, SR)["similarity"] == pytest.approx(1, abs=.001)
    assert compute_reference_similarity(x, tone(250, 17), SR)["similarity"] < .65


def test_master_limits(monkeypatch):
    import AudioEngine.mastering as mastering
    limiter = mastering._lookahead_limiter
    peaks = []
    def observed(*args, **kwargs):
        output, peak = limiter(*args, **kwargs)
        peaks.append(peak)
        return output, peak
    monkeypatch.setattr(mastering, "_lookahead_limiter", observed)
    x = tone(level=.13)
    x[:, SR // 2] = .95
    result = master_audio(x, SR, "natural", target_lufs_override=-12)
    assert result["steppedDown"] and max(peaks) <= 1.51
    assert result["truePeakDBTP"] <= -1


@pytest.mark.parametrize("count", [2, 3, 4])
def test_multiband_reconstruction(count):
    x = tone() + tone(6000)
    y, latency = apply_effect("multiband", x, SR, {"bands": str(count), "ratio": 1})
    np.testing.assert_allclose(y, x, atol=1e-6)
    assert latency == 0


@pytest.mark.parametrize("effect", ["compressor", "parallel_compression"])
def test_detector_lookahead_and_sync(effect):
    x = tone(level=.25)
    x[:, SR // 2] = 1
    def process(detector, ahead):
        y, latency = apply_effect(effect, x, SR, {"detector": detector, "lookahead": ahead})
        assert latency == 0 and np.argmax(abs(y[0])) == SR // 2
        return y
    peak = process("peak", 0)
    assert not np.array_equal(peak, process("rms", 0))
    assert not np.array_equal(peak, process("peak", 20))


def test_unreachable_master_never_replaces_previous_output(tmp_path):
    import soundfile as sf
    from AudioEngine.worker_main import handle_request

    x = tone(level=.015)
    x[:, SR // 2] = .98
    source, output = tmp_path / "source.wav", tmp_path / "master.wav"
    sf.write(source, x.T, SR, subtype="FLOAT")
    output.write_bytes(b"previous")
    with pytest.raises(ValueError, match="loudnessUnreachable"):
        handle_request(dict(op="processing.master", inputPath=str(source), profile="punchy", outputPath=str(output)))
    assert output.read_bytes() == b"previous"


def test_vocal_preserves_old_controls_and_only_changes_requested_targets():
    assert parse_intent("vocal 65% giảm bass")["goals"] == dict(vocal=65, bass=35, punch=50, space=50)
    assert parse_intent("tăng vocal giảm vocal")["status"] == "INTENT_AMBIGUOUS"
    assert parse_intent('tăng vocal "giảm bass"')["goals"]["bass"] == 50


def test_sidechain_missing_and_bounded():
    x = tone(level=.25)
    key = tone(level=.9)
    params = {"sidechain.range": 2, "sidechain.threshold": -60}
    np.testing.assert_array_equal(apply_effect("sidechain", x, SR, params)[0], x)
    wet, latency = apply_effect("sidechain", x, SR, params, sidechain_pcm=key)
    assert latency == 0
    assert 20 * np.log10(np.linalg.norm(wet[:, -SR//2:]) / np.linalg.norm(x[:, -SR//2:])) == pytest.approx(-2, abs=.01)


@pytest.mark.parametrize("kind", ["reverb", "delay"])
def test_send_scales_only_wet_and_duck_requires_key(kind):
    x = tone(level=.5)
    def run(send, key=None):
        return apply_effect(kind, x, SR, {"dryWet": 50, "send": send, "ducking": True}, sidechain_pcm=key)[0]
    wet = run(0) - .5 * x
    np.testing.assert_allclose(run(-6) - .5 * x, wet * 10 ** (-6 / 20), atol=1e-6)
    assert np.linalg.norm(run(0, x) - .5 * x) < np.linalg.norm(wet)


def test_multiband_rejects_crossed_splits_and_ignores_inactive_split():
    x = tone()
    with pytest.raises(ValueError, match="invalidCrossover"):
        apply_effect("multiband", x, SR, {"bands": "4", "crossover3": 500})
    outputs = [apply_effect("multiband", x, SR, {"bands": "3", "crossover3": f})[0] for f in (3000, 9000)]
    np.testing.assert_array_equal(*outputs)


@pytest.mark.parametrize("target", [-30, -29.9, -28, -24])
def test_rev01_attenuation(target):
    result = master_audio(tone(duration=2, level=.97), SR, target_lufs_override=target)
    assert result["achievedLUFS"] == pytest.approx(target, abs=.5)
    assert not result["steppedDown"]


def _overlap(role="beat"):
    return [dict(id="v", role="lead_vocal", pcm=tone(1200, 2, .04) + tone(890, 2, .03)),
            dict(id="b", role=role, pcm=tone(1200, 2, .14) + tone(1000, 2, .07))]


def test_rev02_effect_mute_matches_track_mute():
    tracks = _overlap()
    tracks[0]["effects"] = [dict(id="g", type="gain", mode="manual", paramLocks=[],
                                 params={"gain.mute": True}, latencySamples=0)]
    wet = mix_tracks(tracks, SR, "Fast")
    tracks[0]["renderMute"] = True
    silent = mix_tracks(tracks, SR, "Fast")
    np.testing.assert_allclose(wet["pcm"], silent["pcm"], atol=1e-6, rtol=0)
    assert not wet["maskingFindings"]
    tracks[0]["renderMute"] = False
    tracks[0]["effects"][0]["mode"] = "off"
    assert mix_tracks(tracks, SR, "Fast")["maskingFindings"]


def test_rev03_mask_obeys_role_limit():
    result = mix_tracks(_overlap("strings"), SR, "Fast")
    assert result["maskingFindings"][0]["recommendedCutDB"] == -2
    assert any(e["targetId"] == "b" and e["params"].get("parametric_eq.gain") == -2
               for e in result["appliedEffects"])


@pytest.mark.parametrize("role", ["electric_bass", "synth_bass", "sub_bass", "bass", "strings"])
def test_rev04_bass_roles(role):
    tracks = [dict(id="k", role="kick", pcm=tone(100, 2, .02)),
              dict(id="b", role=role, pcm=tone(100, 2, .2))]
    result = mix_tracks(tracks, SR, "Fast")
    assert bool(result["maskingFindings"]) == (role != "strings")
    tracks[0]["renderMute"] = True
    assert not mix_tracks(tracks, SR, "Fast")["maskingFindings"]


@pytest.mark.parametrize("text,vocal,bass", [
    ("giọng rõ hơn giảm bass", 55, 57), ("tăng vocal không thay đổi bass", 55, 72),
    ("increase vocal don't change bass", 55, 72), ("giọng rõ hơn, giảm bass", 55, 57),
])
def test_rev05_separate_targets(text, vocal, bass):
    result = parse_intent(text, {"vocal": 40, "bass": 72})
    assert result["status"] == "INTENT_OK"
    assert result["goals"] == dict(vocal=vocal, bass=bass, space=50, punch=50)


def test_rev06_retry_after_master_rejection(tmp_path):
    import soundfile as sf
    from AudioEngine.tests.test_snapshot_graph import source_snapshot, execute
    from AudioEngine.io_engine import sha256_file

    snap, sources, _, _ = source_snapshot(tmp_path)
    x = tone(duration=2, level=.05)
    x[:, SR] = .98
    sf.write(sources["asset"], x.T, SR, subtype="FLOAT")
    snap["assets"][0].update(frames=x.shape[1], sha256=sha256_file(sources["asset"]))
    snap["intent"].update(task="mix_master", styleTarget="punchy")
    snap["intent"]["loudness"].update(mode="custom", targetLUFS=-6)
    out = tmp_path / "render"
    with pytest.raises(ValueError, match="loudnessUnreachable"):
        execute(snap, sources, out)
    assert not list(out.glob("*.wav"))
    snap["intent"]["loudness"]["targetLUFS"] = -30
    _, result = execute(snap, sources, out)
    assert [o["type"] for o in result["outputs"]] == ["mix", "master"]


@pytest.mark.parametrize("error", [-.501, -.5, -.499, .499, .5, .501])
def test_rev01_unrounded_gate(error):
    from AudioEngine.mastering import require_publishable_target
    master = {"safeLoudnessTargetLUFS": -30, "steppedDown": False}
    qc = {"integratedLUFS": -30 + error}
    if abs(error) > .5:
        with pytest.raises(ValueError, match="loudnessUnreachable"):
            require_publishable_target(master, qc)
    else:
        require_publishable_target(master, qc)


@pytest.mark.parametrize("failure", ["write", "publish", "existing", "race", "metadata"])
def test_rev06_rollback_owned_files(tmp_path, monkeypatch, failure):
    from AudioEngine import snapshot_renderer as renderer
    from AudioEngine.tests.test_snapshot_graph import source_snapshot, execute
    snap, sources, _, _ = source_snapshot(tmp_path)
    snap["intent"]["task"] = "mix_master"
    out = tmp_path / "out"
    out.mkdir()
    existing = out / "master.wav"
    if failure == "existing":
        existing.write_bytes(b"old")
    else:
        obj, name = {"write": (renderer.sf, "write"), "publish": (renderer, "_publish_exclusive"),
                     "race": (renderer, "_publish_exclusive"),
                     "metadata": (renderer, "compute_waveform_pyramid")}[failure]
        original = getattr(obj, name)
        calls = 0

        def fail_second(*args, **kwargs):
            nonlocal calls
            calls += 1
            if calls == 2:
                if failure == "race":
                    (out / "other").write_bytes(b"replacement")
                    (out / "other").replace(out / "mix.wav")
                    existing.write_bytes(b"other")
                else:
                    raise OSError("simulated failure")
            return original(*args, **kwargs)

        monkeypatch.setattr(obj, name, fail_second)
    with pytest.raises((ValueError, OSError), match="simulated failure|outputAlreadyExists"):
        execute(snap, sources, out)
    expected = {"existing": {"master.wav": b"old"},
                "race": {"master.wav": b"other", "mix.wav": b"replacement"}}.get(failure, {})
    assert {p.name: p.read_bytes() for p in out.iterdir()} == expected


def test_rev02_gain_lane_and_preview_origin():
    tracks = _overlap()
    tracks[0]["effectIds"] = ["g"]
    fx = [dict(id="g", type="gain", mode="manual", paramLocks=[], params={}, latencySamples=0)]
    lane = dict(effectId="g", targetParam="gain.db", mode="manual", bounds=[-24, 24],
                interpolation="hold", smoothingMs=20,
                points=[dict(frame=0, value=-24), dict(frame=2 * SR, value=0)])

    def findings(**changes):
        return mix_tracks(tracks, SR, "Fast", effects=fx, automation=[{**lane, **changes}])["maskingFindings"]

    assert not findings()
    assert findings(_previewOrigin=3 * SR)
    assert findings(mode="off")
    fx[0]["params"] = {"gain.mute": True}
    assert not findings(_previewOrigin=3 * SR)


def test_rev03_shared_band_budget(monkeypatch):
    def plan(identity, *args, **kwargs):
        return {"actions": [] if identity == "v" else [
            {"effect": "parametric_eq", "params": {"parametric_eq.frequency": 1150., "parametric_eq.gain": -1.5}}
        ]}
    monkeypatch.setattr("AudioEngine.mixer.detect_issues_and_plan", plan)
    result = mix_tracks(_overlap("strings"), SR, "Fast")
    assert result["maskingFindings"][0]["recommendedCutDB"] == -.5
    cuts = [e["params"]["parametric_eq.gain"] for e in result["appliedEffects"]
            if e["targetId"] == "b" and e["type"] == "parametric_eq"]
    assert sum(map(abs, cuts)) == 2


def test_rev03_all_registered_roles():
    from AudioEngine.role_classifier import ROLE_PROFILES
    bands = {"v": [-60] * 24, "b": [-30] * 24}
    for role, profile in ROLE_PROFILES.items():
        pairs = compute_masking_matrix(bands, {"v": "lead_vocal", "b": role},
                                       {"v": np.ones(20), "b": np.ones(20)})
        assert pairs[0]["recommendedCutDB"] == -min(3, profile["autoEqMaxAbsDb"])


def test_rev01_master_profiles_and_unmeasurable_pcm():
    from AudioEngine.mastering import MASTERING_PROFILES, require_publishable_target
    from AudioEngine.qc import run_qc
    for profile in MASTERING_PROFILES:
        master = master_audio(tone(level=.97), SR, profile, target_lufs_override=-30)
        qc = run_qc(master["pcm"], SR, target_lufs=-30, tp_max_db=master["tpMaxDB"])
        require_publishable_target(master, qc)
        assert qc["integratedLUFS"] == pytest.approx(-30, abs=.5)
    for signal in (tone(level=0), tone(duration=.1), tone(level=1e-8)):
        master = master_audio(signal, SR)
        qc = run_qc(master["pcm"], SR)
        assert qc["integratedLUFS"] is None
        require_publishable_target(master, qc)


def test_rev06_competing_renders_publish_one_pair(tmp_path, monkeypatch):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    from AudioEngine import snapshot_renderer as renderer
    from AudioEngine.tests.test_snapshot_graph import source_snapshot, execute
    from AudioEngine.io_engine import sha256_file

    snap, sources, _, _ = source_snapshot(tmp_path)
    snap["intent"]["task"] = "mix_master"
    out = tmp_path / "out"
    barrier = Barrier(2, timeout=10)
    publish = renderer._publish_exclusive

    def compete(temp, dest):
        if dest.endswith("/mix.wav"):
            barrier.wait()
        publish(temp, dest)

    def render():
        try:
            return execute(snap, sources, out)[1]["outputs"]
        except ValueError as exc:
            assert str(exc) == "processing.outputAlreadyExists"
            return None

    monkeypatch.setattr(renderer, "_publish_exclusive", compete)
    with ThreadPoolExecutor(max_workers=2) as pool:
        jobs = [pool.submit(render) for _ in range(2)]
        results = [job.result() for job in jobs]
    assert results.count(None) == 1
    outputs = next(result for result in results if result)
    assert {p.name for p in out.iterdir()} == {"mix.wav", "master.wav"}
    assert all(sha256_file(o["path"]) == o["sha256"] for o in outputs)


def test_rev06_failed_standalone_write_keeps_previous(tmp_path, monkeypatch):
    from AudioEngine import worker_main
    from AudioEngine.tests.test_snapshot_graph import source_snapshot
    _, sources, _, _ = source_snapshot(tmp_path)
    previous = tmp_path / "master.wav"
    previous.write_bytes(b"previous")

    def fail(path, *args, **kwargs):
        with open(path, "wb") as f:
            f.write(b"incomplete")
        raise OSError("simulated full disk")

    monkeypatch.setattr(worker_main.sf, "write", fail)
    with pytest.raises(OSError, match="full disk"):
        worker_main.handle_request(dict(op="processing.master", inputPath=sources["asset"], outputPath=str(previous)))
    assert previous.read_bytes() == b"previous"
    assert {p.name for p in tmp_path.iterdir()} == {"source.wav", "master.wav"}


def test_rev07_kick_ignores_midrange():
    tracks = _overlap("electric_bass")
    tracks[0]["role"] = "kick"
    assert not mix_tracks(tracks, SR, "Fast")["maskingFindings"]


def _auto_eq(kind, params, locks=()):
    return dict(id="e", type=kind, mode="auto", params=params, paramLocks=list(locks), latencySamples=0)


def test_rev08_stored_band_consumes_budget():
    tracks = _overlap("strings")
    node = _auto_eq("parametric_eq", {"bands": [{"id": "b1", "params": {
        "parametric_eq.frequency": 1140.4, "parametric_eq.gain": -2, "parametric_eq.q": 1.8}}]})
    tracks[1]["effects"] = [node]
    result = mix_tracks(tracks, SR, "Fast")
    assert result["maskingFindings"][0]["recommendedCutDB"] == 0
    node["mode"] = "manual"
    np.testing.assert_allclose(result["pcm"], mix_tracks(tracks, SR, "Fast")["pcm"], atol=1e-6)


def test_rev09_lock_q_preserves_range_cap():
    tracks = _overlap("strings")
    tracks[1]["effects"] = [_auto_eq("dynamic_eq", {"dynamic_eq.q": 2}, ["dynamic_eq.q"])]
    result = mix_tracks(tracks, SR, "Fast")
    params = next(e["params"] for e in result["appliedEffects"] if e.get("id") == "e")
    assert params["dynamic_eq.q"] == 2
    assert params["dynamic_eq.range"] == 2


def test_rev10_pan_silence_matches_mute():
    tracks = _overlap("strings")
    tracks[0]["pcm"][1] = 0
    tracks[0]["pan"] = 1
    result = mix_tracks(tracks, SR, "Fast")
    assert not result["maskingFindings"]
    tracks[0]["renderMute"] = True
    np.testing.assert_allclose(result["pcm"], mix_tracks(tracks, SR, "Fast")["pcm"], atol=1e-6)


@pytest.mark.parametrize("text,vocal,bass,space", [
    ("tăng vocal giữ nguyên bass", 55, 72, 50),
    ("bass mạnh hơn giảm vocal", 25, 92, 50),
    ("không gian rộng hơn giảm bass", 40, 57, 65),
    ("giữ nguyên vocal giảm bass", 40, 57, 50),
])
def test_rev11_adjacent_clauses(text, vocal, bass, space):
    result = parse_intent(text, {"vocal": 40, "bass": 72})
    assert result["goals"] == dict(vocal=vocal, bass=bass, space=space, punch=50)


@pytest.mark.parametrize("hz,expected", [(20, False), (40, True), (180, True), (200, False)])
def test_rev07_low_band_edges(hz, expected):
    tracks = [dict(id="k", role="kick", pcm=tone(hz, 1, .02)),
              dict(id="b", role="bass", pcm=tone(hz, 1, .2))]
    findings = mix_tracks(tracks, SR, "Fast")["maskingFindings"]
    assert bool(findings) == expected
    assert all(40 <= item["centerHz"] <= 180 for item in findings)


@pytest.mark.parametrize("hits,masked,expected", [(19, 19, False), (20, 7, False), (20, 8, True)])
def test_rev07_distinct_hits_and_fraction(hits, masked, expected):
    a = np.full((40, 24), -120.)
    a[:2 * hits:2, 1] = -40
    b = a.copy()
    b[:2 * masked:2, 1] = -20
    result = compute_masking_matrix({"k": a, "b": b}, {"k": "kick", "b": "bass"},
                                    {"k": np.ones(40), "b": np.ones(40)})
    assert bool(result) == expected


@pytest.mark.parametrize("gain,enabled,frequency,expected", [
    (1.5, True, 1150, -.5), (-4, True, 1150, 0), (-2, False, 1150, -2), (-2, True, 600, -2),
])
def test_rev08_only_charge_active_bands(gain, enabled, frequency, expected):
    from copy import deepcopy
    tracks = _overlap("strings")
    node = _auto_eq("parametric_eq", {"bands": [{"locked": True, "params": {
        "parametric_eq.frequency": frequency, "parametric_eq.gain": gain, "parametric_eq.bandEnabled": enabled}}]})
    original = deepcopy(node)
    tracks[1]["effects"] = [node]
    assert mix_tracks(tracks, SR, "Fast")["maskingFindings"][0]["recommendedCutDB"] == expected
    assert node == original


def test_rev08_automated_band_and_preview(monkeypatch):
    from AudioEngine import mixer
    tracks = _overlap("strings")
    tracks[1]["effects"] = [_auto_eq("parametric_eq", {"parametric_eq.frequency": 1140.4})]
    lane = dict(effectId="e", targetParam="parametric_eq.gain", mode="manual", bounds=[-12, 12],
                interpolation="hold", smoothingMs=20, points=[dict(frame=0, value=0), dict(frame=SR, value=-2)])
    monkeypatch.setattr(mixer, "detect_issues_and_plan", lambda *a, **kw: {"actions": []})
    wet = mix_tracks(tracks, SR, "Fast", automation=[lane])
    dry = mix_tracks(tracks, SR, "Fast", automation=[lane], intensity=0)
    assert np.max(abs(wet["pcm"][:, SR//2:SR] - dry["pcm"][:, SR//2:SR])) > .001
    np.testing.assert_allclose(wet["pcm"][:, -SR//2:], dry["pcm"][:, -SR//2:], atol=1e-6)
    preview = mix_tracks(tracks, SR, "Fast", automation=[{**lane, "_previewOrigin": 2*SR}], _preview=True)
    assert preview["maskingFindings"][0]["recommendedCutDB"] == 0


def test_rev09_frequency_lock_and_stored_budget():
    tracks = _overlap("strings")
    tracks[1]["effects"] = [
        _auto_eq("dynamic_eq", {"dynamic_eq.frequency": 1140.4, "dynamic_eq.range": 4}, ["dynamic_eq.frequency"]),
        dict(_auto_eq("parametric_eq", {"parametric_eq.frequency": 1150, "parametric_eq.gain": -1.5}), id="p")]
    trace = mix_tracks(tracks, SR, "Fast")["appliedEffects"]
    params = next(e["params"] for e in trace if e.get("id") == "e")
    assert params["dynamic_eq.frequency"] == 1140.4
    assert params["dynamic_eq.range"] == .5


def test_rev09_preserve_locked_range():
    tracks = _overlap("strings")
    tracks[1]["effects"] = [_auto_eq("dynamic_eq", {"dynamic_eq.range": 4}, ["dynamic_eq.range"])]
    trace = mix_tracks(tracks, SR, "Fast")["appliedEffects"]
    assert next(e["params"] for e in trace if e.get("id") == "e")["dynamic_eq.range"] == 4


def test_rev10_mono_pan_is_not_mute():
    tracks = _overlap("strings")
    tracks[0]["pcm"] = tracks[0]["pcm"][0]
    tracks[0]["pan"] = 1
    assert mix_tracks(tracks, SR, "Fast")["maskingFindings"]


def test_rev11_preserve_conflicts_and_quotes():
    conflict = parse_intent("tăng bass giữ nguyên bass", {"bass": 72})
    assert conflict["status"] == "INTENT_AMBIGUOUS" and conflict["changes"] == []
    assert conflict["goals"]["bass"] == 72
    assert parse_intent('tăng vocal "giữ nguyên bass" giảm bass')["goals"]["bass"] == 35
    assert parse_intent("punch mạnh hơn giảm bass")["goals"] == dict(punch=70, bass=35, vocal=50, space=50)


def test_rev08_mask_limit_fades_before_boundary(monkeypatch):
    from AudioEngine import graph
    monkeypatch.setattr(graph, "apply_effect", lambda kind, pcm, sr, params: (np.zeros_like(pcm), 0))
    pcm = np.ones((2, SR // 2), np.float32)
    action = dict(effect="parametric_eq", params={}, maskFrames=np.ones(10),
                  maskLimit=np.repeat([1., 0.], 5))
    out, _, trace = graph.apply_persisted_chain(pcm, SR, [], [], [action])
    assert np.max(abs(np.diff(out[0]))) < .002
    np.testing.assert_array_equal(out[:, SR // 4:], pcm[:, SR // 4:])
    assert trace[0]["params"] == {}


def test_rev09_two_auto_nodes_share_cap():
    tracks = _overlap("strings")
    node = _auto_eq("dynamic_eq", {"dynamic_eq.q": 2}, ["dynamic_eq.q"])
    tracks[1]["effects"] = [node, dict(node, id="f")]
    trace = mix_tracks(tracks, SR, "Fast")["appliedEffects"]
    assert [e["params"]["dynamic_eq.range"] for e in trace if e.get("id") in ("e", "f")] == [1, 1]


def _moving_eq_tracks():
    tracks = _overlap("strings")
    tracks[1]["effects"] = [
        _auto_eq("parametric_eq", {"bands": [{"params": {
            "parametric_eq.frequency": 600, "parametric_eq.gain": -2}}]}),
        dict(_auto_eq("dynamic_eq", {"dynamic_eq.threshold": -45}), id="dyn")]
    return tracks


def _frequency_lane(values, interpolation="hold"):
    return dict(effectId="dyn", targetParam="dynamic_eq.frequency", mode="manual",
                bounds=[20, 20000], interpolation=interpolation, smoothingMs=20,
                points=[dict(frame=round(t * SR), value=v) for t, v in values])


def test_rev12_late_change_does_not_rewrite_first_second():
    tracks = _moving_eq_tracks()
    def render(end):
        return mix_tracks(tracks, SR, "Fast", automation=[_frequency_lane([(0, 1200), (1.5, end)])])
    fixed, moving = render(1200), render(600)
    np.testing.assert_allclose(moving["pcm"][:, :SR], fixed["pcm"][:, :SR], atol=1e-6)
    assert np.max(abs(moving["pcm"][:, -SR//4:] - fixed["pcm"][:, -SR//4:])) > .001
    assert moving["maskingFindings"][0]["recommendedCutDB"] == -2


@pytest.mark.parametrize("command,vocal,bass,space", [
    ("giữ nguyên bass vocal 65%", 65, 72, 50),
    ("giữ nguyên bass giọng rõ hơn", 55, 72, 50),
    ("giữ nguyên bass không gian rộng hơn", 40, 72, 65),
    ("bass mạnh hơn vocal 65%", 65, 92, 50),
    ("GIU NGUYEN BASS VOCAL 65% giam khong gian", 65, 72, 35),
    ("don't change bass voice 65%", 65, 72, 50),
    ("giữ nguyên bass và vocal", 40, 72, 50),
    ("giữ nguyên vocal và bass", 40, 72, 50),
])
def test_rev13_target_scope(command, vocal, bass, space):
    result = parse_intent(command, {"vocal": 40, "bass": 72})
    assert result["status"] == "INTENT_OK"
    assert result["goals"] == dict(vocal=vocal, bass=bass, space=space, punch=50)


@pytest.mark.parametrize("hz", [32, 39, 181, 185])
def test_rev14_outside_band(hz):
    tracks = [dict(id="k", role="kick", pcm=tone(hz, 2, .02)),
              dict(id="b", role="electric_bass", pcm=tone(hz, 2, .2))]
    assert not mix_tracks(tracks, SR, "Fast")["maskingFindings"]


@pytest.mark.parametrize("method", ["hold", "linear", "smooth"])
def test_rev12_dsp_block_budget_and_recovery(monkeypatch, method):
    from copy import deepcopy
    from AudioEngine import graph
    from AudioEngine.mixer import _erb_band
    tracks = _moving_eq_tracks()
    tracks[1]["pcm"] = tracks[1]["pcm"][:, :-17]
    tracks[0]["pcm"] = tracks[0]["pcm"][:, :-17]
    lane = _frequency_lane([(0, 1200), (.4, 1200), (.6, 600), (1., 600), (1.2, 1200)], method)
    original = deepcopy((tracks[1]["effects"], lane))
    blocks = []
    apply = graph.apply_effect

    def observe(kind, pcm, sr, params, **kwargs):
        if kind == "dynamic_eq" and params.get("dynamic_eq.threshold") == -45:
            blocks.append((params["dynamic_eq.frequency"], params["dynamic_eq.range"]))
        return apply(kind, pcm, sr, params, **kwargs)

    monkeypatch.setattr(graph, "apply_effect", observe)
    result = mix_tracks(tracks, SR, "Fast", automation=[lane])
    assert result["pcm"].shape == (2, 2 * SR - 17)
    assert np.isfinite(result["pcm"]).all()
    assert len(blocks) == (2 * SR - 17 + 1023) // 1024
    assert blocks[0][1] == blocks[-1][1] == 2
    assert any(db == 0 for _, db in blocks)
    for hz, db in blocks:
        assert db == (0 if _erb_band(hz) == _erb_band(600) else 2)
    assert (tracks[1]["effects"], lane) == original
    assert next(e for e in result["appliedEffects"] if e.get("id") == "dyn")["params"]["dynamic_eq.range"] == 2


def test_rev12_two_nodes_share_only_while_coincident():
    from AudioEngine.mixer import _eq_budget
    controls = [dict(_auto_eq("dynamic_eq", {}), id=name) for name in ("dyn", "other")]
    action = dict(effect="dynamic_eq", params={"dynamic_eq.frequency": 1200, "dynamic_eq.range": 3.5})
    lane = _frequency_lane([(0, 600), (.5, 1200), (1.25, 600)])
    _eq_budget(controls, [action], [lane], 2, 2 * SR, SR)
    for _, curve in action["eqAmounts"].values():
        assert curve[0] == curve[-1] == 2
        assert curve[45] == 1
        assert np.all((curve >= 1) & (curve <= 2))


def test_rev12_automated_range_takes_precedence():
    from AudioEngine.mixer import _eq_budget, _erb_band
    controls = [dict(_auto_eq("dynamic_eq", {}), id="dyn")]
    action = dict(effect="dynamic_eq", params={"dynamic_eq.frequency": 1200, "dynamic_eq.range": 3.5})
    freq = _frequency_lane([(0, 600), (1, 1200)])
    amount = dict(_frequency_lane([(0, 1), (1, 1.5)]), targetParam="dynamic_eq.range", bounds=[0, 12])
    remaining = _eq_budget(controls, [action], [freq, amount], 2, 2 * SR, SR)
    assert "eqAmounts" not in action
    result = mix_tracks(_moving_eq_tracks(), SR, "Fast", automation=[freq, amount])
    trace = next(e for e in result["appliedEffects"] if e.get("id") == "dyn")
    assert trace["params"]["dynamic_eq.range"] == pytest.approx(1.5)
    assert remaining[_erb_band(600), 0] == 1
    assert remaining[_erb_band(600), -1] == 2
    assert remaining[_erb_band(1200), -1] == pytest.approx(.5)


@pytest.mark.parametrize("value", [0, 65, 100])
def test_rev13_compound_command_equivalence(value):
    goals = {"vocal": 40, "bass": 72}
    parts = ["giữ nguyên bass", f"vocal {value}%", "giảm không gian"]
    result = parse_intent(" ".join(parts), goals)
    assert result == parse_intent(", ".join(parts), goals)
    assert result["goals"] == dict(vocal=value, bass=72, space=35, punch=50)
    assert goals == {"vocal": 40, "bass": 72}


@pytest.mark.parametrize("text,status", [
    ("giữ nguyên bass vocal 101%", "INTENT_UNSUPPORTED"),
    ("giữ nguyên bass vocal 65,5%", "INTENT_UNSUPPORTED"),
    ("giữ nguyên bass vocal 65% tăng bass", "INTENT_AMBIGUOUS"),
    ("giữ nguyên bass vocal 65% vocal 70%", "INTENT_AMBIGUOUS"),
    ("tăng vocal và 65%", "INTENT_AMBIGUOUS"),
])
def test_rev13_atomic_rejection(text, status):
    r = parse_intent(text, {"vocal": 40, "bass": 72})
    assert r["status"] == status and not r["changes"]
    assert r["goals"] == dict(vocal=40, bass=72, space=50, punch=50)


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
def test_rev14_edges_phases_and_stereo(sr):
    from AudioEngine.mixer import _mask_frames
    hop = sr // 20
    frequencies = [20, 30, 32, 35, 39, 40, 41, 43, 45, 49, 60, 80, 100, 120, 160, 171, 175, 179, 180, 181, 185, 190, 200, 890, 1000, 1200]
    phases = np.arange(8) * np.pi / 4
    hz = np.repeat(frequencies, len(phases))
    wave = .1 * np.sin(2 * np.pi * hz[:, None] * np.arange(hop) / sr + np.tile(phases, len(frequencies))[:, None])
    for pcm in (wave.reshape(1, -1), np.stack((wave.ravel(), -wave.ravel()))):
        low = np.full((len(hz), 3), -120.)
        bands, _ = _mask_frames({}, pcm.astype("f"), sr, pcm.shape[1], [], [], 0, low)
        accepted = low.max(axis=1) > np.maximum(-90, bands.max(axis=1) - 55)
        np.testing.assert_array_equal(accepted, (hz >= 40) & (hz <= 180))


def test_rev14_mixed_source_keeps_in_range_harmonic():
    tracks = [dict(id="k", role="kick", pcm=tone(32, 2, .02) + tone(96, 2, .02)),
              dict(id="b", role="electric_bass", pcm=tone(32, 2, .2) + tone(96, 2, .2))]
    assert mix_tracks(tracks, SR, "Fast")["maskingFindings"]


def test_rev12_static_detector_keeps_history_before_late_reservation():
    tracks = _overlap("strings")
    tracks[1]["effects"] = [
        dict(_auto_eq("parametric_eq", {"parametric_eq.gain": -2}), id="dyn"),
        dict(_auto_eq("dynamic_eq", {"dynamic_eq.threshold": -45}), id="fixed")]

    def render(end):
        lane = dict(_frequency_lane([(0, 600), (1.5, end)]), targetParam="parametric_eq.frequency")
        return mix_tracks(tracks, SR, "Fast", automation=[lane])["pcm"]

    fixed, moving = render(600), render(944)
    np.testing.assert_allclose(fixed[:, :SR], moving[:, :SR], atol=1e-6)
    assert np.max(abs(fixed[:, -SR//4:] - moving[:, -SR//4:])) > .001


@pytest.mark.parametrize("stretch", [50, 80, 95, 100, 105, 120, 200])
def test_rev15_timing_before_moving_eq(stretch):
    tracks = _moving_eq_tracks()
    tracks[1]["permissions"] = {"timing": True}
    tracks[1]["effects"].insert(0, dict(_auto_eq("timing", {"timing.stretch": stretch}),
                                        id="time", mode="manual"))
    lane = dict(_frequency_lane([(0, 1200), (1.5, 600)]), smoothingMs=50)
    pcm = mix_tracks(tracks, SR, "Fast", automation=[lane])["pcm"]
    assert pcm.shape == (2, 2 * SR) and np.isfinite(pcm).all()


@pytest.mark.parametrize("allowed", [True, False])
def test_rev15_per_node_lengths_and_midpoint(allowed):
    from AudioEngine.mixer import _eq_budget
    from AudioEngine.graph import BLOCK_SIZE
    timing = dict(_auto_eq("timing", {"timing.stretch": 50}), id="time", mode="manual")
    dyn = dict(_auto_eq("dynamic_eq", {}), id="dyn")
    nodes = [dyn, timing, dict(dyn, id="second"), dict(timing, id="last"), dict(dyn, id="third")]
    lane = dict(_frequency_lane([(0, 1200), (1.5, 600)]), smoothingMs=50)
    stretch = dict(_frequency_lane([(0, 100), (.5, 120)]), effectId="time",
                   targetParam="timing.stretch", bounds=[50, 200])
    action = dict(effect="dynamic_eq", params={"dynamic_eq.frequency": 1200, "dynamic_eq.range": 3})
    perms = dict(timing=allowed, timing_region=dict(startFrame=100, endFrame=40100))
    remaining = _eq_budget(nodes, [action], [lane, stretch], 2, 96000, SR, perms)
    assert remaining.shape[1] == 40
    lengths = [96000, 104000, 84000] if allowed else [96000] * 3
    for node, frames in zip(nodes[::2], lengths):
        curve = action["eqAmounts"][node["id"]][1]
        assert len(curve) == (frames + BLOCK_SIZE - 1) // BLOCK_SIZE
        assert np.all((curve >= 0) & (curve <= 2))


@pytest.mark.parametrize("method", ["hold", "linear", "smooth"])
@pytest.mark.parametrize("end", [0, -2])
def test_rev16_future_gain_preserves_prefix(method, end):
    tracks = _overlap("strings")
    tracks[1]["effects"] = [_auto_eq("parametric_eq", {"parametric_eq.frequency": 1140.4})]

    def render(value):
        lane = dict(_frequency_lane([(0, -1), (1.25, -1), (1.5, value)], method),
                    effectId="e", targetParam="parametric_eq.gain", bounds=[-18, 18], smoothingMs=50)
        return mix_tracks(tracks, SR, "Fast", automation=[lane])["pcm"]

    flat, changed = render(-1), render(end)
    np.testing.assert_allclose(flat[:, :SR], changed[:, :SR], atol=1e-6, rtol=0)
    assert np.max(abs(flat[:, -SR//4:] - changed[:, -SR//4:])) > 1e-5


@pytest.mark.parametrize("command,expected", [
    ("giữ nguyên vocal và bass giảm không gian", (40, 72, 35, 50)),
    ("Keep vocal and bass, reduce space", (40, 72, 35, 50)),
    ("giu nguyen bass va khong gian tang vocal", (55, 72, 50, 50)),
    ("giữ nguyên vocal, bass và không gian tăng punch", (40, 72, 50, 65)),
    ("giữ nguyên bass và vocal 65%", (65, 72, 50, 50)),
    ("giữ nguyên bass và vocal không tăng punch", (40, 72, 50, 50)),
])
def test_rev17_list_scope(command, expected):
    result = parse_intent(command, {"vocal": 40, "bass": 72})
    assert result["status"] == "INTENT_OK"
    assert result["goals"] == dict(zip(("vocal", "bass", "space", "punch"), expected))


def test_rev17_keep_conflict_discards_entire_draft():
    goals = dict(vocal=40, bass=72, space=50, punch=50)
    result = parse_intent("giảm punch, giữ nguyên bass và vocal tăng vocal", goals)
    assert result["status"] == "INTENT_AMBIGUOUS"
    assert result["goals"] == goals and result["changes"] == []


@pytest.mark.parametrize("amplitude", [.2, -.2])
def test_rev18_kick_harmonic_does_not_drop_cut(amplitude):
    tracks = [dict(id="k", role="kick", pcm=tone(40, 2, .02) + tone(80, 2, .02 * amplitude)),
              dict(id="b", role="electric_bass", pcm=tone(40, 2, .2))]
    cut, = mix_tracks(tracks, SR, "Fast")["maskingFindings"]
    assert cut["centerHz"] == 62.5 and cut["recommendedCutDB"] == -3


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
def test_rev18_19_unrounded_edges_and_phase(sr):
    from AudioEngine.mixer import _edge_fit, _edge_in_range
    hop = sr // 20
    phase = np.arange(16)[:, None] * np.pi / 8
    for hz in (39.69, 39.70, 39.74, 39.75, 39.76, 40, 180, 180.24, 180.25, 180.26, 180.30, 180.31):
        index = round(hz / 20)
        t = 2 * np.pi * hz * np.arange(hop) / sr
        for gain in ([0, .2, -.2] if hz <= 40 else [0]):
            x = np.sin(t + phase) + gain * np.sin(2 * t + 3 * phase)
            stereo = np.stack((x, -x)).astype("f")
            spectrum = np.fft.rfft(stereo * np.hanning(hop).astype("f"), axis=2) / hop
            local = spectrum[:, :, index-1:index+4]
            actual = _edge_in_range(local, np.mean(abs(spectrum)**2, axis=0), index, sr, hop)
            np.testing.assert_array_equal(actual, 39.75 <= hz <= 180.25)
            estimate, valid = _edge_fit(local if gain else local[:, :, :3], sr, hop, index, 2 if gain else 0)
            assert valid.all() and np.max(abs(estimate - hz)) < .01
    pure = np.sin(2 * np.pi * 80 * np.arange(hop) / sr + phase)
    local = np.fft.rfft(pure * np.hanning(hop), axis=1)[None, :, 1:6]
    assert not _edge_fit(local, sr, hop, 2, 2)[1].any()


@pytest.mark.parametrize("root,other", [(40, 60), (40, 80), (180, 220), (180, 240)])
def test_rev18_neighboring_tones_keep_real_peak(root, other):
    from AudioEngine.mixer import _mask_frames
    t = 2 * np.pi * np.arange(SR // 20) / SR
    phases = np.arange(16)[:, None] * np.pi / 8
    for amplitude in (.2, 1):
        wave = np.sin(root * t) + amplitude * np.sin(other * t + phases)
        low = np.full((len(phases), 3), -120.)
        _mask_frames({}, wave.astype("f").reshape(1, -1), SR, wave.size, [], [], 0, low)
        assert np.all(low.max(axis=1) > -70)


def test_rev15_shortened_node_ignores_future_points():
    tracks = _moving_eq_tracks()
    tracks[1]["permissions"] = {"timing": True}
    tracks[1]["effects"].insert(0, dict(_auto_eq("timing", {"timing.stretch": 50}),
                                        id="time", mode="manual"))

    def render(end):
        lane = dict(_frequency_lane([(0, 1200), (1.5, end)]), smoothingMs=50)
        return mix_tracks(tracks, SR, "Fast", automation=[lane])["pcm"]

    np.testing.assert_array_equal(render(600), render(1200))


def test_rev16_gate_closes_and_reopens_at_local_gain():
    from AudioEngine.graph import apply_persisted_chain
    pcm = tone(1200, 1)
    gate = np.repeat([1., 0., 1., 1.], 5)
    params = {"parametric_eq.frequency": 1200, "parametric_eq.gain": -2.}
    action = dict(effect="parametric_eq", params=params, maskFrames=gate, maskLimit=gate,
                  maskCuts=np.repeat([1., 1., 2., 1.], 5))
    out, _, trace = apply_persisted_chain(pcm, SR, [], [], [action])
    np.testing.assert_array_equal(out[:, SR//4:SR//2], pcm[:, SR//4:SR//2])
    for start, gain in [(0, -1), (SR//2, -2), (3*SR//4, -1)]:
        region = slice(start + SR//6, start + SR//5)
        assert 20 * np.log10(np.linalg.norm(out[:, region]) / np.linalg.norm(pcm[:, region])) == pytest.approx(gain, abs=.01)
    assert trace[0]["params"] == params


@pytest.mark.parametrize("rate", [50, 80, 95, 100, 105, 120, 200])
def test_rev20_resonance_covers_same_source_as_masking(rate):
    tracks = _moving_eq_tracks()
    tracks[1]["permissions"] = {"timing": True}
    chain = tracks[1]["effects"]
    chain.insert(0, dict(_auto_eq("timing", {"timing.stretch": rate}), id="time", mode="manual"))
    lane = dict(_frequency_lane([(0, 1200), (1.5, 1200)]), smoothingMs=50)
    actual = mix_tracks(tracks, SR, "Fast", automation=[lane])
    chain[1]["paramLocks"] = ["parametric_eq.q"]
    control = mix_tracks(tracks, SR, "Fast", automation=[lane])
    assert actual["maskingFindings"][0]["recommendedCutDB"] == 0
    np.testing.assert_allclose(actual["pcm"], control["pcm"], atol=1e-6, rtol=0)


@pytest.mark.parametrize("suffix", ["không gian 65%", "không gian rộng hơn", "punch 65%"])
def test_rev22_keep_list_ends_before_described_target(suffix):
    goals = dict(vocal=40, bass=72, space=50, punch=50)
    target = "punch" if suffix.startswith("punch") else "space"
    for cmd in ("giữ nguyên vocal và bass " + suffix, "giữ nguyên vocal và bass, " + suffix,
                suffix + ", giữ nguyên vocal và bass"):
        result = parse_intent(cmd, goals)
        assert result["status"] == "INTENT_OK"
        assert result["goals"] == {**goals, target: 65}
        assert all(c["goal"] == target or not c["delta"] for c in result["changes"])


@pytest.mark.parametrize("hz,other,level,center,cut", [(40, 60, .02, 62.5, -3), (180, 220, 1.2, 168.2, 0)])
def test_rev21_rev23_edge_detection_survives_phase_flip(hz, other, level, center, cut):
    for sign in [-1, 1]:
        tracks = [dict(id="k", role="kick", pcm=tone(hz, 2, .02) + tone(other, 2, sign * level * .02)),
                  dict(id="b", role="electric_bass", pcm=tone(hz, 2, .2))]
        finding, = mix_tracks(tracks, SR, "Fast")["maskingFindings"]
        assert (finding["centerHz"], finding["recommendedCutDB"]) == (center, cut)


@pytest.mark.parametrize("rates", [(50,), (120,), (50, 200), (120, 80)])
def test_rev20_partial_timing_budget_matches_forward_clock(rates):
    from AudioEngine.mixer import _eq_budget, _erb_band
    from AudioEngine.graph import automation_blocks
    frames = 96017
    source = np.arange(frames) + .5
    length = frames
    chain = []
    for i, rate in enumerate(rates):
        chain.append(dict(_auto_eq("timing", {"timing.stretch": rate}), id=str(i), mode="manual"))
        end = min(48631, length)
        size = round((end - 3571) * rate / 100)
        source = np.interp(source, [0, 3571, end, length], [0, 3571, 3571 + size, length + size - (end - 3571)])
        length += size - (end - 3571)
    params = {"dynamic_eq.range": 2}
    chain.append(dict(_auto_eq("dynamic_eq", params), id="dyn", mode="manual"))
    lane = dict(_frequency_lane([(0, 1200), (.4, 600), (1.2, 1200)]), smoothingMs=50)
    perms = dict(timing=True, timing_region=dict(startFrame=3571, endFrame=48631))
    budget = _eq_budget(chain, [], [lane], 2, frames, SR, perms)
    # Independent per-sample forward mapping, including the two overlapping blocks.
    for freq in (600, 1200):
        band = _erb_band(freq)
        occupied = np.zeros(frames, bool)
        for start, _, stop, block in automation_blocks(params, [lane], length, SR):
            if _erb_band(block["dynamic_eq.frequency"]) == band:
                occupied |= (source >= start) & (source < stop)
        expected = np.logical_or.reduceat(occupied, np.arange(0, frames, SR // 20))
        np.testing.assert_array_equal(budget[band], np.where(expected, 0, 2))


@pytest.mark.parametrize("cmd", [
    "giữ nguyên vocal, bass và punch không gian 65%",
    "giu nguyen vocal va bass khong gian rong hon",
    "keep vocal and bass space 65%",
])
def test_rev22_preserve_conjoined_goals(cmd):
    original = dict(vocal=40, bass=72, punch=50, space=50)
    result = parse_intent(cmd, original)
    assert result["status"] == "INTENT_OK"
    assert result["goals"] == {**original, "space": 65}
    conflict = parse_intent(cmd + ", giảm bass", original)
    assert conflict["status"] == "INTENT_AMBIGUOUS"
    assert conflict["goals"] == original and not conflict["changes"]


@pytest.mark.parametrize("sign", [1, -1])
def test_rev24_distant_peak_preserves_bass_cut(sign):
    noise = np.random.default_rng(14).normal(0, .05, 2 * SR)
    kick = tone(180, 2, .02) + tone(240, 2, sign * .002)
    bass = tone(125, 2, .15) + noise.astype(np.float32)
    tracks = [dict(id="k", role="kick", pcm=kick), dict(id="b", role="electric_bass", pcm=bass)]
    finding, = mix_tracks(tracks, SR, "Fast")["maskingFindings"]
    assert (finding["centerHz"], finding["recommendedCutDB"]) == (168.2, -3)


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
def test_rev24_distant_peak_keeps_edge_classification(sr):
    from AudioEngine.mixer import _edge_in_range
    hop = sr // 20
    t = 2 * np.pi * np.arange(hop) / sr
    phases = np.arange(16)[:, None] * np.pi / 8
    for hz in (180, 180.24, 180.26, 181):
        for level in (.05, .1, .15, .2):
            x = np.sin(hz * t) + level * np.sin(240 * t + phases)
            spectrum = np.fft.rfft(np.stack([x, -x]).astype("f") * np.hanning(hop).astype("f")) / hop
            power = np.mean(abs(spectrum)**2, axis=0)
            np.testing.assert_array_equal(_edge_in_range(spectrum[:, :, 8:13], power, 9, sr, hop), hz <= 180.25)


@pytest.mark.parametrize("vocal", [40, 65])
@pytest.mark.parametrize("command", [
    "giữ nguyên vocal và bass rồi không gian 65%",
    "giữ nguyên vocal và bass cho không gian rộng hơn",
    "giữ nguyên vocal và bass đồng thời tăng không gian",
    "giu nguyen vocal va bass roi khong gian 65%",
    "giu nguyen vocal va bass dong thoi tang khong gian",
])
def test_rev25_keep_list_with_connector(command, vocal):
    original = dict(vocal=vocal, bass=72, space=50, punch=50)
    result = parse_intent(command, original)
    assert result["status"] == "INTENT_OK"
    assert result["goals"] == {**original, "space": 65}
    assert all(c["goal"] == "space" or not c["delta"] for c in result["changes"])
    conflict = parse_intent(command + ", giảm bass", original)
    assert conflict["status"] == "INTENT_AMBIGUOUS"
    assert conflict["goals"] == original and not conflict["changes"]


@pytest.mark.parametrize("command, bass, space, punch", [
    ("đồng thời tăng không gian", 72, 65, 50),
    ("tăng không gian đồng thời giảm punch", 72, 65, 35),
    ("tăng động", 72, 50, 65),
    ("tăng không gian “đồng thời giảm bass”", 72, 65, 50),
    ("giữ nguyên vocal và bass 65%", 65, 50, 50),
])
def test_rev26_connector_and_direct_targets(command, bass, space, punch):
    result = parse_intent(command, dict(vocal=40, bass=72))
    assert result["status"] == "INTENT_OK"
    assert result["goals"] == dict(vocal=40, bass=bass, space=space, punch=punch)


@pytest.mark.parametrize("near,far", [(.001, .004), (.0004, .002)])
@pytest.mark.parametrize("sign", [1, -1])
def test_rev28_two_neighbours_do_not_hide_kick(near, far, sign):
    kick = tone(180, 2, .02) - tone(200, 2, near) + tone(240, 2, sign * far)
    noise = np.random.default_rng(14).normal(0, .05, 2 * SR)
    bass = tone(125, 2, .15) + noise.astype(np.float32)
    tracks = [dict(id="k", role="kick", pcm=kick), dict(id="b", role="electric_bass", pcm=bass)]
    finding, = mix_tracks(tracks, SR, "Fast")["maskingFindings"]
    assert (finding["centerHz"], finding["recommendedCutDB"]) == (168.2, -3)


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
def test_rev28_mixed_neighbours_require_real_in_range_root(sr):
    from AudioEngine.mixer import _mask_frames
    t = 2 * np.pi * np.arange(sr // 20) / sr
    phase = np.arange(8)[:, None] * np.pi / 4
    neighbours = .05 * np.sin(200*t + phase) + .2 * np.sin(240*t - 2*phase)
    for root in (0, 180, 180.24, 180.26):
        wave = np.sin(root*t) + neighbours
        stereo = np.stack([wave, -wave]).reshape(2, -1).astype("f")
        low = np.full((len(phase), 3), -120.)
        _mask_frames({}, stereo, sr, wave.size, [], [], 0, low)
        np.testing.assert_array_equal(low.max(axis=1) > -70, 0 < root <= 180.25)


@pytest.mark.parametrize("group,explicit", [
    ("giảm đồng thời bass và punch", "giảm bass và giảm punch"),
    ("tăng đồng thời bass và punch", "tăng bass và tăng punch"),
    ("giảm đồng thời bass và không gian", "giảm bass và giảm không gian"),
    ("không tăng đồng thời bass và punch", "không tăng bass và không tăng punch"),
    ("giảm đồng thời bass và punch rồi tăng vocal", "giảm bass và giảm punch rồi tăng vocal"),
    ("giam nhe dong thoi bass, vocal va punch", "giam nhe bass, giam nhe vocal va giam nhe punch"),
    ("giảm đồng thời vocal và bass, punch 65%", "giảm vocal và giảm bass, punch 65%"),
    ("giảm đồng thời bass và punch và tăng vocal", "giảm bass và giảm punch và tăng vocal"),
    ("giảm đồng thời bass và punch, không gian rộng hơn", "giảm bass và giảm punch, không gian rộng hơn"),
])
def test_rev29_shared_direction(group, explicit):
    goals = dict(vocal=40, bass=72, space=50, punch=50)
    expected = parse_intent(explicit, goals)
    assert expected["status"] == "INTENT_OK"
    assert parse_intent(group, goals) == expected


def test_rev29_prohibition_applies_to_each_list_member():
    for target in ("bass", "punch"):
        result = parse_intent("không tăng đồng thời bass và punch rồi tăng " + target)
        assert result["status"] == "INTENT_AMBIGUOUS" and result["changes"] == []


@pytest.mark.parametrize("verb,tail", [
    ("giảm", "cho tôi"), ("giảm", "một chút"), ("giảm", "xuống"),
    ("không tăng", "cho tôi"), ("đừng tăng", "nhé"), ("giảm nhẹ", "giúp mình"),
    ("giam", "cho toi"), ("giảm", "“bài 1”"),
])
def test_rev30_group_with_trailing_words(verb, tail):
    grouped = parse_intent(f"{verb} đồng thời bass và punch {tail}")
    explicit = parse_intent(f"{verb} bass và {verb} punch {tail}")
    assert grouped == explicit
    assert grouped["status"] == "INTENT_OK"
    assert grouped["goals"]["punch"] <= 50


def test_rev30_independent_targets_and_prohibitions():
    for suffix in ("cho vocal 65%", "không gian rộng hơn", "tăng vocal"):
        assert parse_intent("giảm đồng thời bass và punch " + suffix) == parse_intent("giảm bass và giảm punch " + suffix)
    assert parse_intent("giảm đồng thời bass và punch 65%")["goals"] == dict(vocal=50, bass=35, space=50, punch=65)
    assert parse_intent("giảm đồng thời bass và punch 101%")["status"] != "INTENT_OK"
    assert parse_intent("không tăng đồng thời bass và punch cho tôi rồi tăng punch")["status"] == "INTENT_AMBIGUOUS"
    assert parse_intent("giảm đồng thời bass và punch rồi abc")["status"] == "INTENT_PARTIAL"


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("neighbour", [200, 220])
def test_rev32_three_tones_across_phases(sr, neighbour):
    from AudioEngine.mixer import _mask_frames
    t = np.arange(sr // 20) * (2 * np.pi / sr)
    u, v = np.indices((8, 8)).reshape(2, 64, 1) * np.pi / 4
    for near, far in [(.15, .2), (.2, .1), (.3, .1)]:
        adjacent = near * np.sin(neighbour*t + u) + far * np.sin(240*t + v)
        for root in (0, 180, 180.24, 180.26, 181):
            wave = np.sin(root*t) + adjacent
            stereo = .02 * np.stack([wave, -wave]).reshape(2, -1).astype("f")
            low = np.full((64, 3), -120.)
            _mask_frames({}, stereo, sr, wave.size, [], [], 0, low)
            np.testing.assert_array_equal(low.max(axis=1) > -70, 0 < root <= 180.25)


def test_rev32_kick_with_stronger_200_hz_neighbour():
    kick = tone(180, 2, .02) - tone(200, 2, .003) - tone(240, 2, .004)
    bass = tone(125, 2, .15) + np.random.default_rng(14).normal(0, .05, 2*SR).astype("f")
    tracks = [dict(id="k", role="kick", pcm=kick), dict(id="b", role="electric_bass", pcm=bass)]
    finding, = mix_tracks(tracks, SR, "Fast")["maskingFindings"]
    assert (finding["centerHz"], finding["recommendedCutDB"]) == (168.2, -3)


@pytest.mark.parametrize("group,explicit,bass,punch", [
    ("giảm đồng thời bass nhẹ và punch", "giảm bass nhẹ và giảm punch", 40, 35),
    ("giảm đồng thời bass và punch rất mạnh", "giảm bass và giảm punch rất mạnh", 35, 30),
    ("không tăng đồng thời bass nhẹ và punch", "không tăng bass nhẹ và không tăng punch", 50, 50),
    ("giam dong thoi bass manh va punch nhe", "giam bass manh va giam punch nhe", 30, 40),
    ("giảm nhẹ đồng thời bass và punch", "giảm nhẹ bass và giảm nhẹ punch", 40, 40),
    ("giảm mạnh đồng thời bass nhẹ và punch", "giảm bass nhẹ và giảm mạnh punch", 40, 30),
    ("giảm đồng thời bass nhẹ và punch 65%", "giảm bass nhẹ và punch 65%", 40, 65),
])
def test_rev33_group_intensity(group, explicit, bass, punch):
    for goals in [dict(vocal=50, bass=50), dict(vocal=40, bass=72)]:
        result = parse_intent(group, goals)
        assert result == parse_intent(explicit, goals)
        assert result["status"] == "INTENT_OK"
        assert result["goals"] == dict(vocal=goals["vocal"], bass=goals["bass"]+bass-50, space=50, punch=punch)


def test_rev33_group_veto_survives_modifier():
    assert parse_intent("không tăng đồng thời bass nhẹ và punch rồi tăng punch")["status"] == "INTENT_AMBIGUOUS"


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("root,near,far,frames", [(180, .004, 0, 40), (182, .006, .004, 80)])
def test_rev34_rev35_between_bin_neighbour(sr, root, near, far, frames):
    from AudioEngine.mixer import _mask_frames
    t = np.arange(frames * (sr // 20)) * (2 * np.pi / sr)
    for phase in (0, np.pi/2, np.pi, 3*np.pi/2):
        x = .02*np.sin(root*t) + near*np.sin(210*t+phase) + far*np.sin(240*t)
        low = np.full((frames, 3), -120.)
        _mask_frames({}, np.stack([x, -x]).astype("f"), sr, len(x), [], [], 0, low)
        np.testing.assert_array_equal(low.max(axis=1) > -70, root == 180)


@pytest.mark.parametrize("suffix", ["cho tôi", "giúp tôi", "hơn"])
@pytest.mark.parametrize("verb", ["giảm", "không tăng"])
def test_rev36_group_suffix_preserves_direction(suffix, verb):
    for goals in (None, dict(vocal=61, bass=70, space=25, punch=40)):
        group = parse_intent(f"{verb} đồng thời bass nhẹ {suffix} và punch", goals)
        explicit = parse_intent(f"{verb} bass nhẹ và {verb} punch", goals)
        assert group == explicit


def test_rev36_unknown_group_suffix_does_not_apply():
    result = parse_intent("giảm đồng thời bass nhẹ tùy gì đó và punch")
    assert result["status"] == "INTENT_AMBIGUOUS"
    assert result["goals"] == dict(vocal=50, bass=50, space=50, punch=50)
    assert result["changes"] == []


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("root,near,far,a,b,p,q,seconds", [
    (178, 208, 234.5, .34, .05, 4.53, 5.76, 4),
    (183, 217, 239.3, .316, .272, .87, 6.08, 16),
])
def test_rev37_rev38_continuous_sources(sr, root, near, far, a, b, p, q, seconds):
    from AudioEngine.mixer import _mask_frames
    time = 2 * np.pi * np.arange(sr * seconds) / sr
    source = .02 * (np.sin(root*time) + a*np.sin(near*time+p) + b*np.sin(far*time+q))
    low = np.full((seconds * 20, 3), -120.)
    _mask_frames({}, np.stack([source, -source]).astype("f"), sr, len(source), [], [], 0, low)
    np.testing.assert_array_equal(low.max(axis=1) > -70, root <= 180)


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("seed", [33, 36038])
def test_rev37_rev38_boundary_mixtures(sr, seed):
    from AudioEngine.mixer import _mask_frames
    rng = np.random.default_rng(seed)
    time = 2 * np.pi * np.arange(sr // 20) / sr
    blocks, expected = [], []
    for root in (177, 178, 179, 180, 180.24, 180.26, 181, 182, 183):
        for _ in range(90):
            near, far = rng.uniform(198, 231), rng.uniform(234, 245)
            a, b = rng.uniform(.08, .45), rng.uniform(0, .3)
            p, q = rng.uniform(0, 2*np.pi, 2)
            blocks.append(.02 * (np.sin(root*time) + a*np.sin(near*time+p) + b*np.sin(far*time+q)))
            expected.append(root <= 180.25)
    source = np.asarray(blocks, dtype="f")
    low = np.full((len(blocks), 3), -120.)
    _mask_frames({}, np.stack([source, -source]).reshape(2, -1), sr, source.size, [], [], 0, low)
    np.testing.assert_array_equal(low.max(axis=1) > -70, expected)


@pytest.mark.parametrize("level", [0, .1])
def test_rev38_unresolved_boundary_does_not_start_masking(level):
    from AudioEngine.mixer import _edge_in_range
    hop = SR // 20
    rng = np.random.default_rng(38)
    source = np.zeros((2, 16, hop))
    if level:
        # The exact tolerance boundary is uncertain under noise. A clear
        # in-range 180 Hz source is covered by the noise regressions below.
        source += np.sin(2*np.pi*180.25*np.arange(hop)/SR)
        source += rng.normal(0, level, source.shape)
    spectrum = np.fft.rfft(source*np.hanning(hop), axis=2) / hop
    power = np.mean(abs(spectrum)**2, axis=0)
    assert not _edge_in_range(spectrum[:, :, 8:15], power, 9, SR, hop).any()


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("case", ["noise", "higher_component"])
def test_rev39_rev40_original_sources(sr, case):
    from AudioEngine.mixer import _mask_frames
    time = np.arange(sr*4) / sr
    if case == "noise":
        source = .02*np.sin(2*np.pi*178*time) + .0002*np.random.default_rng(39).normal(size=len(time))
    else:
        source = (.02*np.sin(2*np.pi*180*time) + .004*np.sin(2*np.pi*210*time+np.pi/2)
                  + .002*np.sin(2*np.pi*260*time))
    low = np.full((80, 3), -120.)
    _mask_frames({}, np.stack([source,-source]).astype("f"), sr, len(time), [], [], 0, low)
    assert (low.max(axis=1) > -70).all()


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("mode", ["mono", "same", "anti"])
def test_rev39_rev40_independent_sources(sr, mode):
    from AudioEngine.mixer import _mask_frames
    rng = np.random.default_rng(39040)
    time = np.arange(sr//20) * 2*np.pi/sr
    blocks, expected = [], []
    for root in (178,180,181,182,183):
        for noise in (.00005,.0001,.0002):
            for phase in (0,np.pi/2):
                blocks.append(.02*np.sin(root*time+phase) + noise*rng.normal(size=len(time)))
                expected.append(root <= 180)
        for far in (246,250,260,280,300):
            for amount in (.001,.002,.004):
                for phase in (0,np.pi/2):
                    blocks.append(.02*np.sin(root*time+phase) + .004*np.sin(210*time+np.pi/2)
                                  + amount*np.sin(far*time))
                    expected.append(root <= 180)
    for noise in (.00005,.0001,.0002):
        blocks.append(noise*rng.normal(size=len(time)))
        expected.append(False)
    for far in (240,260,300):
        blocks.append(.004*np.sin(far*time))
        expected.append(False)
    source = np.asarray(blocks, dtype="f")
    pcm = (source.reshape(1,-1) if mode == "mono" else
           np.stack([source, -source if mode == "anti" else source]).reshape(2,-1))
    low = np.full((len(blocks),3), -120.)
    _mask_frames({}, pcm, sr, source.size, [], [], 0, low)
    np.testing.assert_array_equal(low.max(axis=1) > -70, expected)


@pytest.mark.parametrize("sr", [44100,48000,96000])
def test_rev39_noisy_tolerance_boundary(sr):
    from AudioEngine.mixer import _mask_frames
    rng = np.random.default_rng(39040)
    time = np.arange(sr//20) * 2*np.pi/sr
    for root in (180.24,180.25,180.26):
        for noise in (0,.00005,.0001,.0002):
            blocks = .02*np.sin(root*time)[None,:] + noise*rng.normal(size=(80,len(time)))
            low = np.full((80,3), -120.)
            _mask_frames({}, np.stack([blocks,blocks]).reshape(2,-1).astype("f"), sr, blocks.size, [], [], 0, low)
            accepted = low.max(axis=1) > -70
            if root > 180.25:
                assert not accepted.any()
            elif noise == 0:
                assert accepted.all()


def test_rev39_uncertainty_matches_numerical_jacobian():
    from AudioEngine.mixer import _edge_fit, _edge_weight
    hop = SR//20
    time = np.arange(hop)/SR
    window = np.hanning(hop)
    source = .02*np.sin(2*np.pi*178*time) + .0002*np.random.default_rng(39).normal(size=hop)
    spectrum = np.fft.rfft(source*window)/hop
    local = spectrum[8:15][None,None,:]
    frequency, score, _, radius = _edge_fit(local,SR,hop,9,0,score=True)
    assert np.isfinite(score).all()
    weight = _edge_weight(hop,9,7)
    observed = weight @ np.r_[local.real.ravel(),local.imag.ravel()]
    def design(hz):
        phase = 2*np.pi*hz*time
        waves = np.stack([np.sin(phase),np.cos(phase)],axis=1)
        transformed = np.fft.rfft(waves*window[:,None],axis=0)[8:15]/hop
        return weight @ np.concatenate([transformed.real,transformed.imag])
    basis = design(float(frequency[0]))
    gains = np.linalg.lstsq(basis,observed,rcond=None)[0]
    residual = observed-basis@gains
    derivative = (design(float(frequency[0])+.001)-design(float(frequency[0])-.001))@gains/.002
    derivative -= basis@np.linalg.lstsq(basis,derivative,rcond=None)[0]
    expected = 3*np.sqrt((residual@residual)/(len(observed)-3)/(derivative@derivative))
    np.testing.assert_allclose(radius,expected,rtol=.02)
    # A second copy or a phase-inverted copy is not extra independent noise.
    for sign in (1,-1):
        stereo = np.concatenate([local,sign*local],axis=0)
        np.testing.assert_allclose(_edge_fit(stereo,SR,hop,9,0,score=True)[3],radius,rtol=1e-7)


def _rev41_source(sr, seconds=4, root=176, phase=0, level=1, mode="anti"):
    time = np.arange(sr * seconds) * (2 * np.pi / sr)
    source = (.02 * level * (np.sin(root*time) + .6*np.sin(204*time+phase)
                            + .2*np.sin(240*time))).astype("f")
    return (source[None, :] if mode == "mono" else
            np.stack([source, -source if mode == "anti" else source]))


@pytest.mark.parametrize("seconds", [4, 8])
def test_rev41_continuous_mask_frames(seconds):
    from AudioEngine.mixer import _mask_frames
    pcm = _rev41_source(SR, seconds)
    low = np.full((seconds * 20, 3), -120.)
    _mask_frames({}, pcm, SR, pcm.shape[1], [], [], 0, low)
    np.testing.assert_array_equal(low.max(axis=1) > -70, True)


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("mode", ["mono", "same", "anti"])
@pytest.mark.parametrize("level", [.5, 1, 2])
@pytest.mark.parametrize("phase", [0, np.pi/2, np.pi, 3*np.pi/2])
def test_rev41_phase_gain_channels(sr, mode, level, phase):
    from AudioEngine.mixer import _mask_frames
    pcm = _rev41_source(sr, phase=phase, level=level, mode=mode)
    low = np.full((80, 3), -120.)
    _mask_frames({}, pcm, sr, pcm.shape[1], [], [], 0, low)
    np.testing.assert_array_equal(low.max(axis=1) > -70, True)


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("mode", ["mono", "same", "anti"])
@pytest.mark.parametrize("root", [175.9, 176.1])
def test_rev41_root_neighbourhood(sr, mode, root):
    from AudioEngine.mixer import _mask_frames
    pcm = _rev41_source(sr, root=root, mode=mode)
    low = np.full((80, 3), -120.)
    _mask_frames({}, pcm, sr, pcm.shape[1], [], [], 0, low)
    np.testing.assert_array_equal(low.max(axis=1) > -70, True)


@pytest.mark.parametrize("seconds", [4, 8])
def test_rev41_render_uses_continuous_mask_gate(seconds, monkeypatch):
    from AudioEngine import mixer
    pcm = _rev41_source(SR, seconds)
    tracks = [dict(id="kick", role="kick", pcm=pcm),
              dict(id="electric_bass", role="electric_bass", pcm=2*pcm)]
    graph = mixer.render_processing_graph
    gates = []
    def observed(*args, **kwargs):
        gates.extend(action["maskFrames"].copy() for actions in args[6].values()
                     for action in actions if "maskFrames" in action)
        return graph(*args, **kwargs)
    monkeypatch.setattr(mixer, "render_processing_graph", observed)
    first = mix_tracks(tracks, SR, "Fast")
    second = mix_tracks(tracks, SR, "Fast")
    assert len(gates) == 2
    for gate in gates:
        assert gate.shape == (seconds * 20,)
        assert gate.all()
    finding, = first["maskingFindings"]
    assert finding["confidence"] == 1
    assert finding["M_ij"] == pytest.approx(.6014, abs=.0001)
    assert finding["centerHz"] == pytest.approx(168.2, abs=.1)
    assert finding["recommendedCutDB"] == pytest.approx(-2.2, abs=.01)
    assert np.isfinite(first["pcm"]).all()
    np.testing.assert_array_equal(first["pcm"], second["pcm"])


@pytest.mark.parametrize("seconds", [4, 8])
def test_rev42_continuous_mask_frames(seconds):
    from AudioEngine.mixer import _mask_frames
    pcm = _rev41_source(SR, seconds, root=174)
    low = np.full((seconds * 20, 3), -120.)
    _mask_frames({}, pcm, SR, pcm.shape[1], [], [], 0, low)
    np.testing.assert_array_equal(low.max(axis=1) > -70, True)


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("mode", ["mono", "same", "anti"])
@pytest.mark.parametrize("level", [.5, 1, 2])
@pytest.mark.parametrize("phase", [0, np.pi/2, np.pi, 3*np.pi/2])
def test_rev42_phase_gain_channels(sr, mode, level, phase):
    from AudioEngine.mixer import _mask_frames
    pcm = _rev41_source(sr, root=174, phase=phase, level=level, mode=mode)
    low = np.full((80, 3), -120.)
    _mask_frames({}, pcm, sr, pcm.shape[1], [], [], 0, low)
    np.testing.assert_array_equal(low.max(axis=1) > -70, True)


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("mode", ["mono", "same", "anti"])
@pytest.mark.parametrize("root", [173.9, 174.1, 175, 176])
def test_rev42_root_neighbourhood(sr, mode, root):
    from AudioEngine.mixer import _mask_frames
    pcm = _rev41_source(sr, root=root, mode=mode)
    low = np.full((80, 3), -120.)
    _mask_frames({}, pcm, sr, pcm.shape[1], [], [], 0, low)
    np.testing.assert_array_equal(low.max(axis=1) > -70, True)


@pytest.mark.parametrize("seconds", [4, 8])
def test_rev42_render_uses_continuous_mask_gate(seconds, monkeypatch):
    from AudioEngine import mixer
    pcm = _rev41_source(SR, seconds, root=174)
    tracks = [dict(id="kick", role="kick", pcm=pcm),
              dict(id="electric_bass", role="electric_bass", pcm=2*pcm)]
    graph = mixer.render_processing_graph
    gates = []
    def observed(*args, **kwargs):
        gates.extend(action["maskFrames"].copy() for actions in args[6].values()
                     for action in actions if "maskFrames" in action)
        return graph(*args, **kwargs)
    monkeypatch.setattr(mixer, "render_processing_graph", observed)
    first = mix_tracks(tracks, SR, "Fast")
    second = mix_tracks(tracks, SR, "Fast")
    assert len(gates) == 2
    for gate in gates:
        assert gate.shape == (seconds * 20,) and gate.all()
    finding, = first["maskingFindings"]
    assert finding["confidence"] == 1
    assert finding["M_ij"] == pytest.approx(.6014, abs=.0001)
    assert finding["centerHz"] == pytest.approx(168.2, abs=.1)
    assert finding["q"] == pytest.approx(1.8, abs=.000001)
    assert finding["recommendedCutDB"] == pytest.approx(-2.2, abs=.01)
    assert first["pcm"].shape == (2, SR * seconds)
    assert np.isfinite(first["pcm"]).all()
    np.testing.assert_array_equal(first["pcm"], second["pcm"])


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("phase", [0, np.pi/2])
@pytest.mark.parametrize("frequencies", [(181,), (182,), (183,), (204,), (204, 240), (184, 204, 240, 300)])
def test_rev42_absent_root(sr, phase, frequencies):
    from AudioEngine.mixer import _mask_frames
    time = np.arange(sr * 4) * (2 * np.pi / sr)
    source = sum(.02/(i+1)*np.sin(hz*time+phase) for i, hz in enumerate(frequencies))
    low = np.full((80, 3), -120.)
    _mask_frames({}, np.stack([source, -source]).astype("f"), sr, len(source), [], [], 0, low)
    assert not (low.max(axis=1) > -70).any()


@pytest.mark.parametrize("sr", [44100, 48000, 96000])
@pytest.mark.parametrize("level", [.0002, .002, .01])
@pytest.mark.parametrize("tonal", [False, True])
def test_rev42_noise_absent_root(sr, level, tonal):
    from AudioEngine.mixer import _mask_frames, _refine_edge
    pcm = np.random.default_rng(42).normal(0, level, (2, sr*4))
    if tonal:
        time = np.arange(sr*4) * (2*np.pi/sr)
        source = .02*np.sin(204*time) + .01*np.sin(240*time)
        pcm += np.stack([source, -source])
    low = np.full((80, 3), -120.)
    _mask_frames({}, pcm.astype("f"), sr, pcm.shape[1], [], [], 0, low)
    assert np.isfinite(low).all()
    # Broadband noise has real low-band energy. It must not be certified
    # as a resolved root by the three-tone boundary fit.
    hop = sr // 20
    spectrum = np.fft.rfft(pcm.astype("f").reshape(2, 80, hop) * np.hanning(hop).astype("f"), axis=2) / hop
    _, score, _ = _refine_edge(spectrum[:, :, 8:15], sr, hop, 9)
    assert not np.isfinite(score).any()
