"""Deterministic Smart Decision Engine (`INT-04`, `01_EXECUTION_RULES.md` §3 — 14 Detectors)."""

from __future__ import annotations

from typing import Any
from .analyzer import ERB_EDGES_HZ


def ramp(x: float, a: float, b: float) -> float:
    if b <= a:
        return 0.0
    return float(min(1.0, max(0.0, (x - a) / (b - a))))


def detect_issues_and_plan(
    track_id: str,
    role: str,
    features: dict[str, Any],
    permissions: dict[str, bool] | None = None,
    locks: set[str] | None = None,
    intensity: float = 50.0,
) -> dict[str, Any]:
    """Detect all 14 audio issue classes using canonical `dsp_parameters.json` keys."""
    perms = permissions or {}
    locked = locks or set()
    goal_mult = 0.5 + max(0.0, min(100.0, intensity)) / 100.0
    issues: list[dict[str, Any]] = []
    actions: list[dict[str, Any]] = []

    def score_action(priority: float, severity: float, confidence: float, benefit: float, risk: float = 0.25) -> float:
        p = min(1.0, max(0.0, priority * goal_mult))
        return float(p * severity * confidence * max(0.0, benefit - risk))

    # 1. DC Offset
    dc = abs(float(features.get("dcOffset", 0.0)))
    if dc > 0.001:
        sev = ramp(dc, 0.001, 0.02)
        issues.append({"type": "dc_offset", "severity": sev, "evidence": {"dcOffset": dc}})
        actions.append({"effect": "dc_offset", "target": track_id, "params": {"dc_offset.cutoff": 15.0}, "score": score_action(0.95, sev, 0.95, sev * 0.9)})

    # 2. Clipping
    clips = int(features.get("clipPlateaus", 0))
    if clips > 0:
        sev = ramp(float(clips), 1.0, 20.0)
        issues.append({"type": "clip", "severity": sev, "evidence": {"clipPlateaus": clips}})
        if "declip" not in locked:
            actions.append({"effect": "declip", "target": track_id, "params": {"declip.detectOnly": False, "declip.strength": round(50.0 + 40.0 * sev, 1), "declip.headroom": 1.0}, "score": score_action(1.0, sev, 0.95, sev * 0.9)})

    # 3. Hum 50/60 Hz
    candidates = [candidate for candidate in (features.get("humCandidates") or [])
                  if candidate.get("frequencyHz") in (50,60) and 1 <= candidate.get("harmonics",0) <= 6
                  and candidate.get("inactiveCoverageSec",0) >= 0.5 and candidate.get("persistence",0) > 0.7]
    hum = max(candidates, key=lambda candidate: candidate["excessDB"]) if candidates else None
    hum_db = float(hum["excessDB"]) if hum is not None else 0.0
    if hum_db > 8.0:
        sev = ramp(hum_db, 8.0, 18.0)
        issues.append({"type": "hum", "severity": sev, "evidence": {"humExcessDB": hum_db}})
        if "dehum" not in locked:
            actions.append({"effect": "dehum", "target": track_id, "params": {"dehum.frequency": float(hum["frequencyHz"]), "dehum.harmonics": int(hum["harmonics"]), "dehum.range": min(12.0, hum_db * 0.6)}, "score": score_action(0.85, sev, 0.9, sev * 0.85)})

    # 4. Sibilance (4-10 kHz)
    sib_db = float(features.get("sibilanceRatioDB", -12.0))
    if sib_db > 6.0 and role in ("lead_vocal", "backing_vocal", "harmony", "double_vocal"):
        sev = ramp(sib_db, 6.0, 12.0)
        issues.append({"type": "sibilance", "severity": sev, "evidence": {"sibilanceRatioDB": sib_db}})
        if "deesser" not in locked:
            actions.append({"effect": "deesser", "target": track_id, "params": {"deesser.range": round(1.5 + 3.0 * sev, 2), "deesser.threshold": -24.0}, "score": score_action(0.8, sev, 0.85, sev * 0.85)})

    # 5. Vocal uneven dynamics (P90 - P10 > 12 dB)
    spread = float(features.get("activeRMSSpreadDB", 0.0))
    if spread > 12.0 and role in ("lead_vocal", "backing_vocal"):
        sev = ramp(spread, 12.0, 24.0)
        issues.append({"type": "vocal_uneven", "severity": sev, "evidence": {"activeRMSSpreadDB": spread}})
        if "compressor" not in locked:
            actions.append({"effect": "compressor", "target": track_id, "params": {"compressor.ratio": round(2.0 + 2.0 * sev, 2), "compressor.threshold": -18.0}, "score": score_action(0.75, sev, 0.85, sev * 0.85)})

    # 6. Mono loss / phase issue
    corr = float(features.get("correlation", 1.0))
    mono_loss = float(features.get("monoLossDB", 0.0))
    if corr < -0.2 or mono_loss > 3.0:
        sev = max(ramp(-corr, 0.2, 0.8), ramp(mono_loss, 3.0, 8.0))
        issues.append({"type": "mono_loss", "severity": sev, "evidence": {"correlation": corr, "monoLossDB": mono_loss}})
        if "stereo" not in locked:
            actions.append({"effect": "stereo", "target": track_id, "params": {"stereo.width": max(80.0, 100.0 - 20.0 * sev), "stereo.monoBass": True}, "score": score_action(0.85, sev, 0.85, sev * 0.85)})

    erb = features.get("erb24DB") or []
    if len(erb) == 24:
        # 7. Low-end rumble on vocal/guitar/overhead
        low_e = sum(erb[:3]) / 3.0
        mid_e = sum(erb[8:16]) / 8.0
        if role in ("lead_vocal", "backing_vocal", "acoustic_guitar", "electric_guitar", "rhythm_guitar", "lead_guitar") and (low_e - mid_e) > 4.0:
            sev = ramp(low_e - mid_e, 4.0, 12.0)
            issues.append({"type": "low_end_rumble", "severity": sev, "evidence": {"lowMinusMidDB": round(low_e - mid_e, 2)}})
            if "parametric_eq" not in locked:
                actions.append({"effect": "parametric_eq", "target": track_id, "params": {"parametric_eq.filterType": "high_pass", "parametric_eq.frequency": 85.0, "parametric_eq.q": 0.7}, "score": score_action(0.8, sev, 0.85, sev * 0.85)})

        # 8. Resonance peak (single ERB band > +9 dB above neighbors)
        for bi in range(2, 22):
            local_avg = 0.5 * (erb[bi - 1] + erb[bi + 1])
            excess = float(erb[bi]) - local_avg
            if excess > 9.0:
                sev = ramp(excess, 9.0, 16.0)
                issues.append({"type": "resonance", "severity": sev, "evidence": {"erbBand": bi, "excessDB": round(excess, 2)}})
                if "dynamic_eq" not in locked:
                    actions.append({"effect": "dynamic_eq", "target": track_id, "params": {"dynamic_eq.frequency": float(0.5 * (ERB_EDGES_HZ[bi] + ERB_EDGES_HZ[bi + 1])), "dynamic_eq.range": round(1.5 + 2.0 * sev, 2), "dynamic_eq.direction": "cut", "dynamic_eq.q": 3.0}, "score": score_action(0.7, sev, 0.8, sev * 0.8)})
                break

        # 9. Mud / space_tonal excess (200-400 Hz)
        mud_e = sum(erb[4:7]) / 3.0
        if (mud_e - mid_e) > 7.0:
            sev = ramp(mud_e - mid_e, 7.0, 14.0)
            issues.append({"type": "space_tonal", "severity": sev, "evidence": {"mudExcessDB": round(mud_e - mid_e, 2)}})
            if "parametric_eq" not in locked:
                actions.append({"effect": "parametric_eq", "target": track_id, "params": {"parametric_eq.filterType": "bell", "parametric_eq.frequency": 280.0, "parametric_eq.gain": -round(1.5 + 2.0 * sev, 2), "parametric_eq.q": 1.4}, "score": score_action(0.65, sev, 0.8, sev * 0.8)})

    # 10. Broadband noise: no automatic reduction without measured noise-only evidence.
    noise_floor = features.get("noiseFloorDBFS")
    snr = features.get("snrDB")
    coverage = float(features.get("noiseOnlyDurationSec", 0.0))
    if noise_floor is not None and snr is not None and coverage >= 0.5 and float(snr) < 25.0:
        sev = ramp(25.0 - float(snr), 0.0, 20.0)
        issues.append({"type": "noise", "severity": sev, "evidence": {"noiseFloorDBFS": noise_floor, "snrDB": snr, "noiseOnlyDurationSec": coverage}})
        if "noise_reduction" not in locked:
            actions.append({"effect": "noise_reduction", "target": track_id, "params": {"noise_reduction.reduction": round(3.0 + 3.0 * sev, 1), "noise_reduction.strength": 50.0}, "score": score_action(0.7, sev, 0.8, sev * 0.8)})

    # 11. Clicks/impulses
    clicks = int(features.get("clickCount", 0))
    if clicks > 3:
        sev = ramp(float(clicks), 3.0, 30.0)
        issues.append({"type": "click", "severity": sev, "evidence": {"clickCount": clicks}})
        if "declick" not in locked:
            actions.append({"effect": "declick", "target": track_id, "params": {"declick.sensitivity": 60.0, "declick.amount": 60.0}, "score": score_action(0.75, sev, 0.8, sev * 0.8)})

    # 12 & 13. Pitch / Timing (strictly consent-gated)
    if perms.get("pitch", False) and role in ("lead_vocal", "backing_vocal"):
        issues.append({"type": "pitch_timing", "severity": 0.4, "evidence": {"consent": "pitch"}})
        if "pitch" not in locked:
            actions.append({"effect": "pitch", "target": track_id, "params": {"pitch.strength": 40.0, "pitch.maxShift": 50.0, "pitch.scale": "chromatic"}, "score": 0.25})
    if perms.get("timing", False):
        if "timing" not in locked:
            actions.append({"effect": "timing", "target": track_id, "params": {"timing.stretch": 100.0}, "score": 0.25})

    # 14. Kick/Bass overlap & vocal_masked handled at multitrack stage in mixer.py
    accepted = [a for a in actions if a["effect"] in ("dc_offset", "declip", "gain") or a["score"] >= 0.02]
    if intensity <= 0:
        technical = {"dc_offset", "declip", "dehum", "declick", "decrackle", "noise_reduction"}
        accepted = [action for action in accepted if action["effect"] in technical]
    if not perms.get("pitch", False):
        accepted = [a for a in accepted if a["effect"] != "pitch"]
    if not perms.get("timing", False):
        accepted = [a for a in accepted if a["effect"] != "timing"]

    return {
        "trackId": track_id,
        "role": role,
        "issues": issues,
        "actions": accepted,
    }
