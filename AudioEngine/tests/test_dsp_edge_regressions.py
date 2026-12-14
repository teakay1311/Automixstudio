import json
import subprocess
from pathlib import Path

import numpy as np
import pytest
import soundfile as sf
from scipy.signal import lfilter

from AudioEngine.dsp import apply_effect
from AudioEngine.graph import apply_persisted_chain, delay_compensate_branches, pan_and_gain
from AudioEngine.io_engine import decode_float32_pcm, probe_audio


@pytest.mark.parametrize("effect", ["noise_reduction", "dereverb"])
def test_c32_single_frame_spectral_effect_is_finite(effect):
    pcm = np.full((2, 1), 0.1, dtype=np.float32)
    out, _ = apply_effect(effect, pcm, 48000, {effect + ".strength": 40})
    assert out.shape == pcm.shape and np.isfinite(out).all()


def test_c32_empty_wav_is_rejected_at_decode(tmp_path):
    path = tmp_path / "empty.wav"
    sf.write(path, np.zeros((0, 1)), 48000)
    with pytest.raises(ValueError, match="empty"):
        decode_float32_pcm(path)


@pytest.mark.parametrize("reverse", [False, True])
def test_c32_pdc_sums_mono_into_both_stereo_channels(reverse):
    branches = [(np.ones((1, 10), dtype=np.float32), 0), (np.full((2, 10), 2, dtype=np.float32), 0)]
    mixed, latency = delay_compensate_branches(branches[::-1] if reverse else branches)
    np.testing.assert_allclose(mixed, np.full((2, 10), 3))
    assert latency == 0


@pytest.mark.parametrize("effect", ["sidechain", "dynamic_eq", "spectral_masking"])
@pytest.mark.parametrize("key_shape", [(1, 50), (2, 150), (50,)])
def test_c09_sidechain_length_and_dimensionality_are_aligned(effect, key_shape):
    pcm = np.full((2, 100), 0.1, dtype=np.float32)
    out, _ = apply_effect(effect, pcm, 48000, sidechain_pcm=np.ones(key_shape, dtype=np.float32))
    assert out.shape == pcm.shape and np.isfinite(out).all()


@pytest.mark.parametrize("channels", [1, 2])
def test_c11_gain_pan_agrees_with_graph_and_does_not_boost_stereo(channels):
    pcm = np.ones((channels, 100), dtype=np.float32)
    out, _ = apply_effect("gain", pcm, 48000, {"gain.pan": 1.0})
    np.testing.assert_allclose(out, pan_and_gain(pcm, 0, 1.0), atol=1e-6)


@pytest.mark.parametrize("effect", ["delay", "reverb"])
def test_c09_constant_wet_automation_preserves_full_impulse_response(effect):
    pcm = np.zeros((2, 12000), dtype=np.float32)
    pcm[:, 0] = 1
    params = {effect + ".dryWet": 100}
    if effect == "delay":
        params["delay.time"] = 80
    expected, _ = apply_effect(effect, pcm, 48000, params, mode="manual")
    chain = [{"id": "effect", "type": effect, "mode": "manual", "params": params, "paramLocks": [], "latencySamples": 0}]
    lanes = [{"effectId": "effect", "targetParam": effect + ".dryWet", "mode": "manual", "interpolation": "linear", "smoothingMs": 20, "bounds": [0, 100],
              "points": [{"frame": 0, "value": 100}, {"frame": 11999, "value": 100}]}]
    actual, _, _ = apply_persisted_chain(pcm, 48000, chain, lanes)
    assert np.max(np.abs(expected)) > 0
    np.testing.assert_allclose(actual, expected, atol=1e-6)


def test_c32_ffprobe_receives_absolute_path_and_timeout(tmp_path, monkeypatch):
    import AudioEngine.io_engine as io
    monkeypatch.chdir(tmp_path)
    Path("-qa.mp3").write_bytes(b"QA")
    monkeypatch.setattr(io.sf, "info", lambda *a, **kw: (_ for _ in ()).throw(RuntimeError("force probe")))
    captured = {}

    def run(argv, **kwargs):
        captured.update(argv=argv, kwargs=kwargs)
        return subprocess.CompletedProcess(argv, 0, stdout=json.dumps({"streams": [{"codec_name": "mp3", "sample_rate": "48000", "channels": 2, "duration": "1"}]}))

    monkeypatch.setattr(io.subprocess, "run", run)
    probe_audio("-qa.mp3")
    assert Path(captured["argv"][-1]).is_absolute()
    assert captured["kwargs"]["timeout"] > 0


def test_c32_lossy_intermediate_is_removed_if_wav_write_fails(tmp_path, monkeypatch):
    import AudioEngine.exporter as exporter
    monkeypatch.setattr(exporter.shutil, "which", lambda _: "/usr/bin/false")

    def fail(path, *a, **kw):
        Path(path).write_bytes(b"partial QA file")
        raise OSError("QA write failed")

    monkeypatch.setattr(exporter.sf, "write", fail)
    with pytest.raises(OSError, match="QA write failed"):
        exporter.export_audio(np.full((2, 100), 0.1, dtype=np.float32), 48000, str(tmp_path / "out.mp3"), fmt="MP3")
    assert not any(file.name.endswith(".src.wav") for file in tmp_path.iterdir())


def test_c32_export_never_publishes_above_qc_true_peak_limit(tmp_path, monkeypatch):
    import AudioEngine.exporter as exporter
    monkeypatch.setattr(exporter, "measure_true_peak_dbtp", lambda *a: -0.8)
    path = tmp_path / "out.wav"
    with pytest.raises(RuntimeError, match="True Peak"):
        exporter.export_audio(np.full((2, 100), 0.1, dtype=np.float32), 48000, str(path), fmt="WAV", tp_max_db=-1.0)
    assert not path.exists()


@pytest.mark.parametrize("milliseconds", [1, 7, 100])
def test_e31_delay_matches_reference_feedback_filter(milliseconds):
    sr = 8000
    pcm = np.random.default_rng(3).normal(0, 0.1, size=(2, 8000)).astype(np.float32)
    actual, _ = apply_effect("delay", pcm, sr, {"delay.time": milliseconds, "delay.feedback": 50, "delay.dryWet": 100})
    delay = int(round(milliseconds * 0.001 * sr))
    numerator, denominator = np.zeros(delay + 1), np.zeros(delay + 1)
    numerator[-1], denominator[0], denominator[-1] = 1, 1, -0.5
    expected = lfilter(numerator, denominator, pcm.astype(np.float64), axis=1).astype(np.float32)
    np.testing.assert_allclose(actual, expected, atol=1e-6)
