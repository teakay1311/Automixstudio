"""Audio Exporter: WAV/FLAC/MP3/AAC, TPDF Dither, Atomic Fsync Rename & Post-Encode TP Verify (`EXP-01..03`)."""

from __future__ import annotations

from contextlib import contextmanager
import hashlib
import ctypes
import os
import shutil
import subprocess
import tempfile
import sys
from typing import Any

import numpy as np
import soundfile as sf
from scipy import signal

from .analyzer import measure_loudness_bs1770, measure_true_peak_dbtp
from .io_engine import decode_float32_pcm


SUPPORTED_FORMATS = {"WAV", "FLAC", "MP3", "AAC"}
SUPPORTED_SAMPLE_RATES = {44100, 48000, 96000}


def apply_tpdf_dither(pcm: np.ndarray, bits: int, seed: int = 2026) -> np.ndarray:
    """Apply triangular-PDF dither at 1 LSB for 16-bit or 24-bit integer output."""
    if bits not in (16, 24):
        return pcm
    rng = np.random.default_rng(seed)
    lsb = 1.0 / float(1 << (bits - 1))
    noise = (rng.uniform(-0.5, 0.5, size=pcm.shape) + rng.uniform(-0.5, 0.5, size=pcm.shape)) * lsb
    return np.clip(pcm.astype(np.float64) + noise, -1.0, 1.0 - lsb).astype(np.float32)


def _fsync_file(path: str) -> None:
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def _protect_sources(dest_path: str, source_paths: list[str]) -> None:
    resolved = os.path.normcase(os.path.realpath(dest_path))
    for source in source_paths:
        if resolved == os.path.normcase(os.path.realpath(source)):
            raise ValueError("Refusing to overwrite source asset (T11-02)")
        if os.path.exists(dest_path) and os.path.exists(source) and os.path.samefile(dest_path, source):
            raise ValueError("Refusing to overwrite source asset (T11-02)")


def _publish_exclusive(source: str, destination: str) -> None:
    if sys.platform == "darwin":
        rename = ctypes.CDLL(None, use_errno=True).renamex_np
        rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
        rename.restype = ctypes.c_int
        if rename(os.fsencode(source), os.fsencode(destination), 0x00000004) != 0:  # macOS SDK RENAME_EXCL
            error = ctypes.get_errno()
            raise OSError(error, os.strerror(error), destination)
    else:
        os.link(source, destination)
        os.unlink(source)


@contextmanager
def _temporary_output(parent: str, suffix: str = ""):
    # Keep the descriptor open so a reused pathname cannot identify another file as ours.
    fd, path = tempfile.mkstemp(prefix=".automix-export-", suffix=suffix, dir=parent)
    try:
        yield path
    finally:
        original = sys.exc_info()[1]
        try:
            if os.path.samestat(os.fstat(fd), os.lstat(path)):
                os.unlink(path)
        except FileNotFoundError:
            pass  # Published by atomic rename.
        except OSError as error:
            if original is None:
                raise
            original.add_note(f"Temporary export cleanup failed: {error}")
        finally:
            os.close(fd)



def write_processed_wav(pcm: np.ndarray, sr: int, destination: str, sources: list[str]) -> None:
    """Shared mix/master publication; never publishes invalid or aliased source bytes."""
    if pcm.ndim != 2 or not pcm.size or not np.isfinite(pcm).all():
        raise ValueError("processing.nonfiniteOutput")
    _protect_sources(destination, sources)
    parent = os.path.dirname(os.path.abspath(destination))
    os.makedirs(parent, exist_ok=True)
    with _temporary_output(parent, ".wav") as temp:
        sf.write(temp, pcm.T, sr, format="WAV", subtype="FLOAT")
        written = sf.info(temp)
        if (written.frames, written.channels, written.samplerate) != (pcm.shape[1], pcm.shape[0], sr):
            raise ValueError("processing.invalidOutput")
        _fsync_file(temp)
        _protect_sources(destination, sources)
        os.replace(temp, destination)
        fd = os.open(parent, os.O_RDONLY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)


def export_audio(
    pcm: np.ndarray,
    src_sr: int,
    dest_path: str,
    fmt: str = "WAV",
    target_sr: int = 48000,
    bit_depth: int = 24,
    tp_max_db: float = -1.0,
    source_paths: list[str] | None = None,
    bitrate_kbps: int | None = None,
) -> dict[str, Any]:
    """Export audio with format/SR validation (`T11-01`), source overwrite guard (`T11-02`), TPDF dither, fsync atomic rename, and 2-retry post-encode TP verify."""
    fmt_up = fmt.upper()
    if fmt_up not in SUPPORTED_FORMATS:
        raise ValueError(f"Unsupported export format: {fmt}")
    if target_sr not in SUPPORTED_SAMPLE_RATES:
        raise ValueError(f"Unsupported export sample rate: {target_sr}")
    if fmt_up in ("MP3", "AAC") and target_sr > 48000:
        raise ValueError(f"Format {fmt_up} does not support sample rate {target_sr} Hz (T11-01)")

    if bitrate_kbps is not None and bitrate_kbps not in (128, 192, 256, 320):
        raise ValueError("Invalid export bitrate")
    if bit_depth not in (16, 24, 32) or (fmt_up == "FLAC" and bit_depth == 32):
        raise ValueError("Unsupported export bit depth for codec")
    abs_dest = os.path.abspath(dest_path)
    sources = list(source_paths or [])
    _protect_sources(abs_dest, sources)
    if os.path.lexists(abs_dest):
        raise FileExistsError(abs_dest)

    if pcm.ndim not in (1, 2) or not pcm.size:
        raise ValueError("audio.emptyAudio")
    arr = np.atleast_2d(pcm).astype(np.float32)
    if not np.isfinite(arr).all():
        raise ValueError("audio.nonFinitePCM")
    if target_sr != src_sr:
        arr = signal.resample_poly(arr, target_sr, src_sr, axis=1).astype(np.float32)
        if not arr.size or not np.isfinite(arr).all():
            raise ValueError("audio.invalidResampledPCM")

    parent = os.path.dirname(abs_dest)
    os.makedirs(parent, exist_ok=True)
    trim_db = 0.0

    for attempt in range(3):  # Initial + up to 2 repair retries if post-encode TP exceeds tp_max_db
        lin_ceil = 10.0 ** ((tp_max_db - 0.1 + trim_db) / 20.0)
        cur = arr.copy()
        if trim_db < 0.0:
            cur = (cur * np.float32(10.0 ** (trim_db / 20.0))).astype(np.float32)
        peak = float(np.max(np.abs(cur)))
        if peak > lin_ceil:
            cur = (cur * np.float32(lin_ceil / peak)).astype(np.float32)

        with _temporary_output(parent) as tmp_path:
            if fmt_up in ("WAV", "FLAC"):
                subtype = {16: "PCM_16", 24: "PCM_24", 32: "FLOAT"}.get(bit_depth, "PCM_24") if fmt_up == "WAV" else {16: "PCM_16", 24: "PCM_24"}.get(bit_depth, "PCM_24")
                out_arr = apply_tpdf_dither(cur, bit_depth) if subtype != "FLOAT" else cur
                sf.write(tmp_path, out_arr.T, target_sr, format=fmt_up, subtype=subtype)
            else:
                ffmpeg_bin = shutil.which("ffmpeg")
                if not ffmpeg_bin:
                    raise RuntimeError("ffmpeg not found for MP3/AAC export")
                with _temporary_output(parent, ".src.wav") as wav_tmp:
                    sf.write(wav_tmp, cur.T, target_sr, format="WAV", subtype="FLOAT")
                    codec_args = ["-c:a", "libmp3lame", "-b:a", f"{bitrate_kbps or 320}k", "-f", "mp3"] if fmt_up == "MP3" else ["-c:a", "aac", "-b:a", f"{bitrate_kbps or 256}k", "-f", "ipod"]
                    cmd = [ffmpeg_bin, "-y", "-v", "error", "-i", wav_tmp, *codec_args, tmp_path]
                    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
                    if proc.returncode != 0:
                        raise RuntimeError(f"ffmpeg encode failed: {proc.stderr.strip()}")

            _fsync_file(tmp_path)
            dec_pcm, dec_sr, info = decode_float32_pcm(tmp_path)
            dec_lufs = measure_loudness_bs1770(dec_pcm, dec_sr)["integratedLUFS"]
            dec_tp = measure_true_peak_dbtp(dec_pcm, dec_sr)
            if dec_tp <= tp_max_db + 0.1 or attempt == 2:
                if dec_tp > tp_max_db + 0.1:
                    raise RuntimeError(f"Post-encode True Peak {dec_tp:.2f} dBTP exceeds ceiling {tp_max_db:.2f} dBTP")
                _protect_sources(abs_dest, sources)
                # The encode may outlive the caller's collision check. Exclusive
                # same-volume publication also protects a newly created symlink.
                _publish_exclusive(tmp_path, abs_dest)
                directory_fd = os.open(parent, os.O_RDONLY)
                try:
                    os.fsync(directory_fd)
                finally:
                    os.close(directory_fd)
                break
            trim_db -= 0.5

    h = hashlib.sha256()
    with open(abs_dest, "rb") as f:
        while chunk := f.read(65536):
            h.update(chunk)

    assert info is not None
    return {
        "path": abs_dest,
        "format": fmt_up,
        "sampleRate": dec_sr,
        "channels": info.channels,
        "frames": info.frames,
        "bytes": os.path.getsize(abs_dest),
        "sha256": h.hexdigest(),
        "postEncodeLUFS": round(float(dec_lufs), 2) if dec_lufs is not None and np.isfinite(dec_lufs) else None,
        "postEncodeTPDBTP": round(float(dec_tp), 2),
        "verified": True,
    }
