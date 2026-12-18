"""Python Audio Engine worker process entrypoint (32-bit LE length-prefixed JSON pipe)."""

from __future__ import annotations

import json
import os
import struct
import sys
import hashlib
import time
from typing import Any

import numpy as np
import soundfile as sf

from .ai_adapters import verify_local_model_sha256
from .analyzer import extract_features, measure_loudness_bs1770
from .decision import detect_issues_and_plan
from .dsp import apply_effect
from .exporter import _protect_sources, _temporary_output, export_audio
from .intent_parser import parse_intent
from .io_engine import compute_waveform_pyramid, decode_float32_pcm, sha256_file
from .mastering import MASTERING_PROFILES, master_audio, require_publishable_target
from .mixer import mix_tracks
from .plugin_probe import discover_plugins, probe_plugin_with_worker, rebind_profile_state, resolve_plugin_worker
from .qc import run_qc
from .role_classifier import classify_track_role


def _reject_nonfinite(value: str) -> None:
    raise ValueError("Non-finite JSON number")


def _read_frame() -> dict[str, Any] | None:
    hdr = sys.stdin.buffer.read(4)
    if not hdr:
        return None
    if len(hdr) != 4:
        raise EOFError("Truncated frame header")
    (n,) = struct.unpack("<I", hdr)
    if n == 0 or n > 1_048_576:
        raise ValueError(f"Invalid frame size: {n}")
    payload = sys.stdin.buffer.read(n)
    if len(payload) != n:
        raise EOFError("Truncated frame")
    message = json.loads(payload.decode("utf-8"), parse_constant=_reject_nonfinite)
    if not isinstance(message, dict):
        raise ValueError("Worker request must be an object")
    return message


def _write_frame(obj: dict[str, Any]) -> None:
    raw = json.dumps(obj, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
    if len(raw) > 1_048_576:
        raise ValueError("Worker response exceeds frame limit")
    sys.stdout.buffer.write(struct.pack("<I", len(raw)) + raw)
    sys.stdout.buffer.flush()


def _verify_playback_pair(msg: dict[str, Any]) -> dict[str, Any]:
    """Hash only: pinned hashes are inputs, never replaced with current file hashes."""
    sources, budget = msg.get("sources"), msg.get("timeoutSeconds")
    if (not isinstance(sources, list) or len(sources) != 2
            or not isinstance(budget, (int, float)) or isinstance(budget, bool)
            or not 0 < budget <= 10):
        raise ValueError("playback.invalidPair")
    deadline = time.monotonic() + budget
    hashes = []
    for source in sources:
        if (not isinstance(source, dict) or not isinstance(source.get("path"), str)
                or not os.path.isabs(source["path"]) or not isinstance(source.get("sha256"), str)
                or len(source["sha256"]) != 64 or any(c not in "0123456789abcdef" for c in source["sha256"])):
            raise ValueError("playback.invalidPair")
        with open(source["path"], "rb") as stream:
            before = os.fstat(stream.fileno())
            hasher = hashlib.sha256()
            while True:
                if time.monotonic() >= deadline:
                    raise TimeoutError("playback.verificationTimeout")
                chunk = stream.read(1_048_576)
                if time.monotonic() >= deadline:
                    raise TimeoutError("playback.verificationTimeout")
                if not chunk:
                    break
                hasher.update(chunk)
            after = os.fstat(stream.fileno())
            current = os.stat(source["path"])
        identity = lambda st: (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)
        digest = hasher.hexdigest()
        if identity(before) != identity(after) or identity(after) != identity(current) or digest != source["sha256"]:
            return {"ok": True, "status": "unavailable", "reason": "changed"}
        hashes.append(digest)
    return {"ok": True, "status": "verified", "hashes": hashes}


def _measure_playback_pair(msg: dict[str, Any]) -> dict[str, Any]:
    """Read-only monitor measurements; never analyze/mutate a project or write PCM."""
    sources = msg.get("sources")
    if not isinstance(sources, list) or len(sources) != 2 or not all(isinstance(source, dict) for source in sources):
        raise ValueError("playback.invalidPair")

    def read(index, gain=0.0):
        source = sources[index]
        if not isinstance(source, dict) or not isinstance(source.get("sha256"), str) or len(source["sha256"]) != 64:
            raise ValueError("playback.invalidPair")
        pcm, rate, info = decode_float32_pcm(source["path"])
        if (info.sha256 != source["sha256"] or rate != source.get("rate")
                or info.frames != source.get("frames") or info.channels != source.get("channels")):
            raise ValueError("playback.pairChanged")
        if gain:
            pcm *= np.float32(10 ** (gain / 20))
        return measure_loudness_bs1770(pcm, rate)["integratedLUFS"]

    if any(sources[0].get(key) != sources[1].get(key) for key in ("rate", "frames", "channels")):
        return {"ok": True, "status": "unavailable", "reason": "format"}
    levels = [read(0), read(1)]
    if any(value is None or not np.isfinite(value) for value in levels):
        return {"ok": True, "status": "unavailable", "reason": "unmeasured"}
    target = min(levels)
    gains = [target - level for level in levels]
    if min(gains) < -12:
        return {"ok": True, "status": "unavailable", "reason": "range"}
    # Recheck only the attenuated side; the other side is already measured at unity.
    for index, gain in enumerate(gains):
        if gain and ((level := read(index, gain)) is None or not np.isfinite(level) or abs(level - target) > 0.1):
            return {"ok": True, "status": "unavailable", "reason": "unmeasured"}
    if any(sha256_file(source["path"]) != source["sha256"] for source in sources):
        raise ValueError("playback.pairChanged")
    return {"ok": True, "status": "ready", "method": "bs1770_pair_v1",
            "lufsA": levels[0], "lufsB": levels[1], "gainA": gains[0], "gainB": gains[1]}


def handle_request(msg: dict[str, Any]) -> dict[str, Any]:
    expected_tok = os.environ.get("AUDIOSTUDIO_LAUNCH_TOKEN")
    if expected_tok and msg.get("launchToken") != expected_tok:
        return {"ok": False, "error": "LAUNCH_TOKEN_MISMATCH"}

    op = msg.get("op", "")
    if op == "hello":
        return {"ok": True, "version": "6.0", "seq": msg.get("seq", 0)}
    if op == "playback.measurePair":
        return _measure_playback_pair(msg)
    if op == "playback.verifyPair":
        return _verify_playback_pair(msg)
    if op == "asset.import":
        pcm, sr, info = decode_float32_pcm(msg["path"], target_sr=msg.get("targetSR"))
        wave = compute_waveform_pyramid(pcm)
        return {
            "ok": True,
            "sha256": info.sha256,
            "sampleRate": sr,
            "channels": info.channels,
            "frames": info.frames,
            "durationSec": round(info.frames / float(sr), 4),
            "bytes": os.path.getsize(msg["path"]) if os.path.isfile(msg["path"]) else 0,
            "format": info.format_name,
            "waveform": {"minMax240": wave, "peaks64": [max(abs(lo), abs(hi)) for lo, hi in compute_waveform_pyramid(pcm, bins=64)]},
        }
    if op == "analysis.run":
        pcm, sr, info = decode_float32_pcm(msg["path"])
        feats = extract_features(pcm, sr, scope_id=msg.get("trackId", "track"))
        role = classify_track_role(msg["path"], feats, locked_role=msg.get("lockedRole"))
        plan = detect_issues_and_plan(msg.get("trackId", "track"), role["role"], feats, intensity=float(msg.get("intensity", 50.0)))
        return {"ok": True, "sha256": info.sha256, "features": feats, "role": role, "plan": plan}
    if op == "intent.parse":
        return {"ok": True, "intent": parse_intent(msg.get("text", ""), msg.get("goals"))}
    if op == "effect.preview":
        pcm, sr, _ = decode_float32_pcm(msg["path"])
        out, lat = apply_effect(msg["effectId"], pcm, sr, params=msg.get("params"), mode=msg.get("mode", "auto"))
        return {"ok": True, "latencySamples": lat, "peakDBFS": float(20.0 * np.log10(max(float(np.max(np.abs(out))), 1e-12)))}
    if op == "processing.render":
        from .snapshot_renderer import render_snapshot
        return render_snapshot(
            msg["snapshot"],
            msg["sources"],
            msg["directory"],
            plugin_sources=msg.get("pluginSources"),
            model_sources=msg.get("modelSources"),
            preview_region=msg.get("previewRegion"),
            force_fast=bool(msg.get("forceFast", False)),
            include_preview_baseline=msg.get("includePreviewBaseline") is True,
        )
    if op == "processing.plan":
        tracks_in = msg.get("tracks", [])
        intent = msg.get("intent") or {}
        plans = []
        for idx, tr in enumerate(tracks_in):
            pcm, sr, _ = decode_float32_pcm(tr["path"])
            feats = extract_features(pcm, sr, scope_id=tr.get("id", f"track_{idx}"))
            role = classify_track_role(tr["path"], feats, locked_role=tr.get("role") if tr.get("roleLocked") is True else None)
            plans.append(detect_issues_and_plan(tr.get("id", f"track_{idx}"), role["role"], feats, intensity=float(intent.get("intensity", 50.0))))
        return {"ok": True, "plans": plans, "profiles": sorted(MASTERING_PROFILES.keys())}
    if op == "processing.mix":
        tracks_in = msg.get("tracks", [])
        out_path = msg["outputPath"]
        source_paths = [tr["path"] for tr in tracks_in]
        _protect_sources(out_path, source_paths)
        loaded = []
        sr_ref = int(msg.get("sampleRate", 48000))
        for idx, tr in enumerate(tracks_in):
            pcm, sr, _ = decode_float32_pcm(tr["path"], target_sr=sr_ref)
            loaded.append({
                "id": tr.get("id", f"track_{idx}"),
                "pcm": pcm,
                "role": tr.get("role", "other"),
                "gainDB": float(tr.get("gainDB", 0.0)),
                "pan": float(tr.get("pan", 0.0)),
                "muted": bool(tr.get("muted", False)),
                "offsetFrames": int(tr.get("offsetFrames", round(float(tr.get("offsetMs", 0.0)) * sr_ref / 1000.0))),
            })
        res = mix_tracks(loaded, sr_ref, quality_mode=msg.get("qualityMode", "Smart"), goals=msg.get("goals"))
        parent = os.path.dirname(os.path.abspath(out_path))
        os.makedirs(parent, exist_ok=True)
        with _temporary_output(parent, ".wav") as temp:
            sf.write(temp, res["pcm"].T, sr_ref, format="WAV", subtype="FLOAT")
            if not np.isfinite(res["pcm"]).all():
                raise ValueError("processing.nonfiniteOutput")
            written = sf.info(temp)
            if written.frames != res["pcm"].shape[1] or written.samplerate != sr_ref:
                raise ValueError("processing.invalidOutput")
            with open(temp, "rb") as stream:
                os.fsync(stream.fileno())
            _protect_sources(out_path, source_paths)
            os.replace(temp, out_path)
        return {
            "ok": True,
            "outputPath": out_path,
            "sampleRate": sr_ref,
            "latencySamples": res["latencySamples"],
            "candidatesEvaluated": res["candidatesEvaluated"],
            "score": res["score"],
            "maskingFindings": res["maskingFindings"],
        }
    if op == "processing.master":
        pcm, sr, _ = decode_float32_pcm(msg["inputPath"])
        ref_pcm = None
        if msg.get("referencePath"):
            ref_pcm, _, _ = decode_float32_pcm(msg["referencePath"], target_sr=sr)
        res = master_audio(
            pcm,
            sr,
            profile_name=msg.get("profile", "streaming_balanced"),
            reference_pcm=ref_pcm,
            target_lufs_override=msg.get("targetLUFS"),
            tp_max_override=msg.get("tpMaxDB"),
        )
        qc_res = run_qc(res["pcm"], sr, target_lufs=res["safeLoudnessTargetLUFS"], tp_max_db=res["tpMaxDB"])
        require_publishable_target(res, qc_res)
        out_path = msg["outputPath"]
        _protect_sources(out_path, [msg["inputPath"]] + ([msg["referencePath"]] if msg.get("referencePath") else []))
        parent = os.path.dirname(os.path.abspath(out_path))
        os.makedirs(parent, exist_ok=True)
        with _temporary_output(parent, ".wav") as temp:
            sf.write(temp, res["pcm"].T, sr, format="WAV", subtype="FLOAT")
            os.replace(temp, out_path)
        return {
            "ok": True,
            "outputPath": out_path,
            "profile": res["profile"],
            "achievedLUFS": res["achievedLUFS"],
            "truePeakDBTP": res["truePeakDBTP"],
            "steppedDown": res["steppedDown"],
            "safeLoudnessTargetLUFS": res["safeLoudnessTargetLUFS"],
            "reference": res["reference"],
            "qc": qc_res,
        }
    if op == "qc.run":
        pcm, sr, _ = decode_float32_pcm(msg["path"])
        return {"ok": True, "qc": run_qc(pcm, sr, target_lufs=float(msg.get("targetLUFS", -14.0)), tp_max_db=float(msg.get("tpMaxDB", -1.0)))}
    if op == "export.run":
        pcm, sr, info = decode_float32_pcm(msg["inputPath"])
        if msg.get("expectedInputHash") and info.sha256 != msg["expectedInputHash"]:
            raise ValueError("export.inputArtifactChanged")
        channels = int(msg.get("channels", pcm.shape[0]))
        if channels not in (1, 2):
            raise ValueError("export.invalidChannels")
        if channels == 1 and pcm.shape[0] == 2:
            pcm = np.mean(pcm, axis=0, keepdims=True)
        elif channels == 2 and pcm.shape[0] == 1:
            pcm = np.repeat(pcm, 2, axis=0)
        exp = export_audio(
            pcm,
            sr,
            dest_path=msg["destPath"],
            fmt=msg.get("format", "WAV"),
            target_sr=int(msg.get("sampleRate", 48000)),
            bit_depth=int(msg.get("bitDepth", 24)),
            tp_max_db=float(msg.get("tpMaxDB", -1.0)),
            source_paths=[msg["inputPath"], *msg.get("sourcePaths", [])],
            bitrate_kbps=msg.get("bitrateKbps"),
        )
        return {"ok": True, "export": exp}
    if op == "model.verify":
        return verify_local_model_sha256(msg["path"], msg["expectedSha256"])
    if op == "plugin.discover":
        return {"ok": True, "plugins": discover_plugins(msg.get("customRoots"))}
    if op == "plugin.rebindProfile":
        return {"ok": True, "profile": rebind_profile_state(msg["profile"], msg["stateArtifactId"], msg["stateHash"])}
    if op == "plugin.probe":
        probe = probe_plugin_with_worker(
            resolve_plugin_worker(msg.get("workerBin")),
            msg["path"],
            fmt=msg.get("format", "VST3"),
            installation_id=msg.get("installationId"),
            pluginval_hash=msg.get("pluginvalHash"),
            pluginval_exit=msg.get("pluginvalExit"),
            native_id=msg.get("nativeId"),
        )
        return {"ok": True, "probe": probe}
    if op == "shutdown":
        return {"ok": True, "bye": True}
    return {"ok": False, "error": f"UNKNOWN_OP:{op}"}


def main() -> int:
    if hasattr(os, "setpgid") and os.getpgrp() != os.getpid():
        os.setpgid(0, 0)
    while True:
        try:
            msg = _read_frame()
        except (ValueError, EOFError, UnicodeError):
            _write_frame({"ok": False, "error": "INVALID_FRAME"})
            return 1
        if msg is None:
            break
        try:
            resp = handle_request(msg)
        except Exception as exc:
            resp = {"ok": False, "error": str(exc)}
        resp["seq"] = msg.get("seq")
        token = os.environ.get("AUDIOSTUDIO_LAUNCH_TOKEN", "")
        if not token or msg.get("launchToken") == token:
            resp["launchToken"] = token
        try:
            _write_frame(resp)
        except (TypeError, ValueError):
            # A failed serialization must not leave half a frame on the pipe.
            failure = {"ok": False, "error": "INVALID_RESPONSE", "seq": msg.get("seq") if type(msg.get("seq")) is int else None}
            if not token or msg.get("launchToken") == token:
                failure["launchToken"] = token
            _write_frame(failure)
        if msg.get("op") == "shutdown" and resp.get("ok") is True:
            break
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
