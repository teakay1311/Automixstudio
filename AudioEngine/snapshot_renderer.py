"""Execute a frozen native project snapshot, preserving source bytes and task scope."""
from __future__ import annotations
import hashlib
import os
from contextlib import ExitStack
from pathlib import Path
import numpy as np
import soundfile as sf
from .ai_adapters import run_separation_or_fallback, verify_local_model_sha256
from .canonical_json import canonical_sha256
from .decision import detect_issues_and_plan
from .analyzer import analyze_audio
from .exporter import _protect_sources, _publish_exclusive, _temporary_output
from .graph import render_processing_graph
from .io_engine import sha256_file, MAX_PROJECT_SECONDS, compute_waveform_pyramid, decode_float32_pcm
from .mastering import master_audio, require_publishable_target
from .mixer import _preview_fader_mix, _preview_track, mix_tracks
from .qc import run_qc

_RESTORATIVE_EFFECTS = {
    "dc_offset", "dehum", "denoise", "noise_reduction",
    "declick", "decrackle", "declip", "dereverb", "highpass_cleanup",
}


def _track_permissions_from_intent(intent: dict, track_id: str, asset_sha256: str) -> dict:
    perms: dict = {"pitch": False, "timing": False}
    raw = intent.get("permissions", [])
    if isinstance(raw, list):
        for entry in raw:
            if not isinstance(entry, dict):
                continue
            if entry.get("trackId") != track_id or not entry.get("allowed", False):
                continue
            if entry.get("sourceHash") and entry.get("sourceHash") != asset_sha256:
                continue
            kind = entry.get("kind")
            if kind in ("pitch", "timing"):
                perms[kind] = True
                if isinstance(entry.get("region"), dict):
                    perms[f"{kind}_region"] = entry["region"]
    elif isinstance(raw, dict):
        perms["pitch"] = bool(raw.get("pitch", False))
        perms["timing"] = bool(raw.get("timing", False))
    return perms


def _local_region(region: dict, origin: int) -> dict:
    return {**region, **{key: max(0, int(region[key]) - origin)
                         for key in ("startFrame", "endFrame") if key in region}}


def _needs_preview_context(snapshot: dict, effects: dict, assets: dict) -> bool:
    """Can an active graph node move audio across the preview window?

    Feedback can carry an arbitrarily old sample and a stretch may shift every
    later node. A local crop is not a checkpoint for either state. Keep lanes,
    consent and offsets in project time until the chain has finished.
    """
    if snapshot["intent"]["task"] == "separate_only":
        return False  # This task intentionally renders a dry graph.
    if snapshot["intent"]["task"] == "mix_only":
        # The mixer's peak is measured before applying its single 0.89 scale.
        # An off-window peak or automatic action can change the whole mix.
        return True
    if snapshot["intent"]["task"] in ("mix_master", "master_only"):
        # Loudness, limiter and reference decisions belong to the same full
        # programme as the final master, not a separately normalized excerpt.
        return True
    automated = {lane["effectId"] for lane in snapshot["automation"]
                 if lane.get("mode") != "off" and lane.get("points")}
    for target in snapshot["tracks"] + snapshot["buses"]:
        for effect_id in target["effectIds"]:
            node = effects[effect_id]
            if node["mode"] == "off":
                continue
            params = node["params"]
            if node["type"] in ("pitch","noise_reduction","breath","offset_phase","parallel_compression"):
                return True
            if node["type"] in ("delay", "reverb") and (
                    params.get(node["type"] + ".dryWet", 20) or effect_id in automated):
                return True
            if node["type"] == "timing" and "assetId" in target:
                permissions = _track_permissions_from_intent(
                    snapshot["intent"], target["id"], assets[target["assetId"]]["sha256"])
                if permissions["timing"] and (params.get("timing.stretch", 100) != 100
                                               or effect_id in automated):
                    return True
    return False


def _preview_baseline(snapshot, loaded, sr, start, length):
    """Monitor-only A, never part of a version, export or mastered recipe."""
    if snapshot["project"].get("type") == "full_song" and len(loaded) == 1:
        track = loaded[0]
        pcm = _preview_track(track["pcm"], int(track.get("offsetFrames", 0)), start, start + length)
        return np.repeat(pcm, 2, axis=0) if pcm.shape[0] == 1 else pcm

    # Keep the existing mixer's routing, faders, pan, mutes and gain lanes.
    # Never run processing/plugin/model chains on the comparison side.
    faders = {node["id"]: node for node in snapshot["effects"] if node["type"] == "gain"}
    lanes = [lane for lane in snapshot["automation"] if lane["effectId"] in faders]
    def dry(node):
        return {**node, "effectIds": [key for key in node["effectIds"] if key in faders]}
    buses = [dry(bus) for bus in snapshot["buses"]]
    baseline, _, _ = _preview_fader_mix(
        [dry(track) for track in loaded], sr, buses, list(faders.values()),
        snapshot["edges"], lanes, start, length)
    return baseline


def render_snapshot(
    snapshot: dict,
    sources: dict[str, str],
    directory: str,
    *,
    plugin_sources: dict[str, dict[str, str]] | None = None,
    model_sources: dict[str, str] | None = None,
    preview_region: dict | None = None,
    force_fast: bool = False,
    include_preview_baseline: bool = False,
) -> dict:
    from .pitch_time import backend_stamp
    processing_backend=backend_stamp()
    unhashed = dict(snapshot)
    expected = unhashed.pop("snapshotHash")
    if canonical_sha256(unhashed) != expected:
        raise ValueError("snapshot.hashMismatch")
    sr = int(snapshot["project"]["sampleRate"])
    intent = snapshot["intent"]
    task = intent["task"]
    assets = {x["id"]: x for x in snapshot["assets"]}
    effects = {x["id"]: x for x in snapshot["effects"]}
    project_context = False
    preroll = origin = 0
    if isinstance(preview_region, dict):
        start = int(preview_region.get("startFrame", 0))
        end = int(preview_region.get("endFrame", start + sr * 15))
        if start < 0 or end <= start or end > sr * MAX_PROJECT_SECONDS:
            raise ValueError("processing.invalidPreviewRegion")
        project_context = _needs_preview_context(snapshot, effects, assets)
        if not project_context:
            # A short warm-up is sufficient for the ordinary windowed path.
            preroll = min(start, 2 * sr) if effects or snapshot["automation"] else 0
            origin = start - preroll
        if origin:
            # Runtime-only copies: lane points and consent stay in project time on disk.
            snapshot = {**snapshot, "automation": [
                {**lane, "_previewOrigin": origin} for lane in snapshot["automation"]
            ]}
            for key, node in effects.items():
                param = node["type"] + ".region"
                params = node.get("params", {})
                if param in ("pitch.region", "timing.region") and isinstance(params.get(param), dict):
                    effects[key] = {**node, "params": {**params, param: _local_region(params[param], origin)}}
            snapshot["effects"] = list(effects.values())
    loaded = []
    baseline_tracks = []
    for track in snapshot["tracks"]:
        asset = assets[track["assetId"]]
        pcm, _, info = decode_float32_pcm(sources[asset["id"]], target_sr=sr)
        if info.sha256 != asset["sha256"]:
            raise ValueError("snapshot.sourceChanged")
        permissions = _track_permissions_from_intent(intent, track["id"], asset["sha256"])
        if include_preview_baseline and isinstance(preview_region, dict):
            # Keep the same decoded project clock even for locally cropped B.
            baseline_tracks.append({**track, "pcm": pcm})
        if isinstance(preview_region, dict) and not project_context:
            offset = int(track.get("offsetFrames", 0))
            track_end = end
            if "endFrame" not in preview_region:
                # Auto preview stops at the last track, not 15 s of padded silence.
                track_end = min(end, max(start + 1, offset + pcm.shape[1]))
            pcm = _preview_track(pcm, offset, origin, track_end)
            track = {**track, "offsetFrames": 0}
            for key in ("pitch_region", "timing_region"):
                if origin and key in permissions:
                    permissions[key] = _local_region(permissions[key], origin)
        track_start = int(track.get("offsetFrames", 0))
        permissions["_trackBounds"] = (track_start, track_start + pcm.shape[1])
        loaded.append({**track, "pcm":pcm, "gainDB":track["gainDb"], "muted":track["renderMute"],
                       "effects":[effects[x] for x in track["effectIds"]], "permissions":permissions})
    if task == "master_only" and len(loaded) != 1:
        raise ValueError("processing.masterOnlyRequiresStereoSource")
    reference = None
    reference_strength = intent.get("referenceStrength", 50)
    reference_id = intent.get("referenceId")
    reference_options = {}
    if reference_id is not None:
        master_ids = {bus["id"] for bus in snapshot["buses"] if bus["type"] == "master"}
        bindings = [node for node in effects.values() if node["type"] == "reference"
                    and node["targetId"] in master_ids
                    and node.get("params", {}).get("reference.referenceId") == reference_id]
        if bindings:
            # An inactive duplicate must not veto an active binding based on insertion order.
            node = next((item for item in reversed(bindings) if item["mode"] != "off"), bindings[-1])
            params = node.get("params", {})
            bound_ids = {item["id"] for item in bindings}
            snapshot = {**snapshot, "effects": [
                {**item, "mode": "off"} if item["id"] in bound_ids else item
                for item in snapshot["effects"]
            ]}
            reference_strength = 0 if node["mode"] == "off" else params.get("reference.strength", reference_strength)
            cap = float(params.get("reference.maxCorrection", 3.0))
            if params.get("reference.preserveDynamics", True):
                cap = min(cap, 3.0)
            reference_options["reference_max_correction"] = cap
    if task in ("mix_master", "master_only") and reference_id is not None and reference_strength > 0:
        if reference_id not in assets or reference_id not in sources:
            raise ValueError("snapshot.referenceMissing")
        if any(track["assetId"] == reference_id for track in snapshot["tracks"]):
            raise ValueError("snapshot.referenceCannotBeTimelineSource")
        reference, _, info = decode_float32_pcm(sources[reference_id], target_sr=sr)
        if info.sha256 != assets[reference_id]["sha256"]:
            raise ValueError("snapshot.referenceChanged")
    mode = "Fast" if force_fast else {"fast":"Fast", "smart":"Smart", "professional":"Professional"}[intent["mode"]]
    out = Path(directory)
    out.mkdir(parents=True, exist_ok=True)
    protected = list(sources.values())
    outputs = []

    def publish(items, length):
        baseline = {}
        if include_preview_baseline and isinstance(preview_region, dict):
            original = _preview_baseline(snapshot, baseline_tracks, sr, start, length)
            if original.shape != (2, length) or not np.isfinite(original).all():
                raise ValueError("processing.invalidPreviewRegion")
            items.append(("baseline", original))
        for kind, _ in items:
            path = out / (kind + ".wav")
            _protect_sources(str(path), protected)
            if os.path.lexists(path):
                raise ValueError("processing.outputAlreadyExists")

        # Stage all bytes and metadata first. Keep descriptors open through rollback
        # so a replacement at the same path can never be mistaken for our inode.
        with ExitStack() as stack:
            staged = []
            for kind, pcm in items:
                path = out / (kind + ".wav")
                temp = stack.enter_context(_temporary_output(str(out), ".wav"))
                sf.write(temp, pcm.T, sr, format="WAV", subtype="FLOAT")
                info = sf.info(temp)
                if (info.frames, info.channels, info.samplerate) != (pcm.shape[1], pcm.shape[0], sr):
                    raise ValueError("processing.invalidWorkerResult")
                metadata = {"path": str(path), "sha256": sha256_file(temp),
                            "frames": info.frames, "rate": info.samplerate, "channels": info.channels}
                if kind == "baseline":
                    baseline["previewBaseline"] = metadata
                else:
                    peaks = [round(max(abs(lo), abs(hi)), 5) for lo, hi in compute_waveform_pyramid(pcm, bins=64)]
                    outputs.append({**metadata, "type": kind, "bytes": os.path.getsize(temp), "peaks64": peaks})
                staged.append((temp, path, os.lstat(temp)))
            published = []
            try:
                for temp, path, identity in staged:
                    try:
                        _publish_exclusive(temp, str(path))
                    except FileExistsError as exc:
                        raise ValueError("processing.outputAlreadyExists") from exc
                    published.append((path, identity))
            except BaseException as error:
                for path, identity in published:
                    try:
                        if os.path.samestat(identity, path.lstat()):
                            path.unlink()
                    except FileNotFoundError:
                        pass
                    except OSError as cleanup:
                        error.add_note(f"Rollback failed for {path}: {cleanup}")
                raise
        return baseline

    if task == "separate_only":
        sep_path = None
        sep_sha = None
        for pin in snapshot.get("modelPins") or []:
            if not isinstance(pin, dict):
                continue
            mid = str(pin.get("modelId", ""))
            sha = str(pin.get("sha256", ""))
            cand_path = (model_sources or {}).get(mid)
            if cand_path and sha and ("sep" in mid.lower() or "demucs" in mid.lower() or len(snapshot.get("modelPins") or []) == 1):
                sep_path, sep_sha = cand_path, sha
                break
        if not sep_path or not sep_sha:
            verified_models = snapshot.get("verifiedModels") or intent.get("verifiedModels") or {}
            sep_model = verified_models.get("separation") if isinstance(verified_models, dict) else None
            if isinstance(sep_model, dict):
                sep_path = sep_model.get("path")
                sep_sha = sep_model.get("sha256")
        if not sep_path or not sep_sha:
            raise ValueError("processing.verifiedSeparationModelRequired")
        ver = verify_local_model_sha256(sep_path, sep_sha)
        if not ver.get("ok"):
            raise ValueError("processing.verifiedSeparationModelRequired")
        dry_tracks = [{**tr, "effectIds": []} for tr in loaded]
        dry_buses = [{**b, "effectIds": []} for b in snapshot["buses"]]
        src_pcm, _, _ = render_processing_graph(
            dry_tracks, sr, dry_buses, [], snapshot["edges"], [], plugin_sources=plugin_sources
        )
        if preroll:
            src_pcm = src_pcm[:, preroll:]
        sep_res = run_separation_or_fallback(src_pcm, sr, model_path=sep_path, expected_sha256=sep_sha)
        stems = []
        for stem_name, stem_pcm in sep_res["stems"].items():
            st = stem_pcm if stem_pcm.ndim == 2 else np.vstack([stem_pcm, stem_pcm])
            stems.append((f"stem_{stem_name}", st.astype(np.float32, copy=False)))
        qc = run_qc(src_pcm, sr, target_lufs=-14.0, tp_max_db=intent["loudness"]["maxTruePeakDBTP"])
        return {**publish(stems, src_pcm.shape[1]), "ok":True,"processingBackend":processing_backend,"snapshotHash":expected,"task":task,"outputs":outputs,"qc":qc,
                "achievedLUFS":qc.get("integratedLUFS"),"truePeakDBTP":qc.get("truePeakDBTP"),
                "mix":{"candidatesEvaluated":0,"separationMode":sep_res.get("mode")},"master":{}}
    effective_plugin_auto = bool(snapshot.get("effectivePluginAutoEnabled", True)) if ("effectivePluginAutoEnabled" in snapshot) else True
    if task == "restore_only":
        proposals = {}
        for tr in loaded:
            feats = analyze_audio(tr["pcm"], sr)
            plan = detect_issues_and_plan(tr["id"], tr.get("role", "other"), feats,
                                          permissions=tr.get("permissions"), intensity=intent["intensity"])
            proposals[tr["id"]] = [a for a in plan.get("actions", []) if a.get("effect") in _RESTORATIVE_EFFECTS]
        mixed, latency, trace = render_processing_graph(loaded, sr, snapshot["buses"], snapshot["effects"],
                                                        snapshot["edges"], snapshot["automation"], actions=proposals,
                                                        plugin_sources=plugin_sources,
                                                        effective_plugin_auto_enabled=effective_plugin_auto)
        mix_result = {"pcm":mixed, "latencySamples":latency, "candidatesEvaluated":0, "appliedEffects":trace}
    elif task == "master_only":
        mixed, latency, trace = render_processing_graph(loaded, sr, snapshot["buses"], snapshot["effects"],
                                                        snapshot["edges"], snapshot["automation"],
                                                        plugin_sources=plugin_sources,
                                                        effective_plugin_auto_enabled=effective_plugin_auto)
        mix_result = {"pcm":mixed, "latencySamples":latency, "candidatesEvaluated":0, "appliedEffects":trace}
    else:
        mix_result = mix_tracks(loaded, sr, quality_mode=mode, goals=intent["goals"], buses=snapshot["buses"], effects=snapshot["effects"],
                                edges=snapshot["edges"], automation=snapshot["automation"], intensity=intent["intensity"],
                                plugin_sources=plugin_sources,
                                effective_plugin_auto_enabled=effective_plugin_auto,
                                _preview=project_context and task == "mix_only")
        mixed = mix_result["pcm"]
    if preroll:
        mixed = mixed[:, preroll:]
    # Trim only the published buffers and QC input. Mastering still sees the
    # same context as a full render, including shifted material past the cut.
    def publication_window(pcm):
        if not project_context:
            return pcm
        stop = end if "endFrame" in preview_region else min(end, max(start + 1, pcm.shape[1]))
        return _preview_track(pcm, 0, start, stop)

    result_pcm = publication_window(mixed) if task != "master_only" else mixed
    if project_context and task == "mix_only":
        # The full candidate is no longer needed while QC measures this slice.
        del mixed, mix_result["pcm"]
    pending = []
    if task != "master_only":
        pending.append(("restored_audio" if task == "restore_only" else "mix", result_pcm))
    target = intent["loudness"]["targetLUFS"]
    ceiling = intent["loudness"]["maxTruePeakDBTP"]
    master = None
    if task in ("mix_master", "master_only"):
        master = master_audio(mixed, sr, profile_name=intent["styleTarget"], target_lufs_override=target, tp_max_override=ceiling,
                              reference_pcm=reference, reference_strength=reference_strength, **reference_options)
        result_pcm = publication_window(master["pcm"])
        target = master["safeLoudnessTargetLUFS"]
        pending.append(("master", result_pcm))
    qc = run_qc(result_pcm, sr, target_lufs=target if target is not None else -14, tp_max_db=ceiling)
    if master is not None and preview_region is None:
        require_publishable_target(master, qc)
    return {**publish(pending, result_pcm.shape[1]), "ok":True,"processingBackend":processing_backend,"snapshotHash":expected,"task":task,"outputs":outputs,"qc":qc,
            "achievedLUFS":qc.get("integratedLUFS"),"truePeakDBTP":qc.get("truePeakDBTP"),
            "mix":{k:v for k,v in mix_result.items() if k != "pcm"},
            "master":{k:v for k,v in (master or {}).items() if k != "pcm"}}
