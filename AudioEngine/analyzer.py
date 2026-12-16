"""Audio feature extraction & BS.1770 / True Peak metering (`INT-02`, `01_EXECUTION_RULES.md` §1)."""

from __future__ import annotations

import math
from typing import Any

import numpy as np
import pyloudnorm as pyln
from scipy.signal import resample_poly, stft

from .transient_analysis import click_spans


def _erb_filterbank_edges(n_bands: int = 24, f_min: float = 40.0, f_max: float = 10800.0) -> np.ndarray:
    def hz_to_erb(f: float) -> float:
        return 21.4 * math.log10(4.37e-3 * f + 1.0)

    def erb_to_hz(e: float) -> float:
        return (10.0 ** (e / 21.4) - 1.0) / 4.37e-3

    erbs = np.linspace(hz_to_erb(f_min), hz_to_erb(f_max), n_bands + 1)
    return np.array([erb_to_hz(float(e)) for e in erbs], dtype=np.float64)


ERB_EDGES_HZ = _erb_filterbank_edges()


def measure_true_peak_dbtp(pcm: np.ndarray, sr: int, oversample: int = 4) -> float:
    """Measure inter-sample True Peak via 4x polyphase oversampling."""
    if pcm.size == 0:
        return -120.0
    arr = pcm if pcm.ndim == 2 else pcm[None, :]
    up = resample_poly(arr, oversample, 1, axis=1)
    peak = float(max(up.max(), -up.min()))
    return float(20.0 * math.log10(max(peak, 1e-12)))


def measure_loudness_bs1770(pcm: np.ndarray, sr: int) -> dict[str, Any]:
    """BS.1770-4 integrated LUFS, momentary/short-term max, and LRA. Returns `null` on silence."""
    if pcm.size == 0 or float(np.max(np.abs(pcm))) < 1e-10:
        return {"integratedLUFS": None, "reason": "silence", "shortTermMaxLUFS": None, "lraLU": None}

    arr = pcm.T if pcm.ndim == 2 else pcm[:, None]
    if arr.shape[0] < int(0.4 * sr):
        # Too short for BS.1770 gated integrated (<400ms)
        rms = float(np.sqrt(np.mean(arr ** 2)))
        return {
            "integratedLUFS": None,
            "reason": "clip_shorter_than_400ms",
            "rmsDB": float(20.0 * math.log10(max(rms, 1e-12))),
            "shortTermMaxLUFS": None,
            "lraLU": None,
        }

    meter = pyln.Meter(sr)
    integrated = float(meter.integrated_loudness(arr))
    if not math.isfinite(integrated):
        return {"integratedLUFS": None, "reason": "gated_silence", "shortTermMaxLUFS": None, "lraLU": None}

    # Ungated short-term energy, not integrated loudness per window.
    st_max = lra = None
    if len(arr) >= 3 * sr:
        hop = max(1, round(sr / 10))
        energy = np.zeros(len(arr), dtype=np.float64)
        for channel in arr.T:
            weighted = channel.astype(np.float64)
            for stage in meter._filters.values():
                weighted = stage.apply_filter(weighted)
            energy += weighted * weighted
        cumulative = np.concatenate(([0.0], np.cumsum(energy)))
        powers = (cumulative[3 * sr::hop] - cumulative[:-3 * sr:hop]) / (3 * sr)
        absolute = powers[powers >= 10 ** ((-70 + 0.691) / 10)]
        if absolute.size:
            st_max = float(-0.691 + 10 * np.log10(absolute.max()))
            gated = absolute[absolute >= absolute.mean() * 0.01]
            if gated.size >= 3:
                low, high = np.percentile(10 * np.log10(gated), [10, 95], method="nearest")
                lra = float(high - low)

    return {
        "integratedLUFS": integrated,
        "reason": None,
        "shortTermMaxLUFS": st_max,
        "lraLU": lra,
    }


def extract_features(pcm: np.ndarray, sr: int, scope_id: str = "track") -> dict[str, Any]:
    """Compute V5 FeatureSet strictly per `01_EXECUTION_RULES.md` §1."""
    return _extract_features(pcm, sr, scope_id)


def _extract_features(pcm: np.ndarray, sr: int, scope_id: str, *, _decision_only=False) -> dict[str, Any]:
    arr = (pcm if pcm.ndim == 2 else pcm[None, :]).astype(np.float32, copy=not _decision_only)
    mono = np.mean(arr, axis=0)
    n_frames = arr.shape[1]
    if n_frames == 0:
        raise ValueError("analysis.emptyAudio")

    # Interim mixer decisions and scores consume neither oversampled peaks nor
    # BS.1770. Published analysis and QC still require both measurements.
    true_peak_dbtp = None if _decision_only else measure_true_peak_dbtp(arr, sr)
    sample_peak = float(np.max(np.abs(arr))) if arr.size else 0.0
    sample_peak_db = float(20.0 * math.log10(max(sample_peak, 1e-12)))
    rms_val = float(np.sqrt(np.mean(arr ** 2, dtype=np.float64)))
    rms_db = float(20.0 * math.log10(max(rms_val, 1e-12)))
    crest_db = float(sample_peak_db - rms_db)
    dc_offset = float(max(np.mean(arr, axis=1, dtype=np.float64), key=abs))

    correlation = 1.0
    mono_loss_db = 0.0
    stereo_measured = arr.shape[0] >= 2 and float(np.max(np.mean(arr[:2] ** 2, axis=1))) > 1e-18
    if stereo_measured:
        l_ch, r_ch = arr[0], arr[1]
        denom = float(np.sqrt(np.sum(l_ch ** 2) * np.sum(r_ch ** 2)))
        correlation = float(np.sum(l_ch * r_ch) / max(denom, 1e-12))
        lr_rms = float(np.sqrt(0.5 * (np.mean(l_ch ** 2) + np.mean(r_ch ** 2))))
        mid_rms = float(np.sqrt(np.mean((0.5 * (l_ch + r_ch)) ** 2)))
        mono_loss_db = float(20.0 * math.log10(max(lr_rms, 1e-12)) - 20.0 * math.log10(max(mid_rms, 1e-12)))

    # 24 kHz analysis stream for spectral & activity
    target_proxy_sr = 24000
    if sr != target_proxy_sr and mono.size > 32:
        g = math.gcd(target_proxy_sr, sr)
        proxy = resample_poly(mono, target_proxy_sr // g, sr // g).astype(np.float32)
    else:
        proxy = mono
        target_proxy_sr = sr

    # Activity mask (100ms RMS, 50ms hop)
    win_len = max(1, int(0.10 * target_proxy_sr))
    hop_len = max(1, int(0.05 * target_proxy_sr))
    frame_dbs: list[float] = []
    for s in range(0, max(1, len(proxy) - win_len + 1), hop_len):
        seg = proxy[s : s + win_len]
        e = float(np.sqrt(np.mean(seg ** 2)))
        frame_dbs.append(float(20.0 * math.log10(max(e, 1e-12))))
    non_silent = [d for d in frame_dbs if d > -90.0]
    if non_silent:
        p10 = float(np.percentile(non_silent, 10))
        p90 = float(np.percentile(non_silent, 90))
        act_thresh = max(-65.0, min(p10 + 10.0, p90 - 12.0))
        active_mask = [d > act_thresh for d in frame_dbs]
        active_rms_spread_db = float(p90 - p10)
    else:
        active_mask = [False] * len(frame_dbs)
        active_rms_spread_db = 0.0

    # STFT Hann 2048 hop 512 on 24 kHz proxy -> 24 ERB bands
    nperseg = min(2048, max(1, len(proxy)))
    freqs, _, Zxx = stft(proxy, fs=target_proxy_sr, window="hann", nperseg=nperseg, noverlap=nperseg // 4 * 3)
    power = np.abs(Zxx) ** 2
    edges = _erb_filterbank_edges(24, 40.0, min(16000.0, 0.45 * target_proxy_sr))
    erb_db: list[float] = []
    for i in range(24):
        mask = (freqs >= edges[i]) & (freqs < edges[i + 1])
        if np.any(mask):
            band_p = float(np.median(np.mean(power[mask, :], axis=0)))
            erb_db.append(float(10.0 * math.log10(band_p + 1e-12)))
        else:
            erb_db.append(-120.0)

    if _decision_only and scope_id == "candidate":
        # These are the complete inputs to score_mix_candidate, not QC.
        return {"erb24DB": erb_db, "crestDB": crest_db,
                "correlation": correlation, "monoLossDB": mono_loss_db}

    # Sibilance (4-10 kHz ratio vs total)
    sib_mask = (freqs >= 4000.0) & (freqs <= 10000.0)
    total_e = float(np.mean(power) + 1e-12)
    sib_e = float(np.mean(power[sib_mask, :]) + 1e-12) if np.any(sib_mask) else 1e-12
    sibilance_ratio_db = float(10.0 * math.log10(sib_e / total_e))

    # Hum requires persistent narrow peaks in inactive material. A broadband/global
    # spectral median can mislabel leakage from a clean musical tone as mains hum.
    inactive_samples = np.zeros(len(proxy), dtype=bool)
    for index, active in enumerate(active_mask):
        if not active:
            start = index * hop_len
            inactive_samples[start:min(len(proxy), start + win_len)] = True
    hum_candidates = []
    hum_excess_db = None
    hum_window = max(1, int(target_proxy_sr * 0.5))
    hum_hop = max(1, int(target_proxy_sr * 0.1))
    prefix = np.concatenate(([0], np.cumsum(inactive_samples, dtype=np.int64)))
    starts = [start for start in range(0, len(proxy) - hum_window + 1, hum_hop)
              if prefix[start + hum_window] - prefix[start] == hum_window]
    if starts:
        covered = 0
        last_end = -1
        for start in starts:
            end = start + hum_window
            covered += max(0, end - max(start, last_end))
            last_end = end
        hum_freqs = np.fft.rfftfreq(hum_window, 1 / target_proxy_sr)
        evidence = {(base, harmonic): [] for base in (50, 60) for harmonic in range(1, 7)}
        hann = np.hanning(hum_window)
        for start in starts:
            spectrum = np.abs(np.fft.rfft(proxy[start:start + hum_window] * hann)) ** 2
            floor = max(1e-24, float(np.mean(spectrum)) * 1e-5)
            for (base, harmonic), values in evidence.items():
                frequency = base * harmonic
                center = np.abs(hum_freqs - frequency) <= 2
                neighbors = (np.abs(hum_freqs - frequency) >= 8) & (np.abs(hum_freqs - frequency) <= 20)
                peak = float(np.max(spectrum[center]))
                local = max(floor, float(np.median(spectrum[neighbors])))
                values.append(float(10 * np.log10(max(peak, floor) / local)))
        for base in (50, 60):
            detected = [harmonic for harmonic in range(1, 7)
                        if np.mean(np.asarray(evidence[base, harmonic]) > 8) > 0.7]
            # Keep only a measured contiguous prefix: the existing dehum parameter
            # denotes a harmonic count, so it must not notch unmeasured intermediate notes.
            count = 0
            while count + 1 in detected:
                count += 1
            if count:
                excess = float(np.median(evidence[base, 1]))
                hum_candidates.append({"frequencyHz":base, "harmonics":count, "excessDB":excess,
                                       "inactiveCoverageSec":covered / target_proxy_sr,
                                       "persistence":float(np.mean(np.asarray(evidence[base, 1]) > 8)),
                                       "method":"inactive_local_fft_0.5s_v1"})
        if hum_candidates:
            hum_excess_db = max(candidate["excessDB"] for candidate in hum_candidates)

    # Clipping detection (consecutive >=3 near full-scale >= 0.999)
    abs_arr = np.abs(arr)
    near_fs = abs_arr >= 0.999
    clip_runs = int(np.sum(near_fs[:, :-2] & near_fs[:, 1:-1] & near_fs[:, 2:])) if arr.shape[1] >= 3 else 0

    # Noise-only evidence requires enough inactive, broadband, stable material.
    noise_mask = np.zeros(len(proxy), dtype=bool)
    for index, active in enumerate(active_mask):
        if not active:
            start = index * hop_len
            noise_mask[start:min(len(proxy), start + win_len)] = True
    noise_duration = float(np.count_nonzero(noise_mask)) / target_proxy_sr
    noise_floor = None
    snr_db = None
    if noise_duration >= 0.5:
        noise_proxy = proxy[noise_mask]
        _, _, noise_spectrum = stft(noise_proxy, fs=target_proxy_sr, nperseg=1024, noverlap=512)
        noise_power = np.mean(np.abs(noise_spectrum) ** 2, axis=1)
        floor = max(float(np.mean(noise_power)) * 1e-10, 1e-24)
        flatness = float(np.exp(np.mean(np.log(noise_power + floor))) / (np.mean(noise_power) + floor))
        inactive_db = [level for level, active in zip(frame_dbs, active_mask) if not active]
        stable = len(inactive_db) > 1 and float(np.std(inactive_db)) <= 3.0
        if flatness >= 0.3 and stable:
            # Measure dBFS/SNR on the original bandwidth, not the low-pass proxy.
            source_mask = noise_mask[np.minimum((np.arange(n_frames) * len(proxy) // n_frames), len(proxy) - 1)]
            noise_rms = float(np.sqrt(np.mean(arr[:, source_mask] ** 2)))
            noise_floor = float(20 * math.log10(max(noise_rms, 1e-12)))
            if np.any(~source_mask):
                program_power = float(np.mean(arr[:, ~source_mask] ** 2))
                signal_power = max(program_power - noise_rms ** 2, 1e-24)
                snr_db = float(10 * math.log10(signal_power) - noise_floor)
    if _decision_only:
        del abs_arr, near_fs, mono, proxy, prefix, noise_mask, inactive_samples, Zxx, power
    click_events: set[tuple[int, int]] = set()
    for channel in arr:
        click_events.update(click_spans(channel, sr))

    loudness = None if _decision_only else measure_loudness_bs1770(arr, sr)

    return {
        "methodVersion": "v5.1",
        "scopeId": scope_id,
        "sampleRate": sr,
        "channels": int(arr.shape[0]),
        "frames": int(n_frames),
        "samplePeakDBFS": sample_peak_db,
        "truePeakDBTP": true_peak_dbtp,
        "rmsDBFS": rms_db,
        "crestDB": crest_db,
        "dcOffset": dc_offset,
        "correlation": correlation,
        "stereoMeasured": stereo_measured,
        "monoLossDB": mono_loss_db,
        "activeFraction": float(sum(active_mask) / max(1, len(active_mask))),
        "activeRMSSpreadDB": active_rms_spread_db,
        "erb24DB": erb_db,
        "sibilanceRatioDB": sibilance_ratio_db,
        "humExcessDB": hum_excess_db,
        "humCandidates": hum_candidates,
        "clipPlateaus": clip_runs,
        "noiseFloorDBFS": noise_floor,
        "noiseOnlyDurationSec": noise_duration if noise_floor is not None else 0.0,
        "snrDB": snr_db,
        "clickCount": len(click_events),
        "loudness": loudness,
    }


def select_representative_segments(pcm: np.ndarray, sr: int, max_segments: int = 5, seg_sec: float = 12.0) -> list[tuple[int, int]]:
    """Select up to 5 non-overlapping 12s representative segments (`01_EXECUTION_RULES.md` §1)."""
    n_frames = pcm.shape[1] if pcm.ndim == 2 else len(pcm)
    seg_frames = int(seg_sec * sr)
    if n_frames <= seg_frames:
        return [(0, n_frames)]
    step = max(seg_frames, (n_frames - seg_frames) // max(1, max_segments - 1))
    segments: list[tuple[int, int]] = []
    for i in range(max_segments):
        start = min(i * step, n_frames - seg_frames)
        if segments and start < segments[-1][0] + seg_frames // 2:
            continue
        segments.append((start, start + seg_frames))
    return segments


def gcc_phat_delay_samples(sig_a: np.ndarray, sig_b: np.ndarray, max_tau_samples: int = 2048) -> int:
    """Estimate sample delay between related tracks via GCC-PHAT."""
    n = int(2 ** math.ceil(math.log2(max(len(sig_a), len(sig_b)) * 2)))
    fa = np.fft.rfft(sig_a, n=n)
    fb = np.fft.rfft(sig_b, n=n)
    R = fa * np.conj(fb)
    denom = np.abs(R)
    R /= np.maximum(denom, 1e-12)
    cc = np.fft.irfft(R, n=n)
    max_shift = min(max_tau_samples, n // 2)
    cc_window = np.concatenate((cc[-max_shift:], cc[: max_shift + 1]))
    shift = int(np.argmax(np.abs(cc_window))) - max_shift
    return shift


analyze_audio = extract_features


def compute_lufs_and_tp(pcm: np.ndarray, sr: int) -> tuple[float, float]:
    """Return `(integrated_lufs_or_neg70, true_peak_dbtp)` convenience tuple."""
    loud = measure_loudness_bs1770(pcm, sr)
    lufs = loud["integratedLUFS"]
    if lufs is None:
        lufs = loud.get("rmsDB", -70.0)
    tp = measure_true_peak_dbtp(pcm, sr)
    return float(lufs), float(tp)
