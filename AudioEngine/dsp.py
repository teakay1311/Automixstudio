"""All 32 Native DSP Effect Groups / 189 Parameters (`DSP-01..06`, `registries/dsp_parameters.json`)."""

from __future__ import annotations

import json
import math
from pathlib import Path
from typing import Any

import numpy as np
from scipy.interpolate import CubicSpline
from scipy.ndimage import maximum_filter1d
from scipy.signal import butter, iirnotch, lfilter, resample_poly, sosfilt, stft, istft

REPO_ROOT = Path(__file__).resolve().parent.parent
_DSP_SCHEMA_CACHE: dict[str, dict[str, dict[str, Any]]] | None = None


def load_dsp_schema() -> dict[str, dict[str, dict[str, Any]]]:
    global _DSP_SCHEMA_CACHE
    if _DSP_SCHEMA_CACHE is None:
        raw = json.loads((REPO_ROOT / "registries/dsp_parameters.json").read_text(encoding="utf-8"))
        out: dict[str, dict[str, dict[str, Any]]] = {}
        for eff in raw["effects"]:
            out[eff["id"]] = {p["id"]: p for p in eff["parameters"]}
        _DSP_SCHEMA_CACHE = out
    return _DSP_SCHEMA_CACHE


def clamp_params(effect_id: str, params: dict[str, Any]) -> dict[str, Any]:
    schema = load_dsp_schema().get(effect_id, {})
    cleaned: dict[str, Any] = {}
    for pid, pdef in schema.items():
        short = pid.split(".", 1)[-1]
        if pid in params:
            val = params[pid]
        elif short in params:
            val = params[short]
        else:
            val = pdef.get("default")
        if isinstance(val, (int, float)) and not isinstance(val, bool):
            lo = pdef.get("min")
            hi = pdef.get("max")
            if lo is not None:
                val = max(float(lo), float(val))
            if hi is not None:
                val = min(float(hi), float(val))
        cleaned[pid] = val
    for k, v in params.items():
        if k not in cleaned:
            cleaned[k] = v
    return cleaned


def _p(params: dict[str, Any], canonical: str, *aliases: str, default: Any = 0.0) -> Any:
    if canonical in params and params[canonical] is not None:
        return params[canonical]
    for a in aliases:
        if a in params and params[a] is not None:
            return params[a]
    return default


def _rbj_biquad(sr: int, f0: float, gain_db: float, q: float, ftype: str = "bell") -> tuple[np.ndarray, np.ndarray]:
    """RBJ Audio EQ Cookbook biquads: bell, low_shelf, high_shelf, high_pass, low_pass, notch."""
    f0 = max(20.0, min(0.45 * sr, float(f0)))
    q = max(0.1, float(q))
    A = 10.0 ** (float(gain_db) / 40.0)
    w0 = 2.0 * math.pi * f0 / sr
    cos_w0 = math.cos(w0)
    sin_w0 = math.sin(w0)
    alpha = sin_w0 / (2.0 * q)
    ft = str(ftype).lower().replace("-", "_")

    if ft in ("low_shelf", "lowshelf"):
        sq = 2.0 * math.sqrt(A) * alpha
        b0 = A * ((A + 1.0) - (A - 1.0) * cos_w0 + sq)
        b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cos_w0)
        b2 = A * ((A + 1.0) - (A - 1.0) * cos_w0 - sq)
        a0 = (A + 1.0) + (A - 1.0) * cos_w0 + sq
        a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cos_w0)
        a2 = (A + 1.0) + (A - 1.0) * cos_w0 - sq
    elif ft in ("high_shelf", "highshelf"):
        sq = 2.0 * math.sqrt(A) * alpha
        b0 = A * ((A + 1.0) + (A - 1.0) * cos_w0 + sq)
        b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cos_w0)
        b2 = A * ((A + 1.0) + (A - 1.0) * cos_w0 - sq)
        a0 = (A + 1.0) - (A - 1.0) * cos_w0 + sq
        a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cos_w0)
        a2 = (A + 1.0) - (A - 1.0) * cos_w0 - sq
    elif ft in ("high_pass", "highpass", "hp"):
        b0 = (1.0 + cos_w0) * 0.5
        b1 = -(1.0 + cos_w0)
        b2 = (1.0 + cos_w0) * 0.5
        a0 = 1.0 + alpha
        a1 = -2.0 * cos_w0
        a2 = 1.0 - alpha
    elif ft in ("low_pass", "lowpass", "lp"):
        b0 = (1.0 - cos_w0) * 0.5
        b1 = 1.0 - cos_w0
        b2 = (1.0 - cos_w0) * 0.5
        a0 = 1.0 + alpha
        a1 = -2.0 * cos_w0
        a2 = 1.0 - alpha
    elif ft == "notch":
        b0, b1, b2 = 1.0, -2.0 * cos_w0, 1.0
        a0, a1, a2 = 1.0 + alpha, -2.0 * cos_w0, 1.0 - alpha
    else:  # bell / peaking
        b0 = 1.0 + alpha * A
        b1 = -2.0 * cos_w0
        b2 = 1.0 - alpha * A
        a0 = 1.0 + alpha / A
        a1 = -2.0 * cos_w0
        a2 = 1.0 - alpha / A

    return np.array([b0 / a0, b1 / a0, b2 / a0], dtype=np.float64), np.array([1.0, a1 / a0, a2 / a0], dtype=np.float64)


def _envelope_follower(mono: np.ndarray, sr: int, attack_ms: float, release_ms: float) -> np.ndarray:
    """Fast decimated control-rate envelope follower (~15x faster than per-sample Python loop)."""
    x = np.abs(mono.astype(np.float64))
    n = len(x)
    if n == 0:
        return np.empty(0, dtype=np.float64)
    if n <= 256:
        att = math.exp(-1.0 / max(1.0, float(attack_ms) * 0.001 * sr))
        rel = math.exp(-1.0 / max(1.0, float(release_ms) * 0.001 * sr))
        env = np.empty(n, dtype=np.float64)
        cur = 0.0
        for i in range(n):
            v = float(x[i])
            cur = (att * cur + (1.0 - att) * v) if v > cur else (rel * cur + (1.0 - rel) * v)
            env[i] = cur
        return env
    step = 16
    pad = (-n) % step
    xp = np.pad(x, (0, pad), mode="edge") if pad else x
    blocks = xp.reshape(-1, step)
    blk_peak = np.max(blocks, axis=1)
    att_b = math.exp(-step / max(1.0, float(attack_ms) * 0.001 * sr))
    rel_b = math.exp(-step / max(1.0, float(release_ms) * 0.001 * sr))
    m = len(blk_peak)
    env_b = np.empty(m, dtype=np.float64)
    cur = 0.0
    for i in range(m):
        v = float(blk_peak[i])
        cur = (att_b * cur + (1.0 - att_b) * v) if v > cur else (rel_b * cur + (1.0 - rel_b) * v)
        env_b[i] = cur
    centers = np.arange(m, dtype=np.float64) * step + (step * 0.5)
    return np.interp(np.arange(n, dtype=np.float64), centers, env_b)


def _detector(samples, sr, detector, lookahead_ms=0):
    # Offline lookahead advances only the control signal. Audio stays on the project clock.
    values = np.abs(samples)
    if detector in ("rms", "band_rms"):
        window = max(1, round(sr * 0.01))
        np.square(values, out=values)
        sums = np.cumsum(values, axis=-1, dtype=np.float64)
        # Walk backwards to retain prefix values without duplicating a full song.
        for stop in range(sums.shape[-1], window, -65536):
            start = max(window, stop - 65536)
            sums[..., start:stop] -= sums[..., start-window:stop-window].copy()
        sums /= window
        np.maximum(sums, 0, out=sums)
        values = np.sqrt(sums, out=sums)
    ahead = round(sr * lookahead_ms / 1000)
    if ahead:
        values = maximum_filter1d(values, ahead + 1, origin=-((ahead + 1) // 2), mode="constant")
    return values


def _compress_array(
    arr: np.ndarray,
    sr: int,
    thresh_db: float,
    ratio: float,
    attack_ms: float,
    release_ms: float,
    makeup_db: float = 0.0,
    dry_wet: float = 1.0,
    key: np.ndarray | None = None,
    knee_db: float = 0.0,
    stereo_link: float = 100.0,
    detector: str = "peak",
    lookahead_ms: float = 0,
    max_gr_db: float = math.inf,
) -> np.ndarray:
    src = _aligned_key(key, arr) if key is not None else arr
    link = float(np.clip(stereo_link / 100.0, 0.0, 1.0))
    levels = _detector(src, sr, detector, lookahead_ms)
    linked_det = np.max(levels, axis=0)
    k = max(0.0, float(knee_db))
    slope = 1.0 - 1.0 / max(1.0, ratio)
    if arr.shape[0] > 1 and link < 0.999 and src.shape[0] == arr.shape[0]:
        wet = np.empty_like(arr, dtype=np.float32)
        for ch in range(arr.shape[0]):
            ch_det = link * linked_det + (1.0 - link) * levels[ch]
            env = _envelope_follower(ch_det, sr, attack_ms, release_ms)
            env_db = 20.0 * np.log10(np.maximum(env, 1e-12))
            if k > 0.1:
                diff = env_db - thresh_db
                over = np.where(diff <= -k * 0.5, 0.0, np.where(diff >= k * 0.5, diff, ((diff + k * 0.5) ** 2) / (2.0 * k)))
            else:
                over = np.maximum(0.0, env_db - thresh_db)
            gr_db = -np.minimum(over * slope, max_gr_db)
            gain = (10.0 ** ((gr_db + makeup_db) / 20.0)).astype(np.float32)
            wet[ch] = arr[ch] * gain
    else:
        del levels
        env = _envelope_follower(linked_det, sr, attack_ms, release_ms)
        env_db = 20.0 * np.log10(np.maximum(env, 1e-12))
        if k > 0.1:
            diff = env_db - thresh_db
            over = np.where(diff <= -k * 0.5, 0.0, np.where(diff >= k * 0.5, diff, ((diff + k * 0.5) ** 2) / (2.0 * k)))
        else:
            over = np.maximum(0.0, env_db - thresh_db)
        gr_db = -np.minimum(over * slope, max_gr_db)
        gain = (10.0 ** ((gr_db + makeup_db) / 20.0)).astype(np.float32)
        wet = arr * gain[None, :]
    w = float(np.clip(dry_wet, 0.0, 1.0))
    return (w * wet + (1.0 - w) * arr).astype(np.float32)


def pan_and_gain(pcm: np.ndarray, gain_db: float | np.ndarray, pan: float | np.ndarray) -> np.ndarray:
    """Mono uses equal power panning; stereo uses balance without adding gain to the other channel."""
    linear = np.power(10.0, np.asarray(gain_db, dtype=np.float64) / 20)
    position = np.clip(np.asarray(pan, dtype=np.float64), -1, 1)
    if pcm.shape[0] == 1:
        angle = (position + 1) * np.pi / 4
        return np.vstack([pcm[0] * np.cos(angle) * linear, pcm[0] * np.sin(angle) * linear]).astype(np.float32)
    output = pcm.copy() * linear
    output[0] *= np.where(position > 0, np.cos(position * np.pi / 2), 1)
    output[1] *= np.where(position < 0, np.cos(position * np.pi / 2), 1)
    return output.astype(np.float32)


def _aligned_key(key: np.ndarray, arr: np.ndarray) -> np.ndarray:
    normalized = key[None, :] if key.ndim == 1 else key
    if normalized.ndim != 2 or normalized.shape[0] == 0 or not np.isfinite(normalized).all():
        raise ValueError("sidechain.invalidAudio")
    frames = arr.shape[1]
    if normalized.shape[1] < frames:
        return np.pad(normalized, ((0, 0), (0, frames - normalized.shape[1])))
    return normalized[:, :frames]


def _lookahead_limiter(
    arr: np.ndarray,
    sr: int,
    ceiling_db: float,
    input_gain_db: float = 0.0,
    lookahead_ms: float = 2.0,
    release_ms: float = 50.0,
    oversampling: int = 1,
    adaptive_release: bool = False,
    max_gr_db: float = math.inf,
) -> tuple[np.ndarray, float]:
    """Lookahead peak envelope limiter with block-accelerated gain smoothing and strict ceiling guard."""
    g_in = np.float32(10.0 ** (float(input_gain_db) / 20.0))
    driven = arr * g_in
    la_samples = max(1, int(round(max(0.5, float(lookahead_ms)) * 0.001 * sr)))
    ceil_lin = 10.0 ** (float(ceiling_db) / 20.0)

    n = driven.shape[1]
    if n == 0:
        return driven.astype(np.float32), 0
    os_factor = int(oversampling) if int(oversampling) in (2, 4, 8) else 1
    if os_factor > 1 and n >= 8:
        up = resample_poly(driven, os_factor, 1, axis=1)
        np.abs(up, out=up)
        up_peak = np.max(up, axis=0)[: n * os_factor]
        del up
        if len(up_peak) < n * os_factor:
            up_peak = np.pad(up_peak, (0, n * os_factor - len(up_peak)))
        peak_env = np.max(up_peak.reshape(n, os_factor), axis=1).astype(np.float64)
        del up_peak
    else:
        peak_env = np.max(np.abs(driven), axis=0).astype(np.float64)

    # Trim the input uniformly if the requested drive would exceed the dynamic budget.
    if math.isfinite(max_gr_db):
        trim = min(1.0, ceil_lin * 10 ** (max_gr_db / 20) / max(float(peak_env.max()), 1e-12))
        if trim < 1:
            driven *= trim
            peak_env *= trim
    la_peak = maximum_filter1d(peak_env, size=la_samples, origin=-(la_samples // 2), mode="constant", cval=0.0)
    desired_gain = np.minimum(1.0, ceil_lin / np.maximum(la_peak, 1e-12))
    del la_peak, peak_env

    eff_rel_ms = float(release_ms)
    if adaptive_release:
        avg_gr = float(np.mean(1.0 - desired_gain))
        eff_rel_ms = max(10.0, eff_rel_ms * (1.0 - 0.5 * min(1.0, avg_gr * 4.0)))

    if n <= 256:
        rel = math.exp(-1.0 / max(1.0, eff_rel_ms * 0.001 * sr))
        att = math.exp(-1.0 / max(1.0, la_samples * 0.5))
        gain = np.empty(n, dtype=np.float64)
        cur = 1.0
        for i in range(n):
            dg = float(desired_gain[i])
            cur = (att * cur + (1.0 - att) * dg) if dg < cur else (rel * cur + (1.0 - rel) * dg)
            gain[i] = min(cur, dg)
    else:
        step = 16
        pad = (-n) % step
        dgp = np.pad(desired_gain, (0, pad), mode="edge") if pad else desired_gain
        blk_min = np.min(dgp.reshape(-1, step), axis=1)
        rel_b = math.exp(-step / max(1.0, eff_rel_ms * 0.001 * sr))
        att_b = math.exp(-step / max(1.0, la_samples * 0.5))
        m = len(blk_min)
        gain_b = np.empty(m, dtype=np.float64)
        cur = 1.0
        for i in range(m):
            dg = float(blk_min[i])
            cur = (att_b * cur + (1.0 - att_b) * dg) if dg < cur else (rel_b * cur + (1.0 - rel_b) * dg)
            gain_b[i] = min(cur, dg)
        centers = np.arange(m, dtype=np.float64) * step + (step * 0.5)
        gain = np.minimum(np.interp(np.arange(n, dtype=np.float64), centers, gain_b), desired_gain)

    out = (driven * gain.astype(np.float32)[None, :]).astype(np.float32)
    return np.clip(out, -ceil_lin, ceil_lin).astype(np.float32), float(-20 * np.log10(gain.min()))


def _return_level(wet, kind, params, raw, key, sr):
    # An insert without an explicit send already has its input level set by routing.
    if kind + ".send" in raw or "send" in raw:
        wet = wet * 10 ** (params[kind + ".send"] / 20)
    if params[kind + ".ducking"] and key is not None:
        wet = _compress_array(wet, sr, -18, 3, 20, 150, key=key, max_gr_db=4)
    return wet


def _feedback_delay(arr: np.ndarray, delay: int, feedback: float) -> np.ndarray:
    """Sparse feedback comb in O(frames), without a delay-sized dense filter."""
    source = arr.astype(np.float64)
    wet = np.zeros_like(source)
    for start in range(delay, source.shape[1], delay):
        end = min(source.shape[1], start + delay)
        wet[:, start:end] = source[:, start-delay:end-delay] + feedback * wet[:, start-delay:end-delay]
    return wet


def _phase_vocoder_stretch(x_mono: np.ndarray, rate: float, n_fft: int = 2048, hop: int = 512) -> np.ndarray:
    """Pitch-preserving STFT phase-vocoder time stretch (rate > 1 lengthens, rate < 1 shortens)."""
    n = len(x_mono)
    if n < 64 or not np.isfinite(rate) or rate <= 0.0 or abs(rate - 1.0) < 1e-4:
        return x_mono.astype(np.float32, copy=True)
    nperseg = min(n_fft, max(64, 1 << (n.bit_length() - 1)))
    hop_sz = max(16, min(hop, nperseg // 4))
    _, _, Z = stft(x_mono.astype(np.float64), nperseg=nperseg, noverlap=nperseg - hop_sz, window="hann")
    n_bins, n_frames = Z.shape
    if n_frames < 2:
        new_n = max(1, int(round(n * rate)))
        return np.interp(np.linspace(0, n - 1, new_n), np.arange(n), x_mono).astype(np.float32)

    step = 1.0 / rate
    time_steps = np.arange(0.0, n_frames - 1.0, step, dtype=np.float64)
    if len(time_steps) < 2:
        time_steps = np.array([0.0, float(n_frames - 1)], dtype=np.float64)
    omega = 2.0 * np.pi * hop_sz * np.arange(n_bins, dtype=np.float64) / float(nperseg)
    phase_acc = np.angle(Z[:, 0]).copy()
    out_spec = np.empty((n_bins, len(time_steps)), dtype=np.complex128)
    for idx, t_pos in enumerate(time_steps):
        i0 = int(math.floor(t_pos))
        i1 = min(i0 + 1, n_frames - 1)
        frac = t_pos - i0
        mag = (1.0 - frac) * np.abs(Z[:, i0]) + frac * np.abs(Z[:, i1])
        out_spec[:, idx] = mag * np.exp(1j * phase_acc)
        dp = np.angle(Z[:, i1]) - np.angle(Z[:, i0]) - omega
        dp = dp - 2.0 * np.pi * np.round(dp / (2.0 * np.pi))
        phase_acc += omega + dp

    _, y = istft(out_spec, nperseg=nperseg, noverlap=nperseg - hop_sz, window="hann")
    target_n = max(1, int(round(n * rate)))
    y = np.nan_to_num(y, nan=0.0, posinf=0.0, neginf=0.0)
    if len(y) >= target_n:
        return y[:target_n].astype(np.float32)
    padded = np.zeros(target_n, dtype=np.float32)
    padded[: len(y)] = y.astype(np.float32)
    return padded


def apply_time_effect(kind, arr, sr, raw, sidechain_pcm=None, envelopes=None):
    """One uninterrupted delay/reverb kernel for static and automated parameters."""
    params = clamp_params(kind, raw)
    envelopes = envelopes or {}
    n = arr.shape[1]
    def value(name, default=0.0):
        key = kind + "." + name
        definition = load_dsp_schema()[kind].get(key, {})
        result = np.asarray(envelopes.get(key, params.get(key, default)), dtype=np.float64)
        result = np.clip(result, definition.get("min", -np.inf), definition.get("max", np.inf))
        if result.ndim and result.size and np.all(result == result[0]):
            result = np.asarray(result[0])
        return result
    def at(v, frame):
        return float(v[frame] if v.ndim else v)
    amount = value("dryWet", 20) / 100
    if not n or np.max(amount) <= 1e-4:
        return arr.copy()
    source = arr.astype(np.float64)
    step = 256
    def comb(delay, feedback, stereo="stereo"):
        if delay.ndim == 0 and feedback.ndim == 0:
            d, fb = max(1, int(round(float(delay)))), float(feedback)
            if stereo == "mono" and source.shape[0] >= 2:
                return np.repeat(_feedback_delay(np.mean(source[:2], axis=0, keepdims=True), d, fb), source.shape[0], axis=0)
            if stereo != "ping_pong" or source.shape[0] < 2:
                return _feedback_delay(source, d, fb)
        wet = np.zeros_like(source)
        for pos in range(0, n, step):
            end = min(n, pos + step)
            d = max(1, int(round(at(delay, (pos + end) // 2))))
            fb = at(feedback, (pos + end) // 2)
            start = max(pos, d)
            while start < end:
                stop = min(end, start + d)
                past = slice(start - d, stop - d)
                if stereo == "ping_pong" and source.shape[0] >= 2:
                    wet[0, start:stop] = 0.5 * (source[0, past] + source[1, past]) + fb * wet[1, past]
                    wet[1, start:stop] = fb * wet[0, past]
                elif stereo == "mono" and source.shape[0] >= 2:
                    wet[:, start:stop] = 0.5 * (source[0, past] + source[1, past]) + fb * wet[0, past]
                else:
                    wet[:, start:stop] = source[:, past] + fb * wet[:, past]
                start = stop
        return wet
    if kind == "delay":
        milliseconds = value("time", 250)
        if bool(raw.get("delay.sync", False)):
            beats = {"1/1": 4., "1/2": 2., "1/4": 1., "1/8": .5, "1/16": .25, "1/8d": .75, "1/8t": 1/3, "1/4t": 2/3}
            milliseconds = np.asarray(np.clip(500 * beats.get(str(params.get("delay.note", "1/4")), 1), 1, 2000))
        wet = comb(milliseconds * .001 * sr, np.clip(value("feedback", 30) / 100, 0, .85), str(raw.get("delay.stereoMode", "stereo")).lower())
    else:
        scale = {"room": 1., "plate": .82, "chamber": 1.15, "hall": 1.45}.get(str(raw.get("reverb.type", "room")).lower(), 1.)
        wet = np.zeros_like(source)
        for ms in (29.7, 37.1, 41.1, 43.7):
            ms *= scale
            feedback = np.minimum(.85, 10 ** (-3 * ms * .001 / value("decay", 1.2)))
            wet += .25 * comb(np.asarray(round(ms * .001 * sr)), feedback)
    def filtered(wet, cutoff, order, btype, enabled):
        # Keep the IIR state across automation boundaries.
        if cutoff.ndim == 0:
            return sosfilt(butter(order, float(cutoff), btype=btype, fs=sr, output="sos"), wet, axis=1) if enabled(float(cutoff)) and n >= 8 else wet
        state = np.zeros((order // 2 + order % 2, wet.shape[0], 2))
        result = np.empty_like(wet)
        for pos in range(0, n, step):
            end = min(n, pos + step)
            hz = at(cutoff, (pos + end) // 2)
            if enabled(hz) and n >= 8:
                sos = butter(order, hz, btype=btype, fs=sr, output="sos")
                result[:, pos:end], state = sosfilt(sos, wet[:, pos:end], axis=1, zi=state)
            else:
                result[:, pos:end] = wet[:, pos:end]
        return result
    if kind == "reverb" and (kind + ".damping" in raw or kind + ".damping" in envelopes):
        damp = value("damping") / 100
        cutoff = np.maximum(1200, np.minimum(.42 * sr, 14000 * (1 - .8 * damp)))
        if np.max(damp) > .01:
            wet = filtered(wet, cutoff, 1, "lowpass", lambda hz: True)
    for name, order, btype, low, high in (("highPass", 2, "highpass", 20, .42 * sr), ("lowPass", 2, "lowpass", 500, .45 * sr)):
        if kind + "." + name in raw or kind + "." + name in envelopes:
            wet = filtered(wet, value(name), order, btype, lambda hz: low <= hz < high)
    if kind == "reverb":
        pre = np.rint(value("preDelay", 15) * .001 * sr).astype(np.int64)
        indices = np.arange(n) - pre
        wet = wet[:, np.clip(indices, 0, n-1)] * (indices >= 0)[None, :]
    if kind + ".send" in raw or "send" in raw or kind + ".send" in envelopes:
        wet *= 10 ** (value("send") / 20)
    if params.get(kind + ".ducking") and sidechain_pcm is not None:
        wet = _compress_array(wet, sr, -18, 3, 20, 150, key=sidechain_pcm, max_gr_db=4)
    return ((1 - amount) * source + amount * wet).astype(np.float32)


def processing_region(n, raw, perms, kind):
    start, end = perms.get("_trackBounds", (0, n))
    for region in (perms.get(kind + "_region"), raw.get(kind + ".region")):
        if region is None:
            continue
        if (not isinstance(region, dict) or set(region) != {"startFrame", "endFrame"}
                or any(type(region[k]) is not int for k in region)
                or region["startFrame"] < 0 or region["endFrame"] < region["startFrame"]):
            raise ValueError("effect.regionSelectionRequired")
        start = max(start, region["startFrame"])
        end = min(end, region["endFrame"])
    return max(0, min(n, start)), max(0, min(n, end))


def timing_segment(n, raw_params, perms):
    """Use the same consent, region and rounding in the EQ planner and the DSP."""
    p = clamp_params("timing", raw_params)
    if not perms.get("timing", False):
        return None
    stretch = float(_p(p, "timing.stretch", default=100.0)) / 100.0
    if abs(stretch - 1.0) < 1e-3:
        return None
    s_idx, e_idx = processing_region(n, raw_params, perms, "timing")
    if e_idx - s_idx < 64:
        return None
    seg_n = e_idx - s_idx
    new_seg_n = max(1, int(round(seg_n * stretch)))
    return s_idx, e_idx, new_seg_n, stretch


def apply_effect(
    effect_id: str,
    pcm: np.ndarray,
    sr: int,
    params: dict[str, Any] | None = None,
    mode: str = "auto",
    sidechain_pcm: np.ndarray | None = None,
    permissions: dict[str, bool] | None = None,
    envelopes: dict[str, Any] | None = None,
) -> tuple[np.ndarray, int]:
    """Process `(channels, frames)` Float32 PCM through any of the 32 DSP groups.
    Returns `(output_pcm, latency_samples)`. Mode `'off'`/`'bypass'` guarantees exact identity (`<= -100 dBFS`)."""
    arr = pcm.astype(np.float32) if pcm.ndim == 2 else pcm[None, :].astype(np.float32)
    if arr.shape[1] == 0:
        return arr.copy(), 0
    if mode in ("off", "bypass"):
        return arr.copy(), 0

    raw_params = params or {}
    p = clamp_params(effect_id, raw_params)
    perms = permissions or {}
    controls = envelopes or {}

    def control(key, positions=None):
        return controls[key](positions) if key in controls else p[key]

    if effect_id == "gain":
        if bool(_p(p, "gain.mute", "mute", default=False)):
            return np.zeros_like(arr), 0
        db = float(_p(p, "gain.db", "gain_db", "db", default=0.0))
        pan = float(np.clip(_p(p, "gain.pan", "pan", default=0.0), -1.0, 1.0))
        lin = np.float32(10.0 ** (db / 20.0))
        out = arr * lin
        if abs(pan) > 1e-5:
            out = pan_and_gain(arr, db, pan)
        return out.astype(np.float32), 0

    if effect_id == "parametric_eq":
        if not bool(_p(p, "parametric_eq.bandEnabled", "bandEnabled", default=True)):
            return arr.copy(), 0
        ftype = str(_p(p, "parametric_eq.filterType", "type", "filterType", default="bell"))
        f0 = float(_p(p, "parametric_eq.frequency", "freq_hz", "frequency", default=1000.0))
        gdb = float(_p(p, "parametric_eq.gain", "gain_db", "gain", default=0.0))
        q = float(_p(p, "parametric_eq.q", "q", default=1.0))
        slope = int(_p(p, "parametric_eq.slope", default=12))
        if ftype.lower() in ("bell", "peaking", "low_shelf", "high_shelf", "lowshelf", "highshelf") and abs(gdb) < 1e-4:
            return arr.copy(), 0
        if slope == 6 and ftype.lower() in ("high_pass", "highpass", "hpf", "low_pass", "lowpass", "lpf"):
            b, a = butter(1, max(20.0, min(0.45 * sr, f0)), btype="highpass" if ftype.lower().startswith("h") else "lowpass", fs=sr)
        else:
            b, a = _rbj_biquad(sr, f0, gdb, q, ftype=ftype)
        stages = max(1, min(4, slope // 12)) if ftype.lower() in ("high_pass", "highpass", "hpf", "low_pass", "lowpass", "lpf") else 1
        out = arr
        for _ in range(stages):
            out = lfilter(b, a, out, axis=1)
        return out.astype(np.float32), 0

    if effect_id in ("dynamic_eq", "spectral_masking"):
        if effect_id == "dynamic_eq":
            f0 = float(_p(p, "dynamic_eq.frequency", "freq_hz", default=1000.0))
            q = float(_p(p, "dynamic_eq.q", "q", default=1.8))
            thresh_db = float(_p(p, "dynamic_eq.threshold", "threshold_db", default=-18.0))
            raw_range = float(_p(p, "dynamic_eq.range", "range_db", default=3.0))
            direction = str(_p(p, "dynamic_eq.direction", default="cut")).lower()
            max_range = -abs(raw_range) if direction == "cut" else abs(raw_range)
            att = float(_p(p, "dynamic_eq.attack", "attack_ms", default=10.0))
            rel = float(_p(p, "dynamic_eq.release", "release_ms", default=120.0))
        else:
            lo = float(_p(p, "spectral_masking.low", default=500.0))
            hi = float(_p(p, "spectral_masking.high", default=4000.0))
            f0 = math.sqrt(max(20.0, lo) * max(lo + 10.0, hi))
            q = 1.4
            thresh_db = -22.0
            max_range = -abs(float(_p(p, "spectral_masking.range", default=3.0)))
            att = float(_p(p, "spectral_masking.attack", default=10.0))
            rel = float(_p(p, "spectral_masking.release", default=120.0))
        if abs(max_range) < 1e-4:
            return arr.copy(), 0
        # Envelope-following dynamic bell: blend dry & full-cut band according to band envelope
        detector = p.get("dynamic_eq.detector", "band_peak")
        external = effect_id == "spectral_masking" or detector == "external"
        if detector == "external" and sidechain_pcm is None:
            return arr.copy(), 0
        key_src = _aligned_key(sidechain_pcm, arr) if external and sidechain_pcm is not None else arr
        lo_band = max(20.0, min(0.42 * sr, f0 / 1.4))
        hi_band = min(0.45 * sr, max(lo_band + 20.0, f0 * 1.4))
        if hi_band <= lo_band:
            return arr.copy(), 0
        sos_bp = butter(2, [lo_band / (0.5 * sr), hi_band / (0.5 * sr)], btype="bandpass", output="sos")
        det_band = np.max(_detector(sosfilt(sos_bp, key_src, axis=1), sr, detector), axis=0)
        env = _envelope_follower(det_band, sr, att, rel)
        env_db = 20.0 * np.log10(np.maximum(env, 1e-12))
        depth = np.clip((env_db - thresh_db) / 12.0, 0.0, 1.0).astype(np.float32)
        if effect_id == "dynamic_eq":
            slope = 1 - 1 / max(1, p["dynamic_eq.ratio"])
            depth = np.clip((env_db - thresh_db) * slope / abs(max_range), 0, 1).astype(np.float32)
        b, a = _rbj_biquad(sr, f0, max_range, q, ftype="bell")
        cut_sig = lfilter(b, a, arr, axis=1).astype(np.float32)
        return (arr * (1.0 - depth[None, :]) + cut_sig * depth[None, :]).astype(np.float32), 0

    if effect_id in ("compressor", "parallel_compression"):
        pref = effect_id
        thresh = float(_p(p, f"{pref}.threshold", "threshold_db", "threshold", default=-18.0))
        ratio = max(1.0, float(_p(p, f"{pref}.ratio", "ratio", default=3.0)))
        att = float(_p(p, f"{pref}.attack", "attack_ms", "attack", default=10.0))
        rel = float(_p(p, f"{pref}.release", "release_ms", "release", default=100.0))
        makeup = float(_p(p, f"{pref}.makeup", "makeup_db", "makeup", default=0.0))
        knee = float(_p(p, f"{pref}.knee", default=0.0))
        link = float(_p(p, f"{pref}.stereoLink", default=100.0))
        dw_raw = float(_p(p, f"{pref}.dryWet", "mix", "dryWet", default=100.0 if effect_id == "compressor" else 35.0))
        dw = dw_raw / 100.0
        return _compress_array(arr, sr, thresh, ratio, att, rel, makeup_db=makeup, dry_wet=dw,
                               knee_db=knee, stereo_link=link, detector=p[f"{pref}.detector"],
                               lookahead_ms=p[f"{pref}.lookahead"],
                               key=sidechain_pcm if effect_id == "parallel_compression" and p.get("parallel_compression.source") is not None else None), 0

    if effect_id == "multiband":
        dw = float(_p(p, "multiband.dryWet", default=100.0)) / 100.0
        if not bool(_p(p, "multiband.bandEnabled", default=True)) or dw <= 0:
            return arr.copy(), 0
        thresh = float(_p(p, "multiband.threshold", default=-20.0))
        ratio = max(1.0, float(_p(p, "multiband.ratio", default=2.5)))
        att = float(_p(p, "multiband.attack", default=10.0))
        rel = float(_p(p, "multiband.release", default=120.0))
        makeup = float(_p(p, "multiband.makeup", default=0.0))
        knee = float(_p(p, "multiband.knee", default=0.0))
        link = float(_p(p, "multiband.stereoLink", default=100.0))
        count = int(p["multiband.bands"])
        cuts = [p[f"multiband.crossover{i}"] for i in range(1, count)]
        if any(a >= b for a, b in zip(cuts, cuts[1:])):
            raise ValueError("multiband.invalidCrossover")
        cuts = [f for f in cuts if f < sr / 2]
        # Complementary zero-phase LR4 bands sum to the original, including at partial wet.
        from scipy.signal import sosfiltfilt
        previous = np.zeros_like(arr)
        wet = np.zeros_like(arr)
        for i, cutoff in enumerate([*cuts, None]):
            if cutoff is None:
                low = arr
            else:
                sos = butter(2, cutoff, fs=sr, output="sos")
                low = sosfiltfilt(sos, arr, axis=1, padlen=min(9, arr.shape[1] - 1)).astype(np.float32)
            band = low - previous
            previous = low
            attack = att * 1.5 if i == 0 else max(2, att * 0.5) if cutoff is None else att
            release = rel * 1.5 if i == 0 else max(30, rel * 0.7) if cutoff is None else rel
            wet += _compress_array(band, sr, thresh, ratio, attack, release, makeup_db=makeup,
                                   knee_db=knee, stereo_link=link, detector=p["multiband.detector"],
                                   lookahead_ms=p["multiband.lookahead"])
        return ((1 - dw) * arr + dw * wet).astype(np.float32), 0

    if effect_id == "deesser":
        center_f = _p(p, "deesser.frequency", default=None)
        if center_f is not None and "deesser.low" not in raw_params and "deesser.high" not in raw_params:
            cf = max(2000.0, min(0.4 * sr, float(center_f)))
            lo = max(1000.0, cf * 0.75)
            hi = min(0.45 * sr, cf * 1.35)
        else:
            lo = max(1000.0, min(0.42 * sr, float(_p(p, "deesser.low", default=5000.0))))
            hi = min(0.45 * sr, float(_p(p, "deesser.high", default=9500.0)))
        if hi <= lo:
            hi = min(0.45 * sr, lo + 500.0)
        if hi <= lo:
            return arr.copy(), 0
        thresh_db = float(_p(p, "deesser.threshold", default=-24.0))
        max_red = abs(float(_p(p, "deesser.range", "reduction_db", default=4.0)))
        d_att = float(_p(p, "deesser.attack", default=2.0))
        d_rel = float(_p(p, "deesser.release", default=40.0))
        d_mode = str(_p(p, "deesser.mode", default="split")).lower()
        sos_bp = butter(2, [lo / (0.5 * sr), hi / (0.5 * sr)], btype="bandpass", output="sos")
        sib = sosfilt(sos_bp, arr, axis=1).astype(np.float32)
        env = _envelope_follower(np.mean(np.abs(sib), axis=0), sr, d_att, d_rel)
        env_db = 20.0 * np.log10(np.maximum(env, 1e-12))
        red_db = -np.clip(env_db - thresh_db, 0.0, max_red)
        gain = (10.0 ** (red_db / 20.0)).astype(np.float32)
        if d_mode in ("wide", "wideband", "broad"):
            return (arr * gain[None, :]).astype(np.float32), 0
        return ((arr - sib) + sib * gain[None, :]).astype(np.float32), 0

    if effect_id in ("gate", "expander"):
        thresh = float(_p(p, f"{effect_id}.threshold", "threshold_db", default=-45.0))
        rng = -abs(float(_p(p, f"{effect_id}.range", default=24.0 if effect_id == "gate" else 12.0)))
        ratio = max(1.0, float(_p(p, "expander.ratio", default=2.0))) if effect_id == "expander" else 10.0
        att = float(_p(p, f"{effect_id}.attack", default=3.0))
        rel = float(_p(p, f"{effect_id}.release", default=120.0))
        hold_ms = max(0.0, float(_p(p, f"{effect_id}.hold", default=0.0)))
        hyst_db = max(0.0, float(_p(p, f"{effect_id}.hysteresis", default=0.0)))
        env = _envelope_follower(np.mean(np.abs(arr), axis=0), sr, att, rel)
        if hold_ms > 0.5:
            hold_n = max(1, int(round(hold_ms * 0.001 * sr)))
            env = maximum_filter1d(env, size=hold_n, origin=(hold_n - 1) // 2, mode="constant", cval=0.0)
        env_db = 20.0 * np.log10(np.maximum(env, 1e-12))
        eff_thresh = thresh - hyst_db * 0.5
        under = np.maximum(0.0, eff_thresh - env_db)
        atten_db = np.maximum(rng, -under * (ratio - 1.0))
        return (arr * (10.0 ** (atten_db / 20.0)).astype(np.float32)[None, :]).astype(np.float32), 0

    if effect_id == "transient":
        att_amt = float(_p(p, "transient.attack", default=0.0))
        sus_amt = float(_p(p, "transient.sustain", default=0.0))
        sens = max(0.1, float(_p(p, "transient.sensitivity", default=50.0)) / 50.0)
        fast = _envelope_follower(np.mean(np.abs(arr), axis=0), sr, 1.0, 15.0)
        slow = _envelope_follower(np.mean(np.abs(arr), axis=0), sr, 25.0, 180.0)
        diff = (fast - slow) * sens
        gain = np.clip(1.0 + (att_amt / 100.0) * np.maximum(0.0, diff) * 6.0 + (sus_amt / 100.0) * np.maximum(0.0, -diff) * 4.0, 0.25, 2.5).astype(np.float32)
        dw = float(_p(p, "transient.dryWet", default=100.0)) / 100.0
        output = np.float32(10.0 ** (float(_p(p, "transient.outputGain", default=0.0)) / 20.0))
        return (arr * ((1.0 - dw) + dw * gain[None, :]) * output).astype(np.float32), 0

    if effect_id == "sidechain":
        if sidechain_pcm is None:
            return arr.copy(), 0
        low, high = p["sidechain.highPass"], min(p["sidechain.lowPass"], 0.49 * sr)
        if low >= high:
            return arr.copy(), 0
        key = sosfilt(butter(2, [max(1, low), high], fs=sr, btype="bandpass", output="sos"),
                      _aligned_key(sidechain_pcm, arr), axis=1)
        thresh = float(_p(p, "sidechain.threshold", default=-22.0))
        ratio = max(1.0, float(_p(p, "sidechain.ratio", default=3.0)))
        att = float(_p(p, "sidechain.attack", default=5.0))
        rel = float(_p(p, "sidechain.release", default=120.0))
        return _compress_array(arr, sr, thresh, ratio, att, rel, key=key, max_gr_db=p["sidechain.range"],
                               lookahead_ms=p["sidechain.lookahead"]), 0

    if effect_id == "gain_rider":
        max_rng = abs(float(_p(p, "gain_rider.range", default=4.0)))
        smooth_ms = float(_p(p, "gain_rider.smoothing", default=250.0))
        env = _envelope_follower(np.mean(np.abs(arr), axis=0), sr, smooth_ms * 0.5, smooth_ms)
        env_db = 20.0 * np.log10(np.maximum(env, 1e-12))
        active = env_db > -50.0
        target = float(np.median(env_db[active])) if np.any(active) else -20.0
        delta = np.clip(target - env_db, -max_rng, max_rng)
        delta[~active] = 0.0
        return (arr * (10.0 ** (delta / 20.0)).astype(np.float32)[None, :]).astype(np.float32), 0

    if effect_id == "noise_reduction":
        if arr.shape[1] < 4:
            return arr.copy(), 0
        if (("noise_reduction.reduction" not in controls and p["noise_reduction.reduction"] < 1e-3)
                or ("noise_reduction.strength" not in controls and p["noise_reduction.strength"]/100 < 1e-3)):
            return arr.copy(), 0
        profile_start,profile_end=0,arr.shape[1]
        if p["noise_reduction.profile"] == "selection":
            if raw_params.get("noise_reduction.region") is None:raise ValueError("effect.regionSelectionRequired")
            profile_start,profile_end=processing_region(arr.shape[1],raw_params,perms,"noise_reduction")
            if profile_end-profile_start<64:raise ValueError("effect.regionSelectionRequired")
        # Learn from the selected noise-only interval, apply to the full target.
        nperseg = min(1024, arr.shape[1],profile_end-profile_start)
        out = np.empty_like(arr)
        for ch in range(arr.shape[0]):
            _, times, Z = stft(arr[ch], fs=sr, nperseg=nperseg, noverlap=nperseg // 2)
            positions = np.rint(times*sr).astype(np.int64)
            red_db = control("noise_reduction.reduction", positions)
            strength = control("noise_reduction.strength", positions)/100
            smooth_pct = np.clip(control("noise_reduction.smoothing", positions), 0, 100)/100
            floor_lin = 10.0 ** (-red_db / 20.0)
            mag = np.abs(Z)
            if p["noise_reduction.profile"] == "selection":
                _,_,profile=stft(arr[ch,profile_start:profile_end],fs=sr,nperseg=nperseg,noverlap=nperseg//2)
                noise_est=np.percentile(abs(profile),50,axis=1,keepdims=True)
            else:
                noise_est = np.percentile(mag, 15, axis=1, keepdims=True)
            gain = np.clip(1.0 - strength * (noise_est / np.maximum(mag, 1e-12)), floor_lin, 1.0)
            if np.any(smooth_pct > 0.05) and gain.shape[1] > 2:
                a_sm = np.broadcast_to(0.85 * smooth_pct, (gain.shape[1],))
                for ti in range(1, gain.shape[1]):
                    coefficient = float(a_sm[ti]) if a_sm[ti] > 0.85*0.05 else 0
                    gain[:, ti] = coefficient * gain[:, ti - 1] + (1.0 - coefficient) * gain[:, ti]
            _, y = istft(Z * gain, fs=sr, nperseg=nperseg, noverlap=nperseg // 2)
            out[ch] = y[: arr.shape[1]].astype(np.float32)
        return out, 0

    if effect_id == "dehum":
        f0 = float(_p(p, "dehum.frequency", default=50.0))
        hum_mode = p["dehum.mode"]
        if hum_mode in ("50", "60"):
            f0 = float(hum_mode)
        elif hum_mode == "auto" and arr.shape[1] >= sr // 5 and (
                "dehum.mode" in raw_params or "dehum.frequency" not in raw_params):
            sample = arr[:, :sr * 2]
            spectrum = np.sum(abs(np.fft.rfft(sample * np.hanning(sample.shape[1]))), axis=0)
            f0 = max((50, 60), key=lambda hz: spectrum[round(hz * sample.shape[1] / sr)])
        q = float(_p(p, "dehum.q", default=20.0))
        n_harm = int(max(0, min(8, _p(p, "dehum.harmonics", default=3))))
        reduction = max(0, float(_p(p, "dehum.range", default=12)))
        if reduction == 0:
            return arr.copy(), 0
        wet = 1 - 10 ** (-reduction / 20)
        out = arr.astype(np.float64)
        for h in range(1, n_harm + 1):
            fh = f0 * h
            if fh < 0.45 * sr:
                b, a = iirnotch(fh, q, fs=sr)
                filtered = lfilter(b, a, out, axis=1)
                out = out * (1 - wet) + filtered * wet
        return out.astype(np.float32), 0

    if effect_id in ("declick", "decrackle"):
        from .transient_analysis import click_spans
        sensitivity = float(_p(p, f"{effect_id}.sensitivity", default=50.0)) / 100.0
        amount = float(_p(p, f"{effect_id}.amount", default=50.0)) / 100.0
        maximum_ms = float(_p(p, f"{effect_id}.maxDuration", default=5.0))
        if amount <= 0.0:
            return arr.copy(), 0
        out = arr.copy()
        for channel in range(arr.shape[0]):
            for start, end in click_spans(arr[channel], sr, maximum_ms, threshold_mad=12.0 - 8.0 * sensitivity):
                repaired = np.linspace(float(arr[channel, start - 1]), float(arr[channel, end]), end - start + 2)[1:-1]
                out[channel, start:end] = (1.0 - amount) * arr[channel, start:end] + amount * repaired
        return out, 0

    if effect_id == "declip":
        if bool(_p(p, "declip.detectOnly", default=False)):
            return arr.copy(), 0
        thresh = 10.0 ** (float(_p(p, "declip.threshold", default=-0.1)) / 20.0)
        strength = float(_p(p, "declip.strength", default=70.0)) / 100.0
        headroom_db = float(_p(p, "declip.headroom", default=-1.0))
        if strength <= 0.0:
            return arr.copy(), 0
        out = arr.copy().astype(np.float64)
        repaired = False
        for ch in range(out.shape[0]):
            x = out[ch]
            clipped = np.abs(x) >= thresh
            if not np.any(clipped):
                continue
            # Find contiguous clipped runs and reconstruct peaks via cubic spline from clean neighbors
            idx = 0
            n = len(x)
            while idx < n:
                if clipped[idx]:
                    start = idx
                    while idx < n and clipped[idx]:
                        idx += 1
                    end = idx
                    if start >= 3 and end <= n - 3 and (end - start) <= 64:
                        xs = np.array([start - 3, start - 2, start - 1, end, end + 1, end + 2], dtype=np.float64)
                        ys = x[xs.astype(int)]
                        cs = CubicSpline(xs, ys)
                        recon = cs(np.arange(start, end, dtype=np.float64))
                        x[start:end] = (1.0 - strength) * x[start:end] + strength * recon
                        repaired = True
                else:
                    idx += 1
        # Apply headroom normalization if reconstruction exceeded 1.0
        peak = float(np.max(np.abs(out)))
        ceil = 10.0 ** (-abs(headroom_db) / 20.0)
        if repaired and peak > ceil:
            out *= ceil / peak
        return out.astype(np.float32), 0

    if effect_id == "dc_offset":
        fc = max(1.0, min(15.0, float(_p(p, "dc_offset.cutoff", default=15.0))))
        sos = butter(2, fc / (0.5 * sr), btype="highpass", output="sos")
        return sosfilt(sos, arr, axis=1).astype(np.float32), 0

    if effect_id == "deplosive":
        rng_db = -abs(float(_p(p, "deplosive.range", default=6.0)))
        sos_lp = butter(2, 120.0 / (0.5 * sr), btype="lowpass", output="sos")
        lows = sosfilt(sos_lp, arr, axis=1).astype(np.float32)
        env = _envelope_follower(np.mean(np.abs(lows), axis=0), sr, p["deplosive.attack"], p["deplosive.release"])
        env_db = 20.0 * np.log10(np.maximum(env, 1e-12))
        threshold = -18.0 - (p["deplosive.sensitivity"] - 50) * 0.36
        red = np.clip(threshold - env_db, rng_db, 0.0)
        gain = (10.0 ** (red / 20.0)).astype(np.float32)
        return ((arr - lows) + lows * gain[None, :]).astype(np.float32), 0

    if effect_id == "breath":
        if "breath.amount" not in controls and p["breath.amount"]/100 < 1e-3:
            return arr.copy(), 0
        # Attenuate quiet high-frequency breath passages (-45..-24 dBFS, high HF/LF ratio)
        sos_hp = butter(2, 1800.0 / (0.5 * sr), btype="highpass", output="sos")
        hf = sosfilt(sos_hp, arr, axis=1).astype(np.float32)
        env_tot = _envelope_follower(np.mean(np.abs(arr), axis=0), sr, 10.0, 60.0)
        env_hf = _envelope_follower(np.mean(np.abs(hf), axis=0), sr, 10.0, 60.0)
        tot_db = 20.0 * np.log10(np.maximum(env_tot, 1e-12))
        hf_ratio = env_hf / np.maximum(env_tot, 1e-9)
        is_breath = (tot_db > -50.0) & (tot_db < -22.0) & (hf_ratio > 0.45)
        start,end=processing_region(arr.shape[1],raw_params,perms,"breath")
        attenuation=np.zeros(arr.shape[1],dtype=np.float32)
        # Generate sample controls one at a time and reuse their product buffer.
        amount = np.asarray(control("breath.amount"), dtype=np.float32)/100
        reduction = np.asarray(np.asarray(control("breath.range"), dtype=np.float32)*amount,
                               dtype=np.float32)
        reduction *= np.float32(-1/20)
        np.power(10., reduction, out=reduction)
        np.subtract(np.float32(1), reduction, out=reduction)
        attenuation[start:end]=is_breath[start:end]*np.broadcast_to(reduction, (arr.shape[1],))[start:end]
        del amount, reduction
        depth=_envelope_follower(attenuation,sr,10,50).astype(np.float32)
        depth[:start]=0;depth[end:]=0
        fade=min(round(.01*sr),max(0,(end-start)//2))
        if fade:
            depth[start:start+fade]*=np.linspace(0,1,fade);depth[end-fade:end]*=np.linspace(1,0,fade)
        return (arr*(1-depth[None,:])).astype(np.float32),0

    if effect_id == "dereverb":
        if arr.shape[1] < 4:
            return arr.copy(), 0
        strength = float(_p(p, "dereverb.strength", "amount", default=40.0)) / 100.0
        seconds = float(p["dereverb.decay"])
        if strength < 1e-3:
            return arr.copy(), 0
        # Spectral late-tail decay suppression
        nperseg = min(1024, arr.shape[1])
        out = np.empty_like(arr)
        for ch in range(arr.shape[0]):
            _, _, Z = stft(arr[ch], fs=sr, nperseg=nperseg, noverlap=nperseg // 2)
            mag = np.abs(Z)
            late = np.zeros_like(mag)
            decay = math.exp(-(nperseg - nperseg // 2) / (sr * seconds))
            for t_i in range(1, mag.shape[1]):
                late[:, t_i] = decay * late[:, t_i - 1] + (1.0 - decay) * mag[:, t_i - 1]
            gain = np.clip(1.0 - strength * 0.65 * (late / np.maximum(mag, 1e-12)), 0.25, 1.0)
            _, y = istft(Z * gain, fs=sr, nperseg=nperseg, noverlap=nperseg // 2)
            out[ch] = y[: arr.shape[1]].astype(np.float32)
        return out, 0

    if effect_id == "pitch":
        if (not perms.get("pitch", False)
                or ("pitch.strength" not in controls and float(p["pitch.strength"])<=0)
                or ("pitch.maxShift" not in controls and float(p["pitch.maxShift"])<=0)):
            return arr.copy(),0
        start,end=processing_region(arr.shape[1],raw_params,perms,"pitch")
        if end-start<64:return arr.copy(),0
        from .pitch_time import correction_map, stretch
        frames,shifts=correction_map(arr[:,start:end],sr,p,
            controls={key: (lambda frames, key=key: control(key, frames+start)) for key in controls})
        if not np.any(abs(shifts)>.005):return arr.copy(),0
        corrected=stretch(arr[:,start:end],sr,pitch_map=(frames,shifts),preserve_formant=bool(p["pitch.preserveFormant"]))
        fade=min(round(.01*sr),(end-start)//2)
        weight=np.ones(end-start,dtype=np.float32)
        if fade:
            weight[:fade]=np.linspace(0,1,fade);weight[-fade:]=np.linspace(1,0,fade)
        out=arr.copy();out[:,start:end]+=weight[None,:]*(corrected-arr[:,start:end])
        return out,0

    if effect_id == "timing":
        n = arr.shape[1]
        segment = timing_segment(n, raw_params, perms)
        if segment is None:
            return arr.copy(), 0
        s_idx, e_idx, new_seg_n, stretch = segment
        from .pitch_time import stretch as stretch_pcm
        seg_out=stretch_pcm(arr[:,s_idx:e_idx],sr,stretch,preserve_formant=bool(p["timing.preserveFormant"]))
        fade=min(round(.01*sr),seg_out.shape[1]//2,arr[:,s_idx:e_idx].shape[1]//2)
        if fade:
            weight=np.linspace(0,1,fade,dtype=np.float32)
            seg_out[:,:fade]=arr[:,s_idx:s_idx+fade]*(1-weight)+seg_out[:,:fade]*weight
            seg_out[:,-fade:]=seg_out[:,-fade:]*(1-weight)+arr[:,e_idx-fade:e_idx]*weight
        if s_idx == 0 and e_idx == n:
            return seg_out, 0
        return np.concatenate([arr[:, :s_idx], seg_out, arr[:, e_idx:]], axis=1).astype(np.float32), 0

    if effect_id == "offset_phase":
        out = arr.copy()
        polarity = _p(p, "offset_phase.polarity", default="normal")
        if polarity == "invert_all":
            out = -out
        elif polarity == "invert_left":
            out[0] = -out[0]
        elif polarity == "invert_right" and out.shape[0] > 1:
            out[1] = -out[1]
        shift = int(_p(p, "offset_phase.offsetFrames", "offset_samples", default=0))
        if p.get("offset_phase.autoAlign",False):
            if sidechain_pcm is None:raise ValueError("effect.sourceUnavailable")
            from .analyzer import gcc_phat_delay_samples
            key=_aligned_key(sidechain_pcm,arr)
            a=np.mean(arr,axis=0);b=np.mean(key,axis=0)
            size=min(len(a),sr*2);shifts=[]
            for begin in sorted(set([0,max(0,(len(a)-size)//2),max(0,len(a)-size)])):
                aa=a[begin:begin+size];bb=b[begin:begin+size]
                if size<64 or min(np.linalg.norm(aa),np.linalg.norm(bb))<1e-6:continue
                lag=gcc_phat_delay_samples(aa,bb,min(96000,sr//10,size//2))
                x,y=(aa[lag:],bb[:size-lag]) if lag>=0 else (aa[:size+lag],bb[-lag:])
                score=abs(float(np.dot(x,y)))/max(1e-12,float(np.linalg.norm(x)*np.linalg.norm(y)))
                if score>=.6:shifts.append(lag)
            if not shifts or max(shifts)-min(shifts)>1:raise ValueError("effect.alignmentUncertain")
            shift-=int(round(float(np.median(shifts))))
            shift=int(np.clip(shift,-96000,96000))
        if shift != 0:
            delayed = np.zeros_like(out)
            if 0 < shift < out.shape[1]:
                delayed[:, shift:] = out[:, :-shift]
            elif -out.shape[1] < shift < 0:
                delayed[:, :shift] = out[:, -shift:]
            out = delayed
        return out.astype(np.float32), 0

    if effect_id == "saturation":
        drive = float(_p(p, "saturation.drive", default=0.0))
        dw_raw = float(_p(p, "saturation.dryWet", "mix", default=100.0))
        dw = dw_raw / 100.0
        output = np.float32(10.0 ** (float(_p(p, "saturation.outputGain", default=0.0)) / 20.0))
        sat_mode = str(_p(p, "saturation.mode", default="tape")).lower()
        if sat_mode == "clean" or drive <= 1e-4 or dw <= 1e-4:
            return (arr * output).astype(np.float32), 0
        factor = int(p["saturation.oversampling"])
        if factor not in (1, 2, 4, 8):
            raise ValueError("saturation.invalidOversampling")
        up = resample_poly(arr, factor, 1, axis=1)
        k = 1.0 + drive * 0.08
        if sat_mode == "tube":
            wet_up = np.tanh(up * k + 0.12 * (up ** 2)) / math.tanh(k)
        elif sat_mode in ("transistor", "hard"):
            wet_up = (2.0 / math.pi) * np.arctan(up * k * 1.4)
        elif sat_mode in ("soft_clip", "soft"):
            wet_up = (up * k) / (1.0 + np.abs(up * k))
        elif sat_mode == "exciter":
            # Add high-band harmonics inside the same oversampling path.
            high = sosfilt(butter(2, min(3000.0, sr * 0.2), btype="highpass", fs=sr * factor, output="sos"), up, axis=1)
            wet_up = up + (np.tanh(high * k) - high * k) / k
        else:
            wet_up = np.tanh(up * k) / math.tanh(k)
        wet = resample_poly(wet_up, 1, factor, axis=1)[:, : arr.shape[1]].astype(np.float32)
        if bool(_p(p, "saturation.gainMatch", default=True)):
            rms_in = float(np.sqrt(np.mean(arr ** 2))) + 1e-9
            rms_w = float(np.sqrt(np.mean(wet ** 2))) + 1e-9
            wet = (wet * np.float32(rms_in / rms_w)).astype(np.float32)
        return ((dw * wet + (1.0 - dw) * arr) * output).astype(np.float32), 0

    if effect_id in ("reverb", "delay"):
        return apply_time_effect(effect_id, arr, sr, raw_params, sidechain_pcm=sidechain_pcm), 0

    if effect_id == "stereo":
        if arr.shape[0] < 2:
            return arr.copy(), 0
        w_raw = float(_p(p, "stereo.width", "width_pct", "width", default=100.0))
        width = w_raw / 100.0
        pan = float(np.clip(_p(p, "stereo.balance", "pan", default=0.0), -1.0, 1.0))
        mid_gain = np.float32(10.0 ** (float(_p(p, "stereo.midGain", default=0.0)) / 20.0))
        side_gain = np.float32(10.0 ** (float(_p(p, "stereo.sideGain", default=0.0)) / 20.0))
        mid = 0.5 * (arr[0] + arr[1]) * mid_gain
        side = 0.5 * (arr[0] - arr[1]) * np.float32(width) * side_gain
        if bool(_p(p, "stereo.monoBass", default=False)):
            fc = max(40.0, min(300.0, float(_p(p, "stereo.bassCutoff", default=120.0))))
            sos_hp = butter(2, fc / (0.5 * sr), btype="highpass", output="sos")
            side = sosfilt(sos_hp, side).astype(np.float32)
        out = np.vstack([mid + side, mid - side]).astype(np.float32)
        if abs(pan) > 1e-5:
            out = pan_and_gain(out, 0, pan)
        return out, 0

    if effect_id == "loudness":
        from .analyzer import measure_loudness_bs1770
        measured = measure_loudness_bs1770(arr, sr)["integratedLUFS"]
        if measured is None:
            return arr.copy(), 0
        target = float(_p(p, "loudness.targetLUFS", default=-14.0))
        return (arr * np.float32(10.0 ** ((target - measured) / 20.0))).astype(np.float32), 0

    if effect_id == "reference":
        if sidechain_pcm is None or not _p(p, "reference.referenceId", default=None):
            return arr.copy(), 0
        from .mastering import compute_reference_similarity
        max_corr = float(_p(p, "reference.maxCorrection", default=3.0))
        if bool(_p(p, "reference.preserveDynamics", default=True)):
            max_corr = min(max_corr, 3.0)
        reference = compute_reference_similarity(arr, sidechain_pcm, sr,
            max_broad_eq_db=max_corr,
            strength=float(_p(p, "reference.strength", default=100.0)))
        out = arr.copy()
        if reference["compatible"]:
            for band in reference["matchBands"]:
                out, _ = apply_effect("parametric_eq", out, sr, band)
        return out, 0

    if effect_id == "limiter":
        ceil_db = float(_p(p, "limiter.ceiling", "ceiling_db", "ceiling", default=-1.0))
        in_gain = float(_p(p, "limiter.inputGain", "input_gain_db", default=0.0))
        la_ms = float(_p(p, "limiter.lookahead", "lookahead_ms", default=2.0))
        rel_ms = float(_p(p, "limiter.release", "release_ms", default=50.0))
        os_raw = _p(p, "limiter.oversampling", default=1)
        os_val = int(str(os_raw).lower().replace("x", "")) if str(os_raw).lower().replace("x", "").isdigit() else 1
        adapt = bool(_p(p, "limiter.adaptiveRelease", default=False))
        limited, _ = _lookahead_limiter(arr, sr, ceil_db, input_gain_db=in_gain, lookahead_ms=la_ms,
                                        release_ms=rel_ms, oversampling=os_val, adaptive_release=adapt,
                                        max_gr_db=p["limiter.range"])
        return limited, 0

    raise ValueError(f"Unknown DSP effect group: {effect_id}")
