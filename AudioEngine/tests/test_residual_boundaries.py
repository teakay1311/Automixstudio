"""Domain failures at the existing mixer, graph and pinned-backend boundaries."""
import hashlib
import json

import numpy as np
import pytest

from AudioEngine import pitch_time
from AudioEngine.graph import render_processing_graph
from AudioEngine.mixer import mix_tracks


def test_empty_mixer_uses_domain_error():
    with pytest.raises(ValueError, match=r"^mix\.noAudioInRegion$"):
        mix_tracks([], 48000)


@pytest.mark.parametrize("source", [{}, [], 1, True, "", "missing"])
def test_graph_source_invalid_type_uses_domain_error(source):
    tracks = [{"id": "track", "pcm": np.zeros((2, 32), np.float32),
               "groupBusId": "master", "effectIds": ["fx"]}]
    buses = [{"id": "master", "type": "master", "parentBusId": None, "effectIds": []}]
    effects = [{"id": "fx", "type": "offset_phase", "mode": "manual",
                "params": {"offset_phase.source": source}}]
    with pytest.raises(ValueError, match=r"^effect\.sourceUnavailable$"):
        render_processing_graph(tracks, 48000, buses, effects, [], [])


@pytest.mark.parametrize("source,mode", [(None,"manual"),("key","manual"),({},"off")])
def test_graph_valid_and_bypassed_sources_preserve_pcm(source, mode):
    pcm = np.arange(32,dtype=np.float32)[None,:].repeat(2,axis=0)/100
    tracks = [{"id":"track","pcm":pcm,"groupBusId":"master","effectIds":["fx"]},
              {"id":"key","pcm":np.zeros_like(pcm),"groupBusId":"master","effectIds":[]}]
    buses = [{"id":"master","type":"master","parentBusId":None,"effectIds":[]}]
    effects = [{"id":"fx","type":"offset_phase","mode":mode,
                "params":{"offset_phase.source":source,"offset_phase.offsetFrames":0,"offset_phase.autoAlign":False}}]
    actual,_,_ = render_processing_graph(tracks,48000,buses,effects,[],[])
    tracks[0]["effectIds"] = []
    expected,_,_ = render_processing_graph(tracks,48000,buses,[],[],[])
    np.testing.assert_array_equal(actual,expected)


def backend_fixture(tmp_path, monkeypatch):
    monkeypatch.setattr(pitch_time, "ROOT", tmp_path / "repo")
    root = pitch_time.ROOT / "NativeWorkers/build_pitch_time/bin"
    root.mkdir(parents=True)
    manifest = {"id": "fixture", "version": pitch_time.VERSION, "dspRevision": 4}
    for filename, key in [("rubberband", "binarySHA256"), ("libsndfile.1.dylib", "librarySHA256")]:
        data = filename.encode()
        (root / filename).write_bytes(data)
        manifest[key] = hashlib.sha256(data).hexdigest()
    (root / "backend.json").write_text(json.dumps(manifest))
    return root, manifest


@pytest.mark.parametrize("damage", ["library", "binary", "json", "type", "id", "hash", "revision"])
def test_backend_stamp_failures_are_domain_errors(tmp_path, monkeypatch, damage):
    root, info = backend_fixture(tmp_path, monkeypatch)
    if damage in ("library", "binary"):
        (root / ("libsndfile.1.dylib" if damage == "library" else "rubberband")).unlink()
    elif damage == "json":
        (root / "backend.json").write_text("{")
    else:
        if damage == "type": info = []
        elif damage == "id": del info["id"]
        elif damage == "hash": info["librarySHA256"] = "0" * 64
        elif damage == "revision": info["dspRevision"] = 3
        (root / "backend.json").write_text(json.dumps(info))
    with pytest.raises(ValueError, match=r"^processing\.pitchBackendMismatch$"):
        pitch_time.backend_stamp()


def test_backend_valid_stamp_and_unavailable(tmp_path, monkeypatch):
    root, info = backend_fixture(tmp_path, monkeypatch)
    assert pitch_time.backend_stamp() == info
    (root / "backend.json").unlink()
    with pytest.raises(ValueError, match=r"^processing\.pitchBackendUnavailable$"):
        pitch_time.backend_stamp()
