"""Audio I/O, validation, immutable source hashing, and waveform pyramid cache (`CORE-02`)."""

from __future__ import annotations

import hashlib
import json
import math
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly

MAX_TRACKS = 32
MAX_TRACK_SECONDS = 1800.0  # 30 minutes
MAX_PROJECT_SECONDS = 3600.0  # 60 minutes
SUPPORTED_RATES = (44100, 48000, 96000)


@dataclass(frozen=True)
class AudioAssetInfo:
    path: str
    sha256: str
    format_name: str
    sample_rate: int
    channels: int
    frames: int
    duration_sec: float
    finite_ok: bool


def sha256_file(path: str | Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(1_048_576):
            h.update(chunk)
    return h.hexdigest()


def probe_audio(path: str | Path) -> dict[str, Any]:
    p = Path(path).resolve()
    if not p.exists() or not p.is_file():
        raise FileNotFoundError(f"Audio file not found: {p}")

    # Try soundfile first for fast lossless header probe
    try:
        info = sf.info(str(p))
        return {
            "format": info.format,
            "subtype": info.subtype,
            "sample_rate": int(info.samplerate),
            "channels": int(info.channels),
            "frames": int(info.frames),
            "duration_sec": float(info.duration),
        }
    except Exception:
        pass

    # Fallback to ffprobe for MP3 / M4A / AAC
    cmd = [
        "ffprobe", "-v", "error", "-select_streams", "a:0",
        "-show_entries", "stream=codec_name,sample_rate,channels,duration:format=duration",
        "-of", "json", str(p),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False, timeout=60)
    if proc.returncode != 0:
        raise ValueError(f"Unsupported or unreadable audio file: {p.name}")
    data = json.loads(proc.stdout)
    streams = data.get("streams", [])
    if not streams:
        raise ValueError(f"No audio stream found in {p.name}")
    s = streams[0]
    sr = int(s["sample_rate"])
    ch = int(s["channels"])
    def duration(value):
        try:
            result = float(value)
            return result if math.isfinite(result) and result >= 0 else None
        except (TypeError, ValueError):
            return None
    dur = duration(s.get("duration"))
    if dur is None:
        dur = duration(data.get("format", {}).get("duration"))
    dur = dur or 0.0
    frames = round(dur * sr)  # Codec packet counts are not PCM sample frames.
    return {
        "format": str(s.get("codec_name", "unknown")).upper(),
        "subtype": "",
        "sample_rate": sr,
        "channels": ch,
        "frames": frames,
        "duration_sec": dur,
    }


def decode_float32_pcm(
    path: str | Path,
    target_sr: int | None = None,
    allow_multichannel_downmix: bool = False,
) -> tuple[np.ndarray, int, AudioAssetInfo]:
    """Decode audio into Float32 PCM shaped `(channels, frames)`. Never mutates source."""
    if target_sr is not None and (type(target_sr) is not int or target_sr not in SUPPORTED_RATES):
        raise ValueError("audio.unsupportedTargetRate")
    p = Path(path).resolve()
    meta = probe_audio(p)
    sr = int(meta["sample_rate"])
    ch = int(meta["channels"])
    dur = float(meta["duration_sec"])
    if ch <= 0 or (int(meta["frames"]) <= 0 and str(meta["format"]).upper() in ("WAV", "AIFF", "FLAC")):
        raise ValueError("audio.emptyAudio")

    if sr < 8000 or sr > 192000:
        raise ValueError(f"Sample rate {sr} outside supported range 8–192 kHz")
    if dur > MAX_TRACK_SECONDS:
        raise ValueError(f"Track duration {dur:.1f}s exceeds 30-minute limit")
    if ch > 2 and not allow_multichannel_downmix:
        raise ValueError(f"Multichannel ({ch}ch) requires explicit downmix confirmation")

    try:
        audio, file_sr = sf.read(str(p), frames=int(MAX_TRACK_SECONDS * sr) + 1,
                                 dtype="float32", always_2d=True)
        pcm = audio.T  # (channels, frames)
        sr = int(file_sr)
    except Exception:
        # Bound disk output and channels, rather than collecting unbounded stdout.
        with tempfile.TemporaryDirectory(prefix="automix-decode-") as directory:
            decoded = str(Path(directory) / "decoded.wav")
            cmd = ["ffmpeg", "-nostdin", "-v", "error", "-i", str(p),
                   "-map", "0:a:0", "-vn", "-t", str(MAX_TRACK_SECONDS + 1)]
            if ch > 2:
                mean = "+".join(f"{1/ch:.17g}*c{i}" for i in range(ch))
                cmd += ["-af", f"pan=stereo|c0={mean}|c1={mean}"]
            cmd += ["-ac", str(min(ch, 2)), "-ar", str(sr), "-c:a", "pcm_f32le", decoded]
            proc = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                  check=False, timeout=60)
            if proc.returncode != 0:
                raise ValueError(f"FFmpeg decode failed for {p.name}")
            audio, file_sr = sf.read(decoded, frames=int(MAX_TRACK_SECONDS * sr) + 1,
                                     dtype="float32", always_2d=True)
            pcm = audio.T.copy()
            sr = int(file_sr)

    if pcm.ndim != 2 or pcm.shape[0] <= 0 or pcm.shape[1] <= 0:
        raise ValueError("audio.emptyAudio")
    if pcm.shape[1] > MAX_TRACK_SECONDS * sr:
        raise ValueError("audio.trackTooLong")
    if not np.all(np.isfinite(pcm)):
        raise ValueError("Decoded PCM contains non-finite values (NaN/Inf)")

    if pcm.shape[0] > 2 and allow_multichannel_downmix:
        mono = np.mean(pcm, axis=0, keepdims=True, dtype=np.float32)
        pcm = np.vstack([mono, mono])

    if target_sr is not None and target_sr != sr:
        g = math.gcd(target_sr, sr)
        up = target_sr // g
        down = sr // g
        pcm = resample_poly(pcm, up, down, axis=1).astype(np.float32)
        sr = target_sr

    info = AudioAssetInfo(
        path=str(p),
        sha256=sha256_file(p),
        format_name=str(meta["format"]),
        sample_rate=sr,
        channels=int(pcm.shape[0]),
        frames=int(pcm.shape[1]),
        duration_sec=float(pcm.shape[1] / max(1, sr)),
        finite_ok=True,
    )
    return pcm, sr, info


def compute_waveform_pyramid(pcm: np.ndarray, bins: int = 240) -> list[list[float]]:
    """Return `[min, max]` amplitude pairs downsampled for UI waveform rendering."""
    mono = np.mean(pcm, axis=0) if pcm.ndim == 2 else pcm
    n = len(mono)
    if n == 0 or bins <= 0:
        return []
    out: list[list[float]] = []
    for seg in np.array_split(mono, min(n, bins)):
        out.append([float(np.min(seg)), float(np.max(seg))])
    return out
