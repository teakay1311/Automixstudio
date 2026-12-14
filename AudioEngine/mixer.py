"""Multitrack Mixer, Inter-Track Masking (M_ij), Decision Integration & Bounded Optimizer (`MIX-02,04,05`)."""

from __future__ import annotations

from typing import Any

import numpy as np

from .analyzer import ERB_EDGES_HZ, _extract_features, analyze_audio
from .decision import detect_issues_and_plan
from .dsp import apply_effect
from .graph import render_processing_graph


def _erb_importance_weights() -> np.ndarray:
    centers = 0.5 * (ERB_EDGES_HZ[:-1] + ERB_EDGES_HZ[1:])
    w = np.empty(len(centers), dtype=np.float64)
    for idx, fc in enumerate(centers):
        if fc < 250.0 or fc > 8000.0:
            w[idx] = 0.05
        elif fc < 500.0 or fc > 4000.0:
            w[idx] = 0.20
        else:
            w[idx] = 1.00
    w /= max(1e-9, float(np.sum(w)))
    return w


ERB_WEIGHTS = _erb_importance_weights()


def _activity_envelope(pcm: np.ndarray, sr: int, offset_frames: int, total_frames: int, hop_ms: float = 50.0) -> np.ndarray:
    """Compute aligned RMS activity envelope on a shared timeline grid."""
    hop = max(1, int(round(sr * hop_ms / 1000.0)))
    n_blocks = max(1, (total_frames + hop - 1) // hop)
    env = np.zeros(n_blocks, dtype=np.float32)
    mono = np.mean(pcm, axis=0) if pcm.ndim == 2 else pcm
    n_samples = len(mono)
    for b in range(n_blocks):
        g_start = b * hop
        g_end = min(total_frames, g_start + hop)
        l_start = max(0, g_start - offset_frames)
        l_end = min(n_samples, g_end - offset_frames)
        if l_end > l_start:
            seg = mono[l_start:l_end]
            env[b] = float(np.sqrt(np.mean(seg * seg)))
    return env


def compute_masking_matrix(
    track_erbs: dict[str, list[float]],
    track_roles: dict[str, str],
    track_envelopes: dict[str, np.ndarray] | None = None,
) -> list[dict[str, Any]]:
    centers = 0.5 * (ERB_EDGES_HZ[:-1] + ERB_EDGES_HZ[1:])
    focal_roles = {"lead_vocal", "dialog", "narration", "lead_melody"}
    findings: list[dict[str, Any]] = []
    active_thresh = 10.0 ** (-45.0 / 20.0)

    for tid_a, erb_a in track_erbs.items():
        if track_roles.get(tid_a, "other") not in focal_roles:
            continue
        va = np.asarray(erb_a, dtype=np.float64)
        for tid_b, erb_b in track_erbs.items():
            if tid_a == tid_b:
                continue
            vb = np.asarray(erb_b, dtype=np.float64)
            diff = vb - va
            overlap = np.clip((diff + 6.0) / 12.0, 0.0, 1.0)
            m_ij = float(np.sum(ERB_WEIGHTS * overlap))
            if m_ij > 0.25:
                peak_band = int(np.argmax(ERB_WEIGHTS * overlap))
                confidence = 0.0
                if track_envelopes and tid_a in track_envelopes and tid_b in track_envelopes:
                    env_a = track_envelopes[tid_a]
                    env_b = track_envelopes[tid_b]
                    focal_active = env_a > active_thresh
                    active_count = int(np.sum(focal_active))
                    if active_count > 0:
                        both_active = int(np.sum(focal_active & (env_b > active_thresh)))
                        time_overlap = both_active / float(active_count)
                        confidence = round(min(1.0, time_overlap * min(1.0, m_ij / 0.30)), 4)
                findings.append({
                    "focalTrack": tid_a,
                    "maskingTrack": tid_b,
                    "M_ij": round(m_ij, 4),
                    "centerHz": round(float(centers[peak_band]), 1),
                    "recommendedCutDB": round(-min(3.0, 1.5 + 1.5 * (m_ij - 0.25)), 2),
                    "q": 1.8,
                    "confidence": confidence,
                })
    return findings


def score_mix_candidate(
    mix_pcm: np.ndarray,
    sr: int,
    goals: dict[str, int] | None = None,
    *, _preview: bool = False,
) -> dict[str, float]:
    feats = (_extract_features(mix_pcm, sr, "candidate", _decision_only=True)
             if _preview else analyze_audio(mix_pcm, sr))
    erb = np.asarray(feats["erb24DB"], dtype=np.float64)
    presence = float(np.mean(erb[13:18]))
    mud = float(np.mean(erb[4:7]))
    clarity = float(np.clip(0.5 + (presence - mud + 6.0) / 24.0, 0.0, 1.0))

    std_erb = float(np.std(erb[2:20]))
    spectral_balance = float(np.clip(1.0 - std_erb / 18.0, 0.0, 1.0))

    crest = float(feats.get("crestDB", 10.0))
    dynamics = float(np.clip(1.0 - abs(crest - 11.0) / 12.0, 0.0, 1.0))

    corr = float(feats.get("correlation", 1.0))
    mono_loss = float(feats.get("monoLossDB", 0.0))
    stereo = float(np.clip(0.5 * ((corr + 1.0) * 0.5) + 0.5 * (1.0 - mono_loss / 6.0), 0.0, 1.0))

    intent_fit = 0.85
    if goals:
        vocal_target = (goals.get("vocal", 50) - 50) / 50.0
        intent_fit = float(np.clip(0.8 + 0.15 * np.sign(vocal_target) * (clarity - 0.5), 0.0, 1.0))
        fits = [intent_fit]
        measurements = {
            "bass": float(np.clip(0.5 + (np.mean(erb[:5]) - np.mean(erb[8:16])) / 24, 0, 1)),
            "space": float(np.clip((1 - corr) / 2, 0, 1)),
            "punch": float(np.clip(crest / 24, 0, 1)),
        }
        for name, actual in measurements.items():
            if goals.get(name, 50) != 50:
                fits.append(1 - abs(float(goals[name]) / 100 - actual))
        intent_fit = float(np.clip(np.mean(fits), 0, 1))

    total = 0.30 * clarity + 0.25 * spectral_balance + 0.20 * dynamics + 0.15 * stereo + 0.10 * intent_fit
    return {
        "total": round(total, 4),
        "clarity": round(clarity, 4),
        "spectralBalance": round(spectral_balance, 4),
        "dynamics": round(dynamics, 4),
        "stereo": round(stereo, 4),
        "intentFit": round(intent_fit, 4),
    }


def _preview_track(pcm: np.ndarray, offset: int, start: int, end: int) -> np.ndarray:
    """Place a decoded track on the preview clock, with silence outside its extent."""
    first = max(start, offset)
    last = min(end, offset + pcm.shape[1])
    window = np.zeros((pcm.shape[0], end - start), dtype=pcm.dtype)
    if first < last:
        window[:, first-start:last-start] = pcm[:, first-offset:last-offset]
    return window


def _mix_headroom(pcm: np.ndarray, peak: float) -> np.ndarray:
    return (pcm * (0.89 / peak)).astype(np.float32) if peak > 0.89 else pcm


def _preview_fader_mix(tracks, sr, buses, effects, edges, lanes, start, length):
    """Scan the unscaled dry graph in project time, retaining just the requested PCM."""
    frames = max(tr["pcm"].shape[1] + int(tr.get("offsetFrames", 0)) for tr in tracks)
    output = np.zeros((2, length), dtype=np.float32)
    peak = 0.0
    trace = []
    for pos in range(0, frames, 65536):
        stop = min(frames, pos + 65536)
        block_tracks = []
        for track in tracks:
            window = _preview_track(track["pcm"], int(track.get("offsetFrames", 0)), pos, stop)
            block_tracks.append({**track, "pcm": window, "offsetFrames": 0})
        block_lanes = [{**lane, "_previewOrigin": pos} for lane in lanes]
        chunk, _, trace = render_processing_graph(block_tracks, sr, buses, effects, edges, block_lanes)
        peak = max(peak, float(np.max(np.abs(chunk))))
        left, right = max(start, pos), min(start + length, stop)
        if left < right:
            output[:, left-start:right-start] = chunk[:, left-pos:right-pos]
    return _mix_headroom(output, peak), 0, trace


def mix_tracks(
    tracks: list[dict[str, Any]],
    sr: int,
    quality_mode: str = "Smart",
    goals: dict[str, int] | None = None,
    *, buses: list[dict[str, Any]] | None = None,
    effects: list[dict[str, Any]] | None = None,
    edges: list[dict[str, Any]] | None = None,
    automation: list[dict[str, Any]] | None = None,
    intensity: float = 50,
    plugin_sources: dict[str, dict[str, str]] | None = None,
    effective_plugin_auto_enabled: bool = True,
    _preview: bool = False,
) -> dict[str, Any]:
    """Mix multitrack stems with canonical DSP keys, restorative decision plan, masking cuts, PDC & bounded optimizer."""
    if not tracks:
        raise ValueError("No tracks to mix")

    expected_frames = max(int(np.asarray(tr["pcm"]).shape[-1]) + int(tr.get("offsetFrames", 0)) for tr in tracks)
    if expected_frames <= 0:
        raise ValueError("mix.noAudioInRegion")

    budget_map = {"Fast": 1, "Smart": 6, "Pro": 10, "Professional": 10}
    max_candidates = budget_map.get(quality_mode, 6)

    track_erbs: dict[str, list[float]] = {}
    track_roles: dict[str, str] = {}
    track_envelopes: dict[str, np.ndarray] = {}
    track_plans: dict[str, list[dict[str, Any]]] = {}
    for idx, tr in enumerate(tracks):
        tid = str(tr.get("id", f"track_{idx}"))
        pcm = np.asarray(tr["pcm"], dtype=np.float32)
        if pcm.ndim == 1:
            pcm = pcm[None, :]
        feats = (_extract_features(pcm, sr, "track", _decision_only=True)
                 if _preview else analyze_audio(pcm, sr))
        role = str(tr.get("role", "other"))
        track_erbs[tid] = feats["erb24DB"]
        track_roles[tid] = role
        track_envelopes[tid] = _activity_envelope(pcm, sr, int(tr.get("offsetFrames", 0)), expected_frames)
        plan = detect_issues_and_plan(tid, role, feats, intensity=intensity, permissions=tr.get("permissions"))
        track_plans[tid] = plan.get("actions", [])

    masking_findings = compute_masking_matrix(track_erbs, track_roles, track_envelopes=track_envelopes)
    mask_cuts: dict[str, list[dict[str, Any]]] = {}
    for f in masking_findings:
        mask_cuts.setdefault(f["maskingTrack"], []).append(f)

    graph_tracks = []
    graph_effects = list(effects or [])
    for index, track in enumerate(tracks):
        owned = track.get("effects", [])
        if effects is None:
            graph_effects.extend(owned)
        graph_tracks.append({**track, "id":str(track.get("id", f"track_{index}")),
                             "groupBusId":track.get("groupBusId", "__mix_output"),
                             "effectIds":track.get("effectIds", [effect["id"] for effect in owned])})
    graph_buses = buses if buses is not None else [{"id":"__mix_output", "type":"master", "parentBusId":None,
                                                  "gainDb":0, "pan":0, "effectIds":[]}]
    proposals = {identity:list(actions) for identity, actions in track_plans.items()}
    # Use the existing graph proposal path: manual/off modes and parameter locks
    # take precedence, and a represented effect is never added a second time.
    masters = [bus for bus in graph_buses if bus.get("type") == "master"]
    is_mono_centered = all(
        (np.asarray(tr["pcm"]).ndim == 1)
        or (np.asarray(tr["pcm"]).shape[0] < 2)
        or (float(np.max(np.abs(np.asarray(tr["pcm"])[0] - np.asarray(tr["pcm"])[1]))) < 1e-4)
        for tr in tracks
    ) and all(abs(float(tr.get("pan", 0.0))) < 1e-4 for tr in tracks)
    if goals and masters and intensity > 0:
        target = str(masters[0]["id"])
        for goal in ("bass", "space", "punch"):
            delta = float(np.clip((float(goals.get(goal, 50)) - 50) / 50, -1, 1))
            if abs(delta) < 1e-6:
                continue
            effect, params = {
                "bass": ("parametric_eq", {"parametric_eq.frequency": 120, "parametric_eq.gain": 1.5 * delta, "parametric_eq.q": 0.7, "parametric_eq.filterType": "low_shelf"}),
                "space": ("stereo", {"stereo.width": 100 + 20 * delta}),
                "punch": ("transient", {"transient.attack": 20 * delta, "transient.sustain": -5 * delta}),
            }[goal]
            proposals.setdefault(target, []).append({"effect": effect, "params": params, "origin": "explicit_goal"})
            if goal == "space" and delta > 0 and is_mono_centered:
                proposals.setdefault(target, []).append({
                    "effect": "reverb",
                    "params": {
                        "reverb.dryWet": round(min(22.0, 14.0 * delta), 3),
                        "reverb.decay": 1.2,
                        "reverb.preDelay": 18.0,
                        "reverb.highPass": 250.0,
                        "reverb.lowPass": 8000.0,
                    },
                    "origin": "explicit_goal",
                })
    for identity, cuts in mask_cuts.items():
        for cut in cuts:
            # Static ERB overlap is a recommendation, not valid evidence of time overlap.
            if cut.get("confidence", 0) < 0.8:
                continue
            proposals.setdefault(identity, []).append({"effect":"parametric_eq", "params":{
                "parametric_eq.frequency":cut["centerHz"], "parametric_eq.gain":cut["recommendedCutDB"],
                "parametric_eq.q":cut["q"], "parametric_eq.filterType":"bell"}})

    def render_candidate(vocal_boost_db: float, bus_comp_db: float) -> tuple[np.ndarray, int, list[dict[str, Any]]]:
        if (_preview and quality_mode == "Fast" and not any(proposals.values())
                and all(node["type"] == "gain" or node["mode"] == "off" for node in graph_effects)):
            return _preview_fader_mix(graph_tracks, sr, graph_buses, graph_effects,
                                      edges or [], automation or [], 0, expected_frames)
        summed, latency, trace = render_processing_graph(graph_tracks, sr, graph_buses, graph_effects,
                                                        edges or [], automation or [], proposals, vocal_boost_db,
                                                        plugin_sources=plugin_sources,
                                                        effective_plugin_auto_enabled=effective_plugin_auto_enabled)
        summed = _mix_headroom(summed, float(np.max(np.abs(summed))))
        if bus_comp_db > 0:
            summed, delay = apply_effect("compressor", summed, sr, {
                "compressor.threshold":-16, "compressor.ratio":2, "compressor.makeup":bus_comp_db})
            latency += delay
        return summed, latency, trace

    grid = [
        (0.0, 0.0), (1.0, 0.5), (1.5, 1.0), (0.5, 1.5), (2.0, 1.0),
        (-0.5, 0.5), (1.0, 1.5), (2.5, 1.0), (0.0, 1.0), (1.5, 0.0),
    ][:max_candidates]

    best_score = -1.0
    best_breakdown: dict[str, float] = {}
    best_pcm: np.ndarray | None = None
    best_lat = 0
    best_trace: list[dict[str, Any]] = []
    evaluated = 0
    prev_score = None

    for v_boost, b_comp in grid:
        cand_pcm, cand_lat, trace = render_candidate(v_boost, b_comp)
        sc = score_mix_candidate(cand_pcm, sr, goals=goals, _preview=_preview)
        evaluated += 1
        if sc["total"] > best_score:
            best_score = sc["total"]
            best_breakdown = sc
            best_pcm = cand_pcm
            best_lat = cand_lat
            best_trace = trace
        if prev_score is not None and evaluated >= 2 and abs(sc["total"] - prev_score) < 0.015 and quality_mode != "Fast":
            break
        prev_score = sc["total"]

    assert best_pcm is not None
    return {
        "pcm": best_pcm,
        "sampleRate": sr,
        "latencySamples": best_lat,
        "qualityMode": quality_mode,
        "candidatesEvaluated": evaluated,
        "score": best_breakdown,
        "maskingFindings": masking_findings,
        "appliedEffects": best_trace,
    }
