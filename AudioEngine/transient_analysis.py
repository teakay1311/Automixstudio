"""Conservative impulse candidates shared by analysis and local click restoration."""
from __future__ import annotations
import numpy as np
from scipy.ndimage import uniform_filter1d


def click_spans(samples: np.ndarray, sr: int, max_duration_ms: float = 5.0, threshold_mad: float = 8.0) -> list[tuple[int, int]]:
    x = np.asarray(samples, dtype=np.float64)
    if len(x) < 4:
        return []
    diff = np.diff(x, prepend=x[0])
    mad = float(np.median(np.abs(diff - np.median(diff))))
    threshold = max(1e-4, threshold_mad * mad)
    max_frames = max(1, int(round(sr * max_duration_ms / 1000)))
    context = max(1, int(round(sr * 0.02)))
    # Smooth periodic transients have comparable neighboring derivative energy.
    # Restrict pairing to isolated edges before the more expensive context checks.
    local_rms = np.sqrt(np.maximum(0, uniform_filter1d(diff ** 2, size=2 * context + 1, mode="nearest")))
    candidates = np.flatnonzero(np.abs(diff) > np.maximum(threshold, 6 * local_rms))
    result = []
    index = 0
    while index + 1 < len(candidates):
        start = int(candidates[index])
        # A short excursion must have a closing edge, not just a musical attack.
        closing = index + 1
        while closing < len(candidates) and candidates[closing] - start <= max_frames:
            end = int(candidates[closing])
            if diff[start] * diff[end] < 0 and 0 < start < end < len(x) - 1:
                before = x[max(0, start - context):start]
                after = x[min(len(x), end + max_frames):min(len(x), end + max_frames + context)]
                if before.size and after.size:
                    before_energy = float(np.mean(before ** 2))
                    after_energy = float(np.mean(after ** 2))
                    baseline_delta = abs(float(np.median(before)) - float(np.median(after)))
                    baseline = 0.5 * (float(np.median(before)) + float(np.median(after)))
                    excursion = float(np.max(np.abs(x[start:end] - baseline)))
                    isolated = excursion > max(threshold, 4 * np.sqrt(max(before_energy, after_energy)))
                    if isolated and after_energy <= max(1e-8, before_energy * 4) and baseline_delta <= threshold:
                        result.append((start, end))
                        index = closing
                        break
            closing += 1
        index += 1
    return result
