"""Worker-level checks for Quick Preview timeline windows on disposable WAVs."""
import numpy as np
import pytest
import soundfile as sf

from AudioEngine.canonical_json import canonical_sha256
from AudioEngine.io_engine import sha256_file
from AudioEngine.tests.test_snapshot_graph import SR, gain_node, source_snapshot
from AudioEngine.worker_main import handle_request


def _render(tmp_path, *, offset=0, length=48000, start=24000, end=36000, automated=False):
    snap, sources, _, _ = source_snapshot(tmp_path)
    track = snap["tracks"][0]
    track["offsetFrames"] = offset
    t = np.arange(length) / SR
    tone = np.column_stack([0.1 * np.sin(2 * np.pi * hz * t) for hz in (431, 697)])
    sf.write(sources["asset"], tone, SR, subtype="FLOAT")
    digest = sha256_file(sources["asset"])
    snap["assets"][0].update(frames=length, sha256=digest)
    if automated:
        snap["effects"] = [gain_node("gain", "track", 0)]
        track["effectIds"] = ["gain"]
        snap["automation"] = [{
            "id": "lane", "effectId": "gain", "targetParam": "gain.db",
            "interpolation": "linear", "bounds": [-24, 24], "smoothingMs": 20, "mode": "manual",
            "points": [{"frame": 0, "value": -12}, {"frame": length - 1, "value": 0}],
        }]
    snap.pop("snapshotHash", None)
    snap["snapshotHash"] = canonical_sha256(snap)
    request = {"op": "processing.render", "snapshot": snap, "sources": sources, "forceFast": True}

    def render(folder, **kwargs):
        response = handle_request({**request, "directory": str(tmp_path / folder), **kwargs})
        assert response["ok"] and response["snapshotHash"] == snap["snapshotHash"]
        output = response["outputs"][0]
        audio, rate = sf.read(output["path"], dtype="float32", always_2d=True)
        assert rate == SR and output["frames"] == len(audio)
        return audio

    full = render("full")
    region = {"startFrame": start}
    if end is not None:
        region["endFrame"] = end
    preview = render("preview", previewRegion=region)
    assert sha256_file(sources["asset"]) == digest
    assert canonical_sha256({k: v for k, v in snap.items() if k != "snapshotHash"}) == snap["snapshotHash"]
    return full, preview


@pytest.mark.parametrize("offset,length", [
    (0, 12000),       # entire track has ended
    (4800, 48000),    # track already started
    (-4800, 48000),   # source begins before project frame zero
    (28000, 48000),   # enters inside the selection
    (36000, 12000),   # starts at the exclusive end
    (0, 30000),       # ends inside the selection
])
def test_preview_is_exact_project_window(tmp_path, offset, length):
    full, preview = _render(tmp_path, offset=offset, length=length)
    assert len(full) == offset + length
    expected = np.zeros((12000, 2), dtype=np.float32)
    excerpt = full[24000:36000]
    expected[:len(excerpt)] = excerpt
    np.testing.assert_allclose(preview, expected, rtol=0, atol=1e-7)


def test_preview_preserves_project_automation_time(tmp_path):
    full, preview = _render(tmp_path, length=SR * 3, start=120000, end=132000, automated=True)
    np.testing.assert_allclose(preview, full[120000:132000], rtol=0, atol=1e-6)


def test_default_preview_does_not_extend_short_project(tmp_path):
    full, preview = _render(tmp_path, offset=4800, length=12000, start=0, end=None)
    np.testing.assert_array_equal(preview, full)


@pytest.mark.parametrize("case", [
    "delay", "phase", "timing", "chain", "master", "contract", "auto", "off", "denied",
])
def test_preview_context_matches_project_render(tmp_path, case):
    """Replay history and lookahead before trimming; compare with the actual full graph."""
    snap, sources, _, _ = source_snapshot(tmp_path)
    n = SR * 14
    start, end = 3 * SR, 13 * SR
    tone_t = np.arange(SR // 4) / SR
    pulse = (0.1 * np.sin(2 * np.pi * 440 * tone_t) * np.hanning(len(tone_t)))[:, None]
    signal = np.zeros((n, 2), dtype=np.float32)
    for second in {"delay": [0.1], "phase": [13], "timing": [4]}.get(case, [0.1, 4, 13]):
        i = round(second * SR)
        signal[i:i+len(pulse)] = pulse
    sf.write(sources["asset"], signal, SR, subtype="FLOAT")
    digest = sha256_file(sources["asset"])
    snap["assets"][0].update(frames=n, sha256=digest)

    def add(target, kind, params):
        node = {**gain_node(kind, target["id"], 0), "type": kind, "params": params,
                "mode": "off" if case == "off" else "manual", "paramLocks": []}
        snap["effects"].append(node)
        target["effectIds"].append(kind)

    track, bus = snap["tracks"][0], snap["buses"][0]
    if case in ("timing", "chain", "contract", "denied"):
        add(track, "timing", {"timing.stretch": 90 if case == "contract" else 110})
        snap["intent"]["permissions"] = [{
            "kind": "timing", "trackId": track["id"], "allowed": case != "denied",
            "sourceHash": digest, "region": {"startFrame": 0, "endFrame": SR},
        }]
    if case in ("delay", "chain", "off", "master", "auto"):
        add(track, "delay", {"delay.time": 1500, "delay.sync": False,
                             "delay.feedback": 50, "delay.dryWet": 50})
    if case in ("phase", "chain", "off", "master", "auto"):
        add(bus, "offset_phase", {"offset_phase.offsetFrames": -24000})
    if case == "chain":
        track["offsetFrames"] = 4800
        add(bus, "gain", {"gain.db": 0})
        snap["automation"] = [{
            "id": "lane", "effectId": "gain", "targetParam": "gain.db",
            "interpolation": "linear", "bounds": [-24, 24], "smoothingMs": 20, "mode": "manual",
            "points": [{"frame": 0, "value": -12}, {"frame": n - 1, "value": 0}],
        }]
    if case == "contract":
        start, end = 12 * SR, 15 * SR
    if case == "master":
        snap["intent"]["task"] = "mix_master"
    if case == "auto":
        start, end = 0, n
    snap.pop("snapshotHash", None)
    snap["snapshotHash"] = canonical_sha256(snap)

    def process(label, **kwargs):
        response = handle_request({"op": "processing.render", "snapshot": snap, "sources": sources,
                                   "directory": str(tmp_path / label), "forceFast": True, **kwargs})
        assert response["ok"] and response["snapshotHash"] == snap["snapshotHash"]
        return {o["type"]: sf.read(o["path"], dtype="float32", always_2d=True)[0]
                for o in response["outputs"]}

    full = process("full")
    region = {"startFrame": start} if case == "auto" else {"startFrame": start, "endFrame": end}
    preview = process("preview", previewRegion=region)
    assert set(preview) == set(full) == ({"mix", "master"} if case == "master" else {"mix"})
    for key, output in preview.items():
        assert output.shape == (end - start, 2) and np.isfinite(output).all()
        expected = np.zeros_like(output)
        excerpt = full[key][start:end]
        expected[:len(excerpt)] = excerpt
        assert np.max(np.abs(expected)) > 1e-4
        np.testing.assert_allclose(output, expected, rtol=0, atol=1e-5)
        assert abs(int(np.argmax(np.abs(output[:, 0]))) - int(np.argmax(np.abs(expected[:, 0])))) <= 1
    assert sha256_file(sources["asset"]) == digest
    assert canonical_sha256({k: v for k, v in snap.items() if k != "snapshotHash"}) == snap["snapshotHash"]



@pytest.mark.parametrize("task,case", [
    ("mix_only", "hall"), ("mix_only", "bypass"), ("mix_master", "hall"),
    ("master_only", "level"), ("mix_master", "level"),
])
def test_preview_recreates_master_gain_and_reverb_history(tmp_path, task, case):
    snapshot, sources, _, _ = source_snapshot(tmp_path)
    track = snapshot["tracks"][0]
    snapshot["intent"]["task"] = task
    n = 14 * SR
    samples = np.zeros(n, dtype="float32")
    if case == "level":
        t = np.arange(n) / SR
        samples[:] = np.sin(2 * np.pi * 440 * t) * np.where(t < 2, 0.4, 0.02)
    else:
        t = np.arange(SR // 5) / SR
        begin = 7 * SR // 10
        samples[begin:begin + len(t)] = 0.45 * np.hanning(len(t)) * np.sin(2 * np.pi * 398 * t)
        track["effectIds"] = ["hall"]
        snapshot["effects"] = [{
            **gain_node("hall", "track", 0), "type": "reverb", "paramLocks": [],
            "mode": "off" if case == "bypass" else "manual",
            "params": {"reverb.type": "hall", "reverb.dryWet": 90,
                       "reverb.decay": 8.0, "reverb.preDelay": 20},
        }]
    sf.write(sources["asset"], np.column_stack((samples, samples)), SR, subtype="FLOAT")
    digest = sha256_file(sources["asset"])
    snapshot["assets"][0].update(frames=n, sha256=digest)
    snapshot.pop("snapshotHash", None)
    snapshot["snapshotHash"] = canonical_sha256(snapshot)
    msg = {"op": "processing.render", "snapshot": snapshot, "sources": sources,
           "forceFast": True, "includePreviewBaseline": True}
    full = handle_request({**msg, "directory": str(tmp_path / "full")})
    preview = handle_request({**msg, "directory": str(tmp_path / "preview"),
                              "previewRegion": {"startFrame": 3 * SR, "endFrame": 13 * SR}})
    assert full["ok"] and preview["ok"] and "previewBaseline" not in full
    assert not (tmp_path / "full" / "baseline.wav").exists()
    assert [m["type"] for m in full["outputs"]] == [m["type"] for m in preview["outputs"]]
    for whole, part in zip(full["outputs"], preview["outputs"]):
        expected = sf.read(whole["path"], dtype="float32")[0][3 * SR:13 * SR]
        observed = sf.read(part["path"], dtype="float32")[0]
        assert observed.shape == (10 * SR, 2) and np.isfinite(observed).all()
        if case != "bypass":
            assert np.max(np.abs(expected)) > 1e-5
        np.testing.assert_allclose(observed, expected, atol=1e-5, rtol=0)
    assert sha256_file(sources["asset"]) == digest


@pytest.mark.parametrize("project_type,first_muted,context", [
    ("full_song", False, False), ("beat_vocal", True, False),
    ("multitrack", False, False), ("multitrack", True, True),
])
def test_paired_preview_uses_original_or_dry_project_mix(tmp_path, project_type, first_muted, context):
    snapshot, sources, raw, checksum = source_snapshot(tmp_path)
    snapshot["project"]["type"] = project_type
    snapshot["intent"]["task"] = "mix_master" if context else "mix_only"
    first = snapshot["tracks"][0]
    first.update(offsetFrames=-120, gainDb=-6.0, renderMute=first_muted)
    if project_type == "multitrack":
        # Second source alone remains audible after the first one ends.
        other = np.zeros(44100, dtype="float32")
        other[22050] = 0.2
        path = tmp_path / "mono.wav"
        sf.write(path, other, 44100, subtype="FLOAT")
        sources["second"] = str(path)
        snapshot["assets"].append({**snapshot["assets"][0], "id": "second",
                                   "rate": 44100, "frames": 44100, "channels": 1,
                                   "sha256": sha256_file(path)})
        snapshot["tracks"].append({**first, "id": "other", "assetId": "second",
                                    "renderMute": False, "gainDb": -3.0, "offsetFrames": 4800})
    snapshot.pop("snapshotHash", None)
    snapshot["snapshotHash"] = canonical_sha256(snapshot)
    msg = {"op": "processing.render", "snapshot": snapshot, "sources": sources, "forceFast": True,
           "previewRegion": {"startFrame": 2400, "endFrame": 36000}}
    paired = handle_request({**msg, "includePreviewBaseline": True, "directory": str(tmp_path / "pair")})
    assert paired["ok"]
    a = paired["previewBaseline"]
    assert a["frames"] == paired["outputs"][-1]["frames"] == 33600
    assert a["rate"] == SR and a["channels"] == 2 and sha256_file(a["path"]) == a["sha256"]
    assert all(m["path"] != a["path"] for m in paired["outputs"])
    baseline = sf.read(a["path"], dtype="float32")[0]
    if project_type == "full_song":
        np.testing.assert_array_equal(baseline[:2280], raw[2520:])
    elif project_type == "beat_vocal":
        assert not np.any(baseline)
    else:
        assert np.argmax(np.abs(baseline[:, 0])) == 24000 + 4800 - 2400
        assert np.any(baseline[:2280]) != first_muted
    assert sha256_file(sources["asset"]) == checksum


@pytest.mark.parametrize("task", ["mix_only", "mix_master"])
def test_paired_preview_keeps_long_gain_history(tmp_path, task):
    """Check A and B independently: both can lose the same state on a short pre-roll."""
    from scipy.signal import lfilter

    snap, sources, _, _ = source_snapshot(tmp_path)
    snap["project"]["type"] = "multitrack"
    snap["intent"]["task"] = task
    n = 14 * SR
    start, end = 3 * SR, 13 * SR
    pcm = np.column_stack([0.1 * np.sin(2 * np.pi * hz * np.arange(n) / SR)
                           for hz in (440, 800)]).astype(np.float32)
    sf.write(sources["asset"], pcm, SR, subtype="FLOAT")
    digest = sha256_file(sources["asset"])
    snap["assets"][0].update(frames=n, sha256=digest)
    snap["tracks"][0].update(effectIds=["gain"], automationIds=["lane"])
    snap["effects"] = [{**gain_node("gain", "track", 0), "paramLocks": []}]
    snap["automation"] = [{
        "id": "lane", "effectId": "gain", "targetParam": "gain.db",
        "interpolation": "linear", "bounds": [-24, 24], "smoothingMs": 2000, "mode": "manual",
        "points": [{"frame": 0, "value": -18, "locked": False},
                   {"frame": SR, "value": 0, "locked": False}],
    }]
    snap.pop("snapshotHash", None)
    snap["snapshotHash"] = canonical_sha256(snap)
    msg = {"op": "processing.render", "snapshot": snap, "sources": sources,
           "forceFast": True, "includePreviewBaseline": True}
    full = handle_request({**msg, "directory": str(tmp_path / "full")})
    preview = handle_request({**msg, "directory": str(tmp_path / "preview"),
                              "previewRegion": {"startFrame": start, "endFrame": end}})
    assert full["ok"] and preview["ok"] and "previewBaseline" not in full

    def check(meta, expected):
        audio, rate = sf.read(meta["path"], dtype="float32", always_2d=True)
        assert rate == SR and meta["frames"] == end - start
        assert audio.shape == (end - start, 2) and np.isfinite(audio).all()
        np.testing.assert_allclose(audio, expected, atol=1e-5, rtol=0)

    # Dry reference from project zero, not the possibly misaligned preview mix.
    pole = np.exp(-1 / (2 * SR))
    db = np.interp(np.arange(n), [0, SR], [-18, 0])
    envelope, _ = lfilter([1 - pole], [1, -pole], db, zi=[-18 * pole])
    check(preview["previewBaseline"], pcm[start:end] * 10 ** (envelope[start:end, None] / 20))
    whole = {item["type"]: item for item in full["outputs"]}
    assert set(whole) == ({"mix", "master"} if task == "mix_master" else {"mix"})
    assert [item["type"] for item in preview["outputs"]] == list(whole)
    for item in preview["outputs"]:
        check(item, sf.read(whole[item["type"]]["path"], dtype="float32")[0][start:end])
    assert sha256_file(sources["asset"]) == digest


@pytest.mark.parametrize("method", ["hold", "linear", "smooth"])
@pytest.mark.parametrize("target,ms", [("gain.db", 2000), ("gain.pan", 200)])
def test_preview_gain_history_across_control_blocks(method, target, ms):
    from AudioEngine.graph import automation_envelope

    origin = 10 * SR + 7
    lane = {"targetParam": target, "bounds": [-1, 1], "interpolation": method,
            "smoothingMs": ms, "points": [{"frame": 0, "value": 1},
                                         {"frame": origin - 150, "value": -1},
                                         {"frame": origin + 700, "value": 0}]}
    expected = automation_envelope(lane, origin + 1024, SR)[origin:]
    actual = automation_envelope({**lane, "_previewOrigin": origin}, 1024, SR)
    np.testing.assert_allclose(actual, expected, atol=1e-7, rtol=0)


@pytest.mark.parametrize("peak_start,gain,processed", [
    (0.0, 0, False), (1.2, 0, False), (2.5, 0, True), (0.0, -12, False),
])
def test_preview_headroom_uses_entire_project(tmp_path, peak_start, gain, processed):
    """Check both pre-ceiling paths, not just agreement between A and B."""
    snap, sources, _, _ = source_snapshot(tmp_path)
    snap["project"]["type"] = "multitrack"
    first = snap["tracks"][0]
    first.update(offsetFrames=4800, gainDb=gain)
    snap["tracks"].append({**first, "id": "other", "assetId": "second", "offsetFrames": -7200})
    snap["assets"].append({**snap["assets"][0], "id": "second"})
    for i, (rate, channels) in enumerate(((44100, 1), (96000, 2))):
        asset = snap["assets"][i]
        path = tmp_path / (asset["id"] + ".wav")
        t = np.arange(3 * rate) / rate
        level = np.where((t >= peak_start) & (t < peak_start + 0.45), 0.78, 0.075)
        pcm = np.column_stack([np.sin(t * 2 * np.pi * (330 + i * 208 + c * 40)) * level
                               for c in range(channels)])
        sf.write(path, pcm, rate, subtype="FLOAT")
        sources[asset["id"]] = str(path)
        asset.update(frames=len(t), rate=rate, channels=channels, sha256=sha256_file(path))

    def render(label, **kwargs):
        snap.pop("snapshotHash", None)
        snap["snapshotHash"] = canonical_sha256(snap)
        response = handle_request({"op": "processing.render", "snapshot": snap, "sources": sources,
                                   "directory": str(tmp_path / label), "forceFast": True, **kwargs})
        assert response["ok"] and response["snapshotHash"] == snap["snapshotHash"]
        return response, sf.read(response["outputs"][0]["path"], dtype="float32")[0]

    full, dry = render("dry")
    assert "previewBaseline" not in full
    if gain == 0:
        assert np.max(np.abs(dry)) == pytest.approx(0.89, abs=1e-6)
    else:
        assert np.max(np.abs(dry)) < 0.5
    expected = dry
    if processed:
        snap["effects"] = [{**gain_node("echo", "master", 0), "type": "delay", "paramLocks": [],
                            "params": {"delay.time": 250, "delay.feedback": 40,
                                       "delay.sync": False, "delay.dryWet": 40}}]
        snap["buses"][0]["effectIds"] = ["echo"]
        full, expected = render("processed")
        assert not np.array_equal(expected, dry)
    region = {"startFrame": SR, "endFrame": 2 * SR}
    preview, b = render("preview", previewRegion=region, includePreviewBaseline=True)
    a = sf.read(preview["previewBaseline"]["path"], dtype="float32")[0]
    np.testing.assert_array_equal(a, dry[SR:2*SR])
    np.testing.assert_array_equal(b, expected[SR:2*SR])
    assert preview["mix"] == full["mix"]
    for asset in snap["assets"]:
        assert sha256_file(sources[asset["id"]]) == asset["sha256"]
