"""Publication must preserve files created before or during an encode."""
from pathlib import Path

import numpy as np
import pytest

from AudioEngine import exporter


@pytest.mark.parametrize("collision_time", ["before", "during"])
def test_export_never_replaces_an_unreviewed_destination(tmp_path, monkeypatch, collision_time):
    target = tmp_path / "keep.wav"
    sentinel = b"user file that must survive"
    if collision_time == "before":
        target.write_bytes(sentinel)
    else:
        fsync = exporter._fsync_file
        def create_collision(path):
            fsync(path)
            target.write_bytes(sentinel)
        monkeypatch.setattr(exporter, "_fsync_file", create_collision)
    pcm = (0.1 * np.sin(2 * np.pi * 440 * np.arange(2400) / 48000)).astype("float32")[None, :]
    with pytest.raises(FileExistsError):
        exporter.export_audio(pcm, 48000, str(target))
    assert target.read_bytes() == sentinel
    assert not list(tmp_path.glob(".automix-export-*"))


@pytest.mark.parametrize("shape", [(0,), (2, 0), (0, 40), (1, 2, 3)])
def test_invalid_pcm_leaves_no_temporary_files(tmp_path, shape):
    for _ in range(2):
        with pytest.raises(ValueError):
            exporter.export_audio(np.zeros(shape), 48000, str(tmp_path / "empty.wav"))
        assert not list(tmp_path.iterdir())


@pytest.mark.parametrize("invalid", [np.nan, np.inf, -np.inf])
def test_nonfinite_pcm_rejected_before_encode(tmp_path, invalid):
    with pytest.raises(ValueError):
        exporter.export_audio(np.array([0, invalid]), 48000, str(tmp_path / "bad.wav"))
    assert not list(tmp_path.iterdir())


@pytest.mark.parametrize("frames,silent", [(48000, True), (4800, False), (19152, False), (19200, False), (48000, False)])
def test_export_integrated_loudness_matches_decoded_qc(tmp_path, frames, silent):
    from AudioEngine.worker_main import handle_request
    src, dest = tmp_path / "src.wav", tmp_path / "out.wav"
    pcm = np.sin(np.arange(frames) * .08) * (0 if silent else .1)
    exporter.sf.write(src, pcm, 48000, subtype="FLOAT")
    result = handle_request(dict(op="export.run", inputPath=str(src), destPath=str(dest), bitDepth=32))["export"]
    qc = handle_request(dict(op="qc.run", path=str(dest)))["qc"]
    if silent or frames < 19200:
        assert qc["integratedLUFS"] is None
        assert result["postEncodeLUFS"] is None
    else:
        assert result["postEncodeLUFS"] == pytest.approx(qc["integratedLUFS"], abs=.01)
    assert np.isfinite(result["postEncodeTPDBTP"])
