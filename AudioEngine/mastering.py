"""Mastering Engine: 9 Registry Profiles, Reference Match EQ, Two-Pass Loudness & 6 LU Step-Down (`MST-01..04`)."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import numpy as np

from .analyzer import ERB_EDGES_HZ, analyze_audio, compute_lufs_and_tp
from .dsp import apply_effect, _compress_array, _lookahead_limiter

REPO_ROOT = Path(__file__).resolve().parent.parent
_REGISTRY_PROFILES = json.loads((REPO_ROOT / "registries/mastering_profiles.json").read_text(encoding="utf-8"))

# Per-profile tonal & loudness defaults aligned with `registries/mastering_profiles.json` (9 exact profiles)
_PROFILE_TUNING: dict[str, dict[str, float]] = {
    "balanced": {"targetLUFS": -14.0, "tpMaxDB": -1.0, "lowShelfDB": 0.6, "highShelfDB": 0.5, "compRatio": 2.0, "compThresh": -16.0},
    "warm": {"targetLUFS": -14.0, "tpMaxDB": -1.0, "lowShelfDB": 1.4, "highShelfDB": -0.6, "compRatio": 1.8, "compThresh": -16.0},
    "bright": {"targetLUFS": -14.0, "tpMaxDB": -1.0, "lowShelfDB": -0.3, "highShelfDB": 1.5, "compRatio": 2.0, "compThresh": -16.0},
    "punchy": {"targetLUFS": -12.0, "tpMaxDB": -1.0, "lowShelfDB": 1.0, "highShelfDB": 0.8, "compRatio": 2.6, "compThresh": -18.0},
    "wide": {"targetLUFS": -14.0, "tpMaxDB": -1.0, "lowShelfDB": 0.4, "highShelfDB": 0.5, "compRatio": 1.8, "compThresh": -16.0},
    "vocal_focus": {"targetLUFS": -14.0, "tpMaxDB": -1.0, "lowShelfDB": -0.5, "highShelfDB": 1.0, "compRatio": 2.2, "compThresh": -17.0},
    "natural": {"targetLUFS": -16.0, "tpMaxDB": -1.0, "lowShelfDB": 0.2, "highShelfDB": 0.2, "compRatio": 1.5, "compThresh": -14.0},
    "reference_match": {"targetLUFS": -14.0, "tpMaxDB": -1.0, "lowShelfDB": 0.0, "highShelfDB": 0.0, "compRatio": 2.0, "compThresh": -16.0},
    "custom": {"targetLUFS": -14.0, "tpMaxDB": -1.0, "lowShelfDB": 0.0, "highShelfDB": 0.0, "compRatio": 2.0, "compThresh": -16.0},
}

_LEGACY_ALIAS = {
    "streaming_balanced": "balanced",
    "streaming_punchy": "punchy",
    "club_loud": "punchy",
    "warm_analog": "warm",
    "podcast_voice": "vocal_focus",
    "broadcast_ebu": "natural",
    "acoustic_dynamic": "natural",
    "cinema_wide": "wide",
    "gentle_glue": "balanced",
}

MASTERING_PROFILES: dict[str, dict[str, Any]] = {
    k: {**_REGISTRY_PROFILES[k], **_PROFILE_TUNING[k]}
    for k in _REGISTRY_PROFILES
}


def compute_reference_similarity(
    mix_pcm: np.ndarray,
    ref_pcm: np.ndarray,
    sr: int,
    max_broad_eq_db: float = 3.0,
    strength: float = 100.0,
) -> dict[str, Any]:
    """Compute `0.7*cosine_sim(erb) + 0.3*(1 - |crestDiff|/12)` & bounded match EQ (`<= min(3, cap) * strength/100`)."""
    f_mix = analyze_audio(mix_pcm, sr)
    f_ref = analyze_audio(ref_pcm, sr)

    erb_m = np.asarray(f_mix["erb24DB"], dtype=np.float64)
    erb_r = np.asarray(f_ref["erb24DB"], dtype=np.float64)
    erb_m_n = erb_m - np.median(erb_m)
    erb_r_n = erb_r - np.median(erb_r)
    mix_energy, ref_energy = 10 ** (erb_m_n / 10), 10 ** (erb_r_n / 10)
    denom = np.linalg.norm(mix_energy) * np.linalg.norm(ref_energy)
    cos_sim_01 = float(np.clip(np.dot(mix_energy, ref_energy) / denom, 0, 1))

    crest_diff = abs(float(f_mix.get("crestDB", 10.0)) - float(f_ref.get("crestDB", 10.0)))
    crest_term = float(max(0.0, 1.0 - crest_diff / 12.0))
    sim = 0.7 * cos_sim_01 + 0.3 * crest_term

    cap = min(3.0, float(max_broad_eq_db))
    scale = float(np.clip(strength, 0, 100)) / 100
    centers = 0.5 * (ERB_EDGES_HZ[:-1] + ERB_EDGES_HZ[1:])
    padded = np.pad(erb_r_n - erb_m_n, 1, mode="edge")
    diff = np.median(np.lib.stride_tricks.sliding_window_view(padded, 3), axis=1)
    band_slices = [(0, 5), (5, 11), (11, 17), (17, 24)]
    match_bands: list[dict[str, float]] = []
    for lo, hi in band_slices:
        delta = float(np.clip(np.mean(diff[lo:hi]), -cap, cap)) * scale
        fc = float(np.mean(centers[lo:hi]))
        match_bands.append({
            "parametric_eq.frequency": round(fc, 1),
            "parametric_eq.gain": round(delta, 2),
            "parametric_eq.q": 1.0,
            "parametric_eq.filterType": "bell",
        })

    active_mix = mix_pcm.shape[-1] / sr * float(f_mix.get("activeFraction", 0.0))
    active_ref = ref_pcm.shape[-1] / sr * float(f_ref.get("activeFraction", 0.0))
    enough_active = min(active_mix, active_ref) >= 15.0
    return {
        "similarity": round(sim, 4),
        "compatible": sim >= 0.65 and enough_active,
        "warning": "reference.tooShort" if not enough_active else (None if sim >= 0.65 else "reference.lowCompatibility"),
        "cosineErb": round(cos_sim_01, 4),
        "crestDiffDB": round(crest_diff, 2),
        "matchBands": match_bands,
    }


def require_publishable_target(master: dict[str, Any], qc: dict[str, Any]) -> None:
    """Preview can audition a limited signal even when a delivery target is infeasible."""
    # QC measures the published PCM without rounding or the short-clip RMS fallback.
    if "tpMaxDB" in master and not qc["truePeakDBTP"] <= master["tpMaxDB"]:
        raise ValueError("mastering.invalidLimiterResult")
    actual = qc["integratedLUFS"]
    if actual is not None and not abs(actual - master["safeLoudnessTargetLUFS"]) <= 0.5:
        raise ValueError("mastering.loudnessUnreachable")


def master_audio(
    pcm: np.ndarray,
    sr: int,
    profile_name: str = "balanced",
    reference_pcm: np.ndarray | None = None,
    target_lufs_override: float | None = None,
    tp_max_override: float | None = None,
    reference_strength: float = 100.0,
    reference_max_correction: float = 3.0,
) -> dict[str, Any]:
    """Master stereo PCM with canonical DSP keys, 9 registry profiles, and two-pass loudness + 6 LU step-down."""
    norm_name = str(profile_name).strip().lower()
    canonical_profile = _LEGACY_ALIAS.get(norm_name, norm_name)
    if canonical_profile not in MASTERING_PROFILES:
        raise ValueError(f"Unknown mastering profile: {profile_name}")
    if not np.isfinite(reference_strength) or not 0 <= reference_strength <= 100:
        raise ValueError("reference.invalidStrength")
    prof = MASTERING_PROFILES[canonical_profile]
    cur = pcm.astype(np.float32) if pcm.ndim == 2 else np.vstack([pcm, pcm]).astype(np.float32)
    if cur.shape[0] == 1:
        cur = np.vstack([cur, cur])

    # 1. Profile tonal shaping + bus glue + stereo width using canonical registry keys
    cur, _ = apply_effect("parametric_eq", cur, sr, {
        "parametric_eq.frequency": 90.0,
        "parametric_eq.gain": float(np.clip(prof["lowShelfDB"], -prof["maxBroadEqDb"], prof["maxBroadEqDb"])),
        "parametric_eq.q": 0.7,
        "parametric_eq.filterType": "low_shelf",
    })
    cur, _ = apply_effect("parametric_eq", cur, sr, {
        "parametric_eq.frequency": 10000.0,
        "parametric_eq.gain": float(np.clip(prof["highShelfDB"], -prof["maxBroadEqDb"], prof["maxBroadEqDb"])),
        "parametric_eq.q": 0.7,
        "parametric_eq.filterType": "high_shelf",
    })
    cur = _compress_array(cur, sr, prof["compThresh"], prof["compRatio"], 20, 100,
                          makeup_db=0.5, knee_db=6, detector="rms", max_gr_db=prof["maxBusPeakGrDb"])
    cur, _ = apply_effect("stereo", cur, sr, {
        "stereo.width": float(prof.get("widthMaxPct", 105)),
        "stereo.balance": 0.0,
    })

    # 2. Optional reference match EQ (bounded by maxBroadEqDb)
    ref_info: dict[str, Any] | None = None
    if reference_pcm is not None and reference_strength > 0:
        if not np.isfinite(reference_max_correction) or not 0 <= reference_max_correction <= 6:
            raise ValueError("reference.invalidMaxCorrection")
        cap = min(float(prof.get("maxBroadEqDb", 3.0)), reference_max_correction)
        ref_info = compute_reference_similarity(cur, reference_pcm, sr, max_broad_eq_db=cap, strength=reference_strength)
        for band in ref_info["matchBands"] if ref_info["compatible"] else []:
            if abs(band["parametric_eq.gain"]) >= 0.25:
                cur, _ = apply_effect("parametric_eq", cur, sr, band)

    # 3. Two-pass loudness targeting + up to 6 LU (12 x 0.5 LU) safe step-down
    desired_lufs = float(target_lufs_override if target_lufs_override is not None else prof["targetLUFS"])
    tp_max = float(tp_max_override if tp_max_override is not None else prof["tpMaxDB"])

    lufs_pre, peak_pre = compute_lufs_and_tp(cur, sr)
    if not np.isfinite(lufs_pre):
        lufs_pre = -40.0

    current_target = desired_lufs
    stepped_down = False
    final_pcm = cur
    final_lufs = lufs_pre
    final_tp = -99.0

    cap = prof["maxLimiterPeakGrDb"]
    ceiling = tp_max - 0.1
    # Same 4x peak measurement as the limiter. Skip impossible gains before rendering.
    last_attempt = min(12, max(0, int((desired_lufs + 30) * 2)))
    for attempt in range(last_attempt + 1):
        # Recover a small part of the safety margin only at the final allowed target.
        if attempt == last_attempt:
            ceiling = tp_max - 0.03
        max_gain = ceiling + cap - peak_pre
        current_target = desired_lufs - 0.5 * attempt
        stepped_down = attempt > 0
        gain = min(current_target - lufs_pre, 24.0)
        if gain > max_gain and attempt < last_attempt:
            continue
        for pass_index in range(2):
            gain = min(gain, max_gain)
            gained = cur * np.float32(10 ** (gain / 20))
            final_pcm, reduction = _lookahead_limiter(gained, sr, ceiling, oversampling=4, adaptive_release=True)
            final_lufs, final_tp = compute_lufs_and_tp(final_pcm, sr)
            error = current_target - final_lufs
            if pass_index or abs(error) <= 0.25 or final_tp > tp_max or (error > 0 and gain >= max_gain):
                break
            gain = min(gain + float(np.clip(error, -6, 6)), 24.0)
        if not np.isfinite([final_lufs, final_tp, reduction]).all() or reduction > cap + 0.01:
            raise ValueError("mastering.invalidLimiterResult")
        if final_tp <= tp_max and (error <= 0.5 or lufs_pre <= -70):
            break

    if final_tp > tp_max:
        final_pcm = (final_pcm * 10.0 ** ((tp_max - 0.05 - final_tp) / 20.0)).astype(np.float32)
        final_lufs, final_tp = compute_lufs_and_tp(final_pcm, sr)

    if not np.isfinite([final_lufs, final_tp]).all():
        raise ValueError("mastering.invalidLimiterResult")

    return {
        "pcm": final_pcm,
        "sampleRate": sr,
        "profile": canonical_profile,
        "targetLUFS": desired_lufs,
        "achievedLUFS": round(float(final_lufs), 2),
        "truePeakDBTP": round(float(final_tp), 2),
        "tpMaxDB": tp_max,
        "steppedDown": stepped_down,
        "safeLoudnessTargetLUFS": current_target,
        "reference": ref_info,
    }
