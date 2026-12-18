"""Monitor-only A/B measurements: real PCM, no project analysis or file writes."""
import hashlib

import numpy as np
import pytest
import soundfile as sf

from AudioEngine.analyzer import measure_loudness_bs1770
from AudioEngine.worker_main import handle_request


def descriptor(path, amplitude, channels=2, seconds=1, rate=48000):
    t = np.arange(round(rate * seconds)) / rate
    signal = amplitude * np.sin(2 * np.pi * 440 * t)
    sf.write(path, np.tile(signal[:, None], (1, channels)), rate, subtype="FLOAT")
    return dict(path=str(path), sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                frames=len(t), rate=rate, channels=channels)


def measure(sources):
    return handle_request(dict(op="playback.measurePair", sources=sources))


@pytest.mark.parametrize("channels,rate", [(1, 44100), (2, 48000), (2, 96000)])
@pytest.mark.parametrize("a,b", [(0.2, 0.1), (0.1, 0.2), (0.1, 0.1)])
def test_matches_real_pair_and_preserves_bytes(tmp_path, channels, rate, a, b):
    sources = [descriptor(tmp_path / "A.wav", a, channels, rate=rate),
               descriptor(tmp_path / "B.wav", b, channels, rate=rate)]
    before = {p.name: p.read_bytes() for p in tmp_path.iterdir()}
    result = measure(sources)
    assert result["status"] == "ready" and result["method"] == "bs1770_pair_v1"
    assert result["gainA"] == pytest.approx(min(0, 20 * np.log10(b / a)), abs=0.001)
    assert result["gainB"] == pytest.approx(min(0, 20 * np.log10(a / b)), abs=0.001)
    levels = []
    for source, side in zip(sources, "AB"):
        pcm, sr = sf.read(source["path"], dtype="float32", always_2d=True)
        levels.append(measure_loudness_bs1770(pcm.T * 10 ** (result["gain" + side] / 20), sr)["integratedLUFS"])
    assert abs(levels[0] - levels[1]) <= 0.1
    assert {p.name: p.read_bytes() for p in tmp_path.iterdir()} == before
    print("PAIR", channels, rate, result, "postGainLU", abs(levels[0] - levels[1]))


@pytest.mark.parametrize("a,b,seconds,reason", [(0, 0.1, 1, "unmeasured"),
    (1e-7, 0.1, 1, "unmeasured"), (0.1, 0.2, 0.2, "unmeasured"), (0.001, 0.1, 1, "range")])
def test_unavailable_never_reports_matched(tmp_path, a, b, seconds, reason):
    result = measure([descriptor(tmp_path / "A.wav", a, seconds=seconds),
                      descriptor(tmp_path / "B.wav", b, seconds=seconds)])
    assert result == dict(ok=True, status="unavailable", reason=reason)


def test_identity_format_and_nonfinite_are_rejected(tmp_path):
    a = descriptor(tmp_path / "A.wav", 0.1)
    b = descriptor(tmp_path / "B.wav", 0.2, channels=1)
    assert measure([a, b])["reason"] == "format"
    b = descriptor(tmp_path / "B.wav", 0.2)
    with pytest.raises(ValueError, match="pairChanged"):
        measure([a, {**b, "sha256": "0" * 64}])
    sf.write(b["path"], np.full((48000, 2), np.nan), 48000, subtype="FLOAT")
    b["sha256"] = hashlib.sha256((tmp_path / "B.wav").read_bytes()).hexdigest()
    with pytest.raises(ValueError, match="non-finite"):
        measure([a, b])
    for invalid in ([], [a], [a, b, a], [None, a]):
        with pytest.raises(ValueError, match="invalidPair"):
            measure(invalid)


def verify(sources, budget=10):
    return handle_request(dict(op="playback.verifyPair", sources=sources, timeoutSeconds=budget))


def test_verification_hashes_only_and_never_adopts_changed_content(tmp_path, monkeypatch):
    import AudioEngine.worker_main as worker
    sources = [descriptor(tmp_path / "A.wav", 0.1), descriptor(tmp_path / "B.wav", 0.2)]
    before = {p.name: p.read_bytes() for p in tmp_path.iterdir()}
    def forbidden(*args, **kwargs):
        raise AssertionError("verification must not decode or measure")
    monkeypatch.setattr(worker, "decode_float32_pcm", forbidden)
    monkeypatch.setattr(worker, "measure_loudness_bs1770", forbidden)
    assert verify(sources) == dict(ok=True, status="verified", hashes=[s["sha256"] for s in sources])
    assert {p.name: p.read_bytes() for p in tmp_path.iterdir()} == before
    path = tmp_path / "B.wav"
    data = bytearray(path.read_bytes()); data[-8] ^= 1; path.write_bytes(data)
    assert verify(sources) == dict(ok=True, status="unavailable", reason="changed")
    assert sources[1]["sha256"] == hashlib.sha256(before["B.wav"]).hexdigest()


def test_verification_detects_mutation_between_reads(tmp_path, monkeypatch):
    import AudioEngine.worker_main as worker
    sources = [descriptor(tmp_path / "A.wav", 0.1), descriptor(tmp_path / "B.wav", 0.2)]
    original = worker.os.fstat
    calls = 0
    def mutate(fd):
        nonlocal calls
        calls += 1
        if calls == 2:
            path = tmp_path / "A.wav"
            with path.open("ab") as stream:
                stream.write(b"changed")
        return original(fd)
    monkeypatch.setattr(worker.os, "fstat", mutate)
    assert verify(sources) == dict(ok=True, status="unavailable", reason="changed")


def test_verification_deadline_includes_each_chunk(tmp_path, monkeypatch):
    import AudioEngine.worker_main as worker
    sources = [descriptor(tmp_path / "A.wav", 0.1), descriptor(tmp_path / "B.wav", 0.2)]
    times = iter([0.0, 0.1, 10.0])
    monkeypatch.setattr(worker.time, "monotonic", lambda: next(times))
    with pytest.raises(TimeoutError, match="verificationTimeout"):
        verify(sources)


@pytest.mark.parametrize("budget", [0, -1, 11, True, None, float("nan")])
def test_verification_rejects_invalid_budget(tmp_path, budget):
    sources = [descriptor(tmp_path / "A.wav", 0.1), descriptor(tmp_path / "B.wav", 0.2)]
    with pytest.raises(ValueError, match="invalidPair"):
        verify(sources, budget)


def test_verification_rejects_invalid_sources_and_launch_token(tmp_path, monkeypatch):
    source = descriptor(tmp_path / "A.wav", 0.1)
    for sources in ([], [source], [source, None], [source, {**source, "path": "relative.wav"}],
                    [source, {**source, "sha256": "g" * 64}]):
        with pytest.raises(ValueError, match="invalidPair"):
            verify(sources)
    monkeypatch.setenv("AUDIOSTUDIO_LAUNCH_TOKEN", "qa-secret")
    assert verify([source, source])["error"] == "LAUNCH_TOKEN_MISMATCH"
