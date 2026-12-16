"""Processing Graph DAG, PDC delay compensation, cycle rejection, and frame automation (`MIX-01,03`)."""

from __future__ import annotations

from collections import defaultdict, deque
from dataclasses import dataclass, field
from typing import Any

import numpy as np

from .dsp import _envelope_follower, apply_effect, pan_and_gain
from scipy.signal import lfilter


class RoutingCycleError(ValueError):
    """Raised when a routing edge introduces a cycle (`T09-02`)."""


class AutomationError(ValueError):
    """Raised on duplicate frame or locked point violation (`T09-03`)."""


@dataclass
class EffectNode:
    id: str
    effect_id: str
    params: dict[str, Any] = field(default_factory=dict)
    mode: str = "auto"
    locked_params: set[str] = field(default_factory=set)
    latency_samples: int = 0


@dataclass
class AutomationPoint:
    frame: int
    value: float
    locked: bool = False


class AutomationLane:
    """Frame-accurate automation lane with duplicate rejection & lock preservation (`T09-03`)."""

    def __init__(self, target_param: str, min_val: float = -24.0, max_val: float = 24.0) -> None:
        self.target_param = target_param
        self.min_val = min_val
        self.max_val = max_val
        self.points: list[AutomationPoint] = []

    def add_point(self, frame: int, value: float, locked: bool = False) -> None:
        if any(pt.frame == frame for pt in self.points):
            raise AutomationError(f"Duplicate automation point at frame {frame}")
        clamped = max(self.min_val, min(self.max_val, float(value)))
        self.points.append(AutomationPoint(frame=int(frame), value=clamped, locked=locked))
        self.points.sort(key=lambda pt: pt.frame)

    def update_point(self, frame: int, new_value: float) -> None:
        for pt in self.points:
            if pt.frame == frame:
                if pt.locked:
                    raise AutomationError(f"Automation point at frame {frame} is locked")
                pt.value = max(self.min_val, min(self.max_val, float(new_value)))
                return
        raise AutomationError(f"Automation point at frame {frame} not found")

    def evaluate(self, total_frames: int) -> np.ndarray:
        if not self.points:
            return np.zeros(total_frames, dtype=np.float32)
        xs = np.array([pt.frame for pt in self.points], dtype=np.float64)
        ys = np.array([pt.value for pt in self.points], dtype=np.float64)
        grid = np.arange(total_frames, dtype=np.float64)
        return np.interp(grid, xs, ys).astype(np.float32)


class ProcessingDAG:
    """Directed Acyclic Graph for tracks -> buses -> master with exact PDC compensation."""

    def __init__(self) -> None:
        self.nodes: set[str] = set()
        self.edges: dict[str, list[str]] = defaultdict(list)

    def add_edge(self, src: str, dst: str) -> None:
        self.nodes.add(src)
        self.nodes.add(dst)
        if dst in self.edges[src]:
            return
        self.edges[src].append(dst)
        if self._has_cycle():
            self.edges[src].pop()
            raise RoutingCycleError(f"Routing edge {src} -> {dst} creates a cycle")

    def topological_order(self) -> list[str]:
        indeg = {n: 0 for n in self.nodes}
        for source in self.nodes:
            for destination in self.edges[source]:
                indeg[destination] += 1
        queue = deque(sorted(n for n, count in indeg.items() if count == 0))
        result = []
        while queue:
            source = queue.popleft()
            result.append(source)
            for destination in self.edges[source]:
                indeg[destination] -= 1
                if indeg[destination] == 0:
                    queue.append(destination)
        if len(result) != len(self.nodes):
            raise RoutingCycleError("Routing graph contains a cycle")
        return result

    def _has_cycle(self) -> bool:
        try:
            self.topological_order()
            return False
        except RoutingCycleError:
            return True


def delay_compensate_branches(branches: list[tuple[np.ndarray, int]]) -> tuple[np.ndarray, int]:
    """Sum `(pcm, latency_samples)` branches with exact sample-aligned PDC."""
    if not branches:
        raise ValueError("No branches to sum")
    max_lat = max(lat for _, lat in branches)
    max_len = max(pcm.shape[1] + (max_lat - lat) for pcm, lat in branches)
    ch = max(pcm.shape[0] for pcm, _ in branches)
    acc = np.zeros((ch, max_len), dtype=np.float64)
    for pcm, lat in branches:
        if pcm.shape[0] == 1 and ch == 2:
            pcm = np.repeat(pcm, 2, axis=0)
        pad_pre = max_lat - lat
        end = pad_pre + pcm.shape[1]
        acc[: pcm.shape[0], pad_pre:end] += pcm.astype(np.float64)
    return acc.astype(np.float32), max_lat


def render_effect_chain(
    pcm: np.ndarray,
    sr: int,
    chain: list[EffectNode],
    permissions: dict[str, bool] | None = None,
) -> tuple[np.ndarray, int]:
    cur = pcm.astype(np.float32) if pcm.ndim == 2 else pcm[None, :].astype(np.float32)
    total_lat = 0
    for node in chain:
        cur, lat = apply_effect(node.effect_id, cur, sr, params=node.params, mode=node.mode, permissions=permissions)
        total_lat += lat
    return cur, total_lat


def automation_envelope(lane: dict[str, Any], frames: int, sr: int) -> np.ndarray | None:
    if lane.get("mode") == "off" or not lane.get("points"):
        return None
    points = lane["points"]
    positions = np.asarray([p["frame"] for p in points], dtype=np.int64)
    values = np.asarray([p["value"] for p in points], dtype=np.float64)
    bounds = lane["bounds"]
    if (np.any(positions < 0) or np.any(np.diff(positions) <= 0) or not np.isfinite(values).all()
            or np.any(values < bounds[0]) or np.any(values > bounds[1])):
        raise AutomationError("Invalid, duplicate or out-of-range automation point")
    origin = int(lane.get("_previewOrigin", 0))
    method = lane.get("interpolation", "linear")

    def interpolate(start, stop):
        grid = np.arange(start, stop)
        if method == "hold":
            return values[np.maximum(0, np.searchsorted(positions, grid, side="right") - 1)]
        if method == "linear":
            return np.interp(grid, positions, values)
        if method == "smooth":
            segment = np.clip(np.searchsorted(positions, grid, side="right") - 1, 0, len(points) - 1)
            next_segment = np.minimum(segment + 1, len(points) - 1)
            width = np.maximum(1, positions[next_segment] - positions[segment])
            fraction = np.clip((grid - positions[segment]) / width, 0, 1)
            return values[segment] + (values[next_segment] - values[segment]) * fraction ** 2 * (3 - 2 * fraction)
        raise AutomationError("Unsupported interpolation")

    raw = interpolate(origin, origin + frames)
    if frames == 0:
        return np.empty(0, dtype=np.float32)
    smoothing_ms = float(lane.get("smoothingMs", 50))
    if not np.isfinite(smoothing_ms) or smoothing_ms < 20:
        raise AutomationError("Automation requires at least 20 ms smoothing")
    tau = sr * smoothing_ms / 1000
    coefficient = 1 - np.exp(-1 / tau)
    pole = 1 - coefficient
    state = [raw[0] * pole]
    if origin > 0 and lane.get("targetParam") in ("gain.db", "gain.pan"):
        # Both preview sides may start after a fader move. Replay only the
        # control curve, not the audio. Earlier state decays by exp(-40)
        # (under 2.1e-16 dB for a 48 dB swing); constant edges need no replay.
        history = int(np.ceil(min(origin, 40 * tau)))
        first = max(origin - history, int(positions[0]))
        if first < positions[-1]:
            block = 65536
            for start in range(first, origin, block):
                previous = interpolate(start, min(start + block, origin))
                if start == first:
                    state = [previous[0] * pole]
                _, state = lfilter([coefficient], [1, -pole], previous, zi=state)
    smoothed, _ = lfilter([coefficient], [1, -pole], raw, zi=state)
    return smoothed.astype(np.float32)


def _slice_sidechain_padded(sidechain: np.ndarray | None, start: int, end: int) -> np.ndarray | None:
    if sidechain is None:
        return None
    need = max(0, end - start)
    if need == 0:
        return sidechain[:, :0]
    sc = np.asarray(sidechain, dtype=np.float32)
    if sc.ndim == 1:
        sc = sc[None, :]
    if start >= sc.shape[1]:
        return np.zeros((sc.shape[0], need), dtype=np.float32)
    avail = min(sc.shape[1], end)
    chunk = sc[:, start:avail]
    if chunk.shape[1] < need:
        pad = np.zeros((sc.shape[0], need - chunk.shape[1]), dtype=np.float32)
        chunk = np.concatenate([chunk, pad], axis=1)
    return chunk


def resolve_parameters(node, proposals, lanes):
    """Resolve the same stored bands, locks and lanes for planning and rendering."""
    kind = node["type"]
    params = dict(node["params"])
    bands = [b.get("params", b) for b in params.get("bands", [])] if kind == "parametric_eq" else []
    active = [lane for lane in lanes if lane["effectId"] == node["id"]
              and lane.get("mode") != "off" and lane.get("points")]
    if node["mode"] == "auto":
        locks = node.get("paramLocks", ())
        for proposal in proposals:
            if proposal["effect"] != kind:
                continue
            updates = {k: v for k, v in proposal["params"].items() if k not in locks}
            if kind == "parametric_eq":
                updates.update({k: v for k, v in params.items() if k in locks and k != "bands"})
                bands.append(updates)
            else:
                params.update(updates)
    return params, bands, active


BLOCK_SIZE = 1024
CROSSFADE = 64


def timing_parameters(parameters, lanes, frames, sr):
    return {**parameters, **{lane["targetParam"]: float(automation_envelope(lane, frames, sr)[frames // 2])
                             for lane in lanes}}


def automation_blocks(parameters, lanes, frames, sr):
    envelopes = {lane["targetParam"]: automation_envelope(lane, frames, sr) for lane in lanes}
    for pos in range(0, frames, BLOCK_SIZE):
        end = min(frames, pos + BLOCK_SIZE)
        mid = (pos + end) // 2
        block = {**parameters, **{key: float(env[mid]) for key, env in envelopes.items()}}
        yield max(0, pos - CROSSFADE), pos, end, block


def _process_blocks(kind, pcm, sr, parameters, lanes, mode, sidechain, permissions, schedule):
    out = np.zeros_like(pcm, dtype=np.float32)
    latency = 0
    if not lanes and schedule is not None:
        # A different node's automation can constrain a static effect. Keep
        # its detector and filter continuous until the limit actually changes.
        _, amounts = schedule
        changes = np.flatnonzero(np.diff(amounts)) + 1
        positions = np.r_[0, changes * BLOCK_SIZE, pcm.shape[1]]
        blocks = ((max(0, pos - CROSSFADE), pos, end, dict(parameters))
                  for pos, end in zip(positions, positions[1:]))
    else:
        blocks = automation_blocks(parameters, lanes, pcm.shape[1], sr)
    for start, pos, end, block in blocks:
        if schedule is not None:
            key, amounts = schedule
            block[key] = float(amounts[pos // BLOCK_SIZE])
        key_pcm = _slice_sidechain_padded(sidechain, start, end)
        wet, delay = apply_effect(kind, pcm[:, start:end], sr, block, mode=mode,
                                  sidechain_pcm=key_pcm, permissions=permissions)
        latency = max(latency, int(delay))
        overlap = pos - start
        if overlap:
            ramp = np.linspace(0., 1., overlap, dtype=np.float32)
            out[:, start:pos] = out[:, start:pos] * (1 - ramp) + wet[:, :overlap] * ramp
        out[:, pos:end] = wet[:, overlap:overlap + end - pos]
    return out, latency


def _planned_eq(action, identity, params):
    """Per-node automation stays private to the graph, including in effect traces."""
    entry = action.get("eqAmounts", {}).get(identity)
    if entry is None:
        return params, None
    key, amounts = entry
    peak = float(amounts[np.argmax(np.abs(amounts))])
    return {**params, key: peak}, entry if np.any(amounts != peak) else None


def _mask_filter(pcm, sr, action):
    """Process contiguous equal-budget runs. The global peak is for the trace only."""
    params = action["params"]
    if "maskCuts" not in action:
        return apply_effect(action["effect"], pcm, sr, params)[0]
    cuts = action["maskCuts"]
    hop = max(1, round(sr * .05))
    fade = min(hop // 2, max(1, round(sr * .02)))
    changes = np.flatnonzero(np.diff(cuts)) + 1
    # Finish a reduction by the tighter boundary. Start an increase only after it.
    finish_before = cuts[changes] < cuts[changes - 1]
    if "maskLimit" in action:
        # Switch while the gate is still closed, so reopening uses only its attack.
        finish_before |= action["maskLimit"][changes - 1] == 0
    starts = changes * hop - finish_before * fade
    wet = np.empty_like(pcm)
    for i, (frame, start, stop) in enumerate(zip(
            np.r_[0, changes], np.r_[0, starts], np.r_[starts + fade, pcm.shape[1]])):
        # Warm the new biquad with preceding input, without restarting the detector.
        begin = max(0, start - 2 * hop)
        stop = min(stop, pcm.shape[1])
        local = {**params, "parametric_eq.gain": -float(cuts[frame])}
        segment = apply_effect(action["effect"], pcm[:, begin:stop], sr, local)[0][:, start-begin:]
        overlap = min(fade, stop - start) if i else 0
        if overlap:
            ramp = np.linspace(0., 1., overlap, dtype=np.float32)
            previous = wet[:, start:start+overlap]
            previous += (segment[:, :overlap] - previous) * ramp
        wet[:, start+overlap:stop] = segment[:, overlap:]
    return wet


def apply_persisted_chain(pcm: np.ndarray, sr: int, chain: list[dict[str, Any]], lanes: list[dict[str, Any]],
                          actions: list[dict[str, Any]] | None = None, sidechain: np.ndarray | None = None,
                          permissions: dict[str, bool] | None = None,
                          plugin_sources: dict[str, dict[str, str]] | None = None,
                          effective_plugin_auto_enabled: bool = True) -> tuple[np.ndarray, int, list[dict[str, Any]]]:
    current = pcm
    latency = 0
    applied = []
    proposals = []
    for action in actions or []:
        if "maskFrames" not in action:
            proposals.append(action)
            continue
        # Keep temporal control data out of persisted parameter dictionaries and traces.
        wet = _mask_filter(current, sr, action)
        key = np.repeat(action["maskFrames"], max(1, round(sr * .05)))[:current.shape[1]]
        depth = _envelope_follower(key, sr, 20, 150).astype(np.float32)
        if "maskLimit" in action:
            # Constrain release as well as attack when automation consumes headroom.
            hop = max(1, round(sr * .05))
            limits = action["maskLimit"]
            limit = np.repeat(limits, hop)[:len(depth)]
            # Fade down before a tighter boundary instead of stepping at it.
            fade = min(hop, max(1, round(sr * .02)))
            for i in np.flatnonzero(np.diff(limits) < 0):
                end = (i + 1) * hop
                limit[end-fade:end] = np.linspace(limits[i], limits[i+1], fade)
            np.minimum(depth, limit, out=depth)
        current = current + (wet - current) * depth
        applied.append({"type": action["effect"], "params": action["params"], "origin": "measured_plan"})
    represented = {node["type"] for node in chain}
    for action in proposals:
        if action["effect"] not in represented:
            params, schedule = _planned_eq(action, None, action["params"])
            if schedule is None:
                current, delay = apply_effect(action["effect"], current, sr, params, sidechain_pcm=sidechain, permissions=permissions)
            else:
                current, delay = _process_blocks(action["effect"], current, sr, params, [], "auto",
                                                 sidechain, permissions, schedule)
            latency += delay
            applied.append({"type": action["effect"], "params": params, "origin": action.get("origin", "measured_plan")})
    for node in chain:
        mode = node["mode"]
        if mode == "off":
            continue
        kind = node["type"]
        parameters, fixed_eq_bands, active_lanes = resolve_parameters(node, proposals, lanes)
        if mode == "auto":
            if (kind != "external_plugin" and not parameters and not active_lanes
                    and not any(action["effect"] == kind for action in proposals)):
                continue
        elif mode != "manual":
            raise ValueError("effect.invalidMode")
        node_delay = 0
        schedule = None
        matching = [a for a in proposals if a["effect"] == kind] if mode == "auto" else []
        if kind == "dynamic_eq" and matching:
            parameters, schedule = _planned_eq(matching[-1], node["id"], parameters)
        if kind == "parametric_eq":
            stored = len(fixed_eq_bands) - len(matching)
            for i, band in enumerate(fixed_eq_bands):
                curve = None
                if i >= stored:
                    band, curve = _planned_eq(matching[i - stored], node["id"], band)
                    fixed_eq_bands[i] = band
                if curve is None:
                    current, band_delay = apply_effect(kind, current, sr, band, mode=mode, permissions=permissions)
                else:
                    current, band_delay = _process_blocks(kind, current, sr, band, [], mode, None, permissions, curve)
                node_delay += int(band_delay)
        if fixed_eq_bands and not active_lanes:
            pass
        elif kind == "external_plugin" and isinstance(node.get("pluginPin"), dict):
            import base64
            from pathlib import Path
            from .plugin_probe import bundle_sha256, process_plugin_node, resolve_plugin_worker
            if mode == "auto" and not effective_plugin_auto_enabled:
                applied.append({"id": node["id"], "type": kind, "mode": mode, "skipped": "plugin_auto_disabled"})
                continue
            pin = node["pluginPin"]
            if pin.get("quarantined", False):
                raise ValueError("plugin.quarantined")
            inst_id = str(pin.get("installationId") or "")
            source_map = plugin_sources or {}
            runtime_src = source_map.get("effect:" + str(node["id"]), source_map.get(inst_id, {}))
            plugin_path = str(runtime_src.get("locatorToken") or pin.get("locatorToken") or pin.get("path") or "")
            if not plugin_path:
                raise ValueError("plugin.locatorMissing")
            try:
                if bundle_sha256(plugin_path) != pin.get("fingerprint"):
                    raise ValueError("plugin.fingerprintMismatch")
            except OSError as exc:
                raise ValueError("plugin.unavailable") from exc
            plugin_fmt = str(pin.get("format") or runtime_src.get("format") or "VST3")
            worker_bin = resolve_plugin_worker(pin.get("workerBin"))
            param_source = pin.get("nativeParams") if isinstance(pin.get("nativeParams"), dict) and pin.get("nativeParams") else parameters
            native_params = [
                {"nativeParamId": k, "normalized": float(v)}
                for k, v in param_source.items()
                if isinstance(v, (int, float)) and not isinstance(v, bool)
            ]
            resolved_state_b64 = pin.get("stateBase64")
            state_path = runtime_src.get("statePath")
            if not resolved_state_b64 and state_path:
                sp = Path(state_path)
                try:
                    resolved_state_b64 = base64.b64encode(sp.read_bytes()).decode("ascii")
                except OSError as exc:
                    raise ValueError("plugin.stateMissing") from exc
            if pin.get("stateArtifactId") or resolved_state_b64:
                import hashlib
                try:
                    state_bytes = base64.b64decode(resolved_state_b64 or "", validate=True)
                except ValueError as exc:
                    raise ValueError("plugin.stateInvalid") from exc
                if not resolved_state_b64 or hashlib.sha256(state_bytes).hexdigest() != pin.get("stateHash"):
                    raise ValueError("plugin.stateHashMismatch")
            current, p_delay = process_plugin_node(
                current, sr, worker_bin, plugin_path,
                fmt=plugin_fmt,
                params=native_params or None,
                state_b64=resolved_state_b64,
                key_pcm=sidechain,
            )
            node_delay = int(p_delay)
        elif active_lanes or schedule is not None:
            # Wet/dry controls mix an uninterrupted effect response. Any other
            # automated delay/reverb parameter runs statefully across the full buffer
            # so delay lines are never erased at block boundaries.
            if kind in ("delay", "reverb") and all(lane["targetParam"] == kind + ".dryWet" for lane in active_lanes):
                wet, node_delay = apply_effect(kind, current, sr, {**parameters, kind + ".dryWet": 100}, mode=mode, permissions=permissions)
                amount = np.clip(automation_envelope(active_lanes[-1], current.shape[1], sr) / 100, 0, 1)[None, :]
                current = ((1 - amount) * current + amount * wet).astype(np.float32)
            elif kind == "delay":
                envelopes = {lane["targetParam"]: automation_envelope(lane, current.shape[1], sr) for lane in active_lanes}
                n_frames = current.shape[1]
                src_f64 = current.astype(np.float64)
                wet = np.zeros_like(src_f64)
                time_env = envelopes.get("delay.time")
                fb_env = envelopes.get("delay.feedback")
                dw_env = envelopes.get("delay.dryWet")
                base_time = float(parameters.get("delay.time", 250.0))
                base_fb = float(parameters.get("delay.feedback", 30.0))
                base_dw = float(parameters.get("delay.dryWet", 20.0))
                step = 256
                for pos in range(0, n_frames, step):
                    end = min(n_frames, pos + step)
                    mid = (pos + end) // 2
                    t_ms = float(np.clip(time_env[mid] if time_env is not None else base_time, 1.0, 2000.0))
                    fb = float(np.clip((fb_env[mid] if fb_env is not None else base_fb) / 100.0, 0.0, 0.85))
                    d = max(1, int(round(t_ms * 0.001 * sr)))
                    sub = pos
                    while sub < end:
                        sub_end = min(end, sub + d)
                        if sub >= d:
                            wet[:, sub:sub_end] = src_f64[:, sub - d : sub_end - d] + fb * wet[:, sub - d : sub_end - d]
                        elif sub_end > d:
                            valid = sub_end - d
                            wet[:, d:sub_end] = src_f64[:, :valid] + fb * wet[:, :valid]
                        sub = sub_end
                amount = np.clip((dw_env if dw_env is not None else np.full(n_frames, base_dw)) / 100.0, 0.0, 1.0)[None, :]
                current = ((1.0 - amount) * src_f64 + amount * wet).astype(np.float32)
                node_delay = 0
            elif kind == "reverb":
                envelopes = {lane["targetParam"]: automation_envelope(lane, current.shape[1], sr) for lane in active_lanes}
                n_frames = current.shape[1]
                src_f64 = current.astype(np.float64)
                dec_env = envelopes.get("reverb.decay")
                dw_env = envelopes.get("reverb.dryWet")
                pre_env = envelopes.get("reverb.preDelay")
                base_dec = float(parameters.get("reverb.decay", 1.2))
                base_dw = float(parameters.get("reverb.dryWet", 20.0))
                base_pre = float(parameters.get("reverb.preDelay", 15.0))
                rev_type = str(parameters.get("reverb.type", "room")).lower()
                type_scale = {"room": 1.0, "plate": 0.82, "chamber": 1.15, "hall": 1.45}.get(rev_type, 1.0)
                comb_ms = [m * type_scale for m in (29.7, 37.1, 41.1, 43.7)]
                wet = np.zeros_like(src_f64)
                step = 256
                for d_ms in comb_ms:
                    d = max(1, int(round(d_ms * 0.001 * sr)))
                    cb = np.zeros_like(src_f64)
                    for pos in range(0, n_frames, step):
                        end = min(n_frames, pos + step)
                        mid = (pos + end) // 2
                        dec_s = float(np.clip(dec_env[mid] if dec_env is not None else base_dec, 0.1, 8.0))
                        g = min(0.85, 10.0 ** (-3.0 * (d_ms * 0.001) / max(0.1, dec_s)))
                        sub = pos
                        while sub < end:
                            sub_end = min(end, sub + d)
                            if sub >= d:
                                cb[:, sub:sub_end] = src_f64[:, sub - d : sub_end - d] + g * cb[:, sub - d : sub_end - d]
                            elif sub_end > d:
                                valid = sub_end - d
                                cb[:, d:sub_end] = src_f64[:, :valid] + g * cb[:, :valid]
                            sub = sub_end
                    wet += cb * 0.25
                pre_ms = float(np.mean(pre_env)) if pre_env is not None else base_pre
                pre = max(0, int(round(pre_ms * 0.001 * sr)))
                if 0 < pre < n_frames:
                    shifted = np.zeros_like(wet)
                    shifted[:, pre:] = wet[:, :-pre]
                    wet = shifted
                amount = np.clip((dw_env if dw_env is not None else np.full(n_frames, base_dw)) / 100.0, 0.0, 1.0)[None, :]
                current = ((1.0 - amount) * src_f64 + amount * wet).astype(np.float32)
                node_delay = 0
            elif kind == "gain" and all(lane["targetParam"] in ("gain.db", "gain.pan") for lane in active_lanes):
                envelopes = {lane["targetParam"]: automation_envelope(lane, current.shape[1], sr) for lane in active_lanes}
                gain = envelopes.get("gain.db", parameters.get("gain.db", 0))
                pan = envelopes.get("gain.pan", parameters.get("gain.pan", 0))
                if parameters.get("gain.mute", False):
                    current = np.zeros_like(current)
                elif "gain.pan" in envelopes or float(parameters.get("gain.pan", 0)) != 0:
                    current = pan_and_gain(current, gain, pan)
                else:
                    current = (current * np.power(10, np.asarray(gain) / 20)).astype(np.float32)
                node_delay = 0
            elif kind == "timing":
                # Variable-length time-stretch cannot be sliced block-by-block; evaluate at midpoint.
                blk_params = timing_parameters(parameters, active_lanes, current.shape[1], sr)
                current, delay = apply_effect(kind, current, sr, blk_params, mode=mode, sidechain_pcm=sidechain, permissions=permissions)
                node_delay = int(delay)
            else:
                current, node_delay = _process_blocks(kind, current, sr, parameters, active_lanes,
                                                      mode, sidechain, permissions, schedule)
        else:
            current, delay = apply_effect(kind, current, sr, parameters, mode=mode, sidechain_pcm=sidechain, permissions=permissions)
            node_delay = int(delay)
        latency += node_delay
        if kind != "external_plugin" and int(node.get("latencySamples", 0)) != node_delay:
            raise ValueError("effect.declaredLatencyMismatch")
        trace_params = {"bands": fixed_eq_bands} if (kind == "parametric_eq" and fixed_eq_bands) else parameters
        if kind == "dynamic_eq" and matching:
            peak = matching[-1].get("rangePeaks", {}).get(node["id"])
            if peak is not None:
                trace_params = {**parameters, "dynamic_eq.range": peak}
        applied.append({"id": node["id"], "type": kind, "mode": mode, "params": trace_params})
    return current, latency, applied


def track_gain_db(node, chain, lanes, vocal_boost_db):
    """Effective fader gain shared by masking analysis and the audio graph."""
    gain = float(node.get("gainDb", node.get("gainDB", 0)))
    if node.get("role") in ("lead_vocal", "dialog", "narration"):
        protected = any(fx["type"] == "gain" and (
            fx["mode"] != "auto" or "gain.db" in fx.get("paramLocks", []) or
            any(lane["effectId"] == fx["id"] and lane["targetParam"] == "gain.db"
                and lane.get("mode") != "off" and lane.get("points") for lane in lanes)
        ) for fx in chain)
        if not protected:
            gain += vocal_boost_db
    return gain


def render_processing_graph(tracks: list[dict[str, Any]], sr: int, buses: list[dict[str, Any]],
                            effects: list[dict[str, Any]], edges: list[dict[str, Any]], lanes: list[dict[str, Any]],
                            actions: dict[str, list[dict[str, Any]]] | None = None, vocal_boost_db: float = 0,
                            plugin_sources: dict[str, dict[str, str]] | None = None,
                            effective_plugin_auto_enabled: bool = True) -> tuple[np.ndarray, int, list[dict[str, Any]]]:
    nodes = {node["id"]: node for node in tracks + buses}
    if len(nodes) != len(tracks) + len(buses):
        raise ValueError("graph.duplicateNode")
    track_ids = {track["id"] for track in tracks}
    frames = max(track["pcm"].shape[-1] + int(track.get("offsetFrames", 0)) for track in tracks)
    if frames <= 0:
        raise ValueError("mix.noAudioInRegion")
    by_effect = {node["id"]: node for node in effects}
    connections = {}
    for track in tracks:
        connections[(track["id"], track["groupBusId"], "audio")] = {"sourceId": track["id"], "destId": track["groupBusId"], "type":"audio", "gainDb":0, "prePost":"post"}
    for bus in buses:
        if bus["parentBusId"] is not None:
            connections[(bus["id"], bus["parentBusId"], "audio")] = {"sourceId":bus["id"], "destId":bus["parentBusId"], "type":"audio", "gainDb":0, "prePost":"post"}
    for edge in edges:
        if edge["enabled"]:
            connections[(edge["sourceId"], edge["destId"], edge["type"])] = edge
    dag = ProcessingDAG()
    dag.nodes.update(nodes)
    incoming = defaultdict(list)
    outgoing_audio = set()
    for edge in connections.values():
        source, destination = edge["sourceId"], edge["destId"]
        if source not in nodes or destination not in nodes:
            raise ValueError("graph.foreignEndpoint")
        if destination in track_ids and edge["type"] != "detector":
            raise ValueError("graph.audioCannotEnterSourceTrack")
        dag.add_edge(source, destination)
        incoming[destination].append(edge)
        if edge["type"] != "detector":
            outgoing_audio.add(source)
    roots = [bus["id"] for bus in buses if bus["id"] not in outgoing_audio and bus["type"] == "master"]
    if not roots:
        raise ValueError("graph.masterOutputMissing")
    outputs = {}
    pre_fader = {}
    trace = []
    def stereo(value):
        return value if value.shape[0] == 2 else np.repeat(value, 2, axis=0)
    for identity in dag.topological_order():
        node = nodes[identity]
        audio_inputs, detector_inputs = [], []
        for edge in incoming[identity]:
            branch, delay = pre_fader[edge["sourceId"]] if edge["prePost"] == "pre" else outputs[edge["sourceId"]]
            branch = stereo(branch) * np.float32(10 ** (edge["gainDb"] / 20))
            (detector_inputs if edge["type"] == "detector" else audio_inputs).append((branch, delay))
        if identity in track_ids:
            original = np.asarray(node["pcm"], dtype=np.float32)
            if original.ndim == 1:
                original = original[None, :]
            current = np.zeros((original.shape[0], frames), dtype=np.float32)
            offset = int(node.get("offsetFrames", 0))
            begin, destination = max(0, -offset), max(0, offset)
            count = min(original.shape[1] - begin, frames - destination)
            if count > 0 and not node.get("muted", node.get("renderMute", False)):
                current[:, destination:destination+count] = original[:, begin:begin+count]
            latency = 0
        elif audio_inputs:
            current, latency = delay_compensate_branches(audio_inputs)
        else:
            current, latency = np.zeros((2, frames), dtype=np.float32), 0
        key = delay_compensate_branches(detector_inputs)[0] if detector_inputs else None
        chain = [by_effect[effect_id] for effect_id in node["effectIds"]]
        current, effect_latency, applied = apply_persisted_chain(
            current, sr, chain, lanes, (actions or {}).get(identity), key, node.get("permissions"),
            plugin_sources=plugin_sources, effective_plugin_auto_enabled=effective_plugin_auto_enabled
        )
        latency += effect_latency
        pre_fader[identity] = current, latency
        gain = track_gain_db(node, chain, lanes, vocal_boost_db if identity in track_ids else 0)
        outputs[identity] = pan_and_gain(current, gain, float(node.get("pan", 0))), latency
        trace.extend({**effect, "targetId":identity} for effect in applied)
    combined, latency = delay_compensate_branches([outputs[identity] for identity in roots])
    aligned = np.zeros((2, frames), dtype=np.float32)
    available = min(frames, combined.shape[1] - latency)
    if available > 0:
        aligned[:, :available] = combined[:, latency:latency+available]
    return aligned, latency, trace
