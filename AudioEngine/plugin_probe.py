"""Third-Party Plugin Discovery, POSIX Shm Worker Client, Acoustic Probe & Semantic Gate (`V6.1`)."""

from __future__ import annotations

import hashlib
import copy
import json
import mmap
import os
import select
import secrets
import signal
import struct
import subprocess
import time
from pathlib import Path
from typing import Any

import numpy as np

from Plugin_Engine import semantic_validator

REPO_ROOT = Path(__file__).resolve().parent.parent
ALIASES_PATH = REPO_ROOT / "Plugin_Engine" / "registries" / "parameter_aliases.json"
RECIPES_PATH = REPO_ROOT / "Plugin_Engine" / "registries" / "capability_recipes.json"
AUTO_V1_RECIPES = {"gain", "parametric_eq", "compressor", "limiter"}


def resolve_plugin_worker(requested: str | Path | None = None) -> Path:
    """Resolve executables from host-owned development/bundle locations only."""
    candidates = [REPO_ROOT / "PluginWorker", REPO_ROOT.parent / "PluginWorker"] + [
        REPO_ROOT / "NativeWorkers/build/PluginWorker_artefacts" / suffix
        for suffix in ("Release/PluginWorker", "Debug/PluginWorker", "PluginWorker")
    ] + [REPO_ROOT / "NativeWorkers/build/PluginWorker"]
    allowed = [p.resolve() for p in candidates if p.is_file() and os.access(p, os.X_OK)]
    if requested is not None:
        if not isinstance(requested, (str, Path)) or Path(requested).resolve() not in allowed:
            raise ValueError("plugin.untrustedWorker")
        return Path(requested).resolve()
    if not allowed:
        raise ValueError("plugin.workerUnavailable")
    return allowed[0]


def load_parameter_aliases() -> dict[str, dict[str, Any]]:
    data = json.loads(ALIASES_PATH.read_text(encoding="utf-8"))
    return {e["canonicalId"]: e for e in data.get("entries", [])}


def load_capability_recipes() -> dict[str, Any]:
    data = json.loads(RECIPES_PATH.read_text(encoding="utf-8"))
    return data.get("recipes", {})


def bundle_sha256(path: str | Path) -> str:
    """Compute deterministic SHA-256 fingerprint for a plugin bundle directory or file."""
    p = Path(path)
    h = hashlib.sha256()
    def add_file(file_path: Path) -> None:
        with file_path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1_048_576), b""):
                h.update(chunk)
    if p.is_file():
        add_file(p)
        return h.hexdigest()
    if p.is_dir():
        for root, dirs, files in os.walk(p):
            dirs.sort()
            for fn in sorted(files):
                fp = Path(root) / fn
                rel = fp.relative_to(p).as_posix()
                h.update(rel.encode("utf-8"))
                add_file(fp)
        return h.hexdigest()
    raise FileNotFoundError(str(p))


def discover_plugins(custom_roots: list[str] | None = None, *, scanned_roots: list[str] | None = None) -> list[dict[str, Any]]:
    """Discover installed macOS VST3 and AUv2 plugin bundles cleanly."""
    roots: list[tuple[str, Path]] = [
        ("VST3", Path("/Library/Audio/Plug-Ins/VST3")),
        ("VST3", Path.home() / "Library/Audio/Plug-Ins/VST3"),
        ("AUv2", Path("/Library/Audio/Plug-Ins/Components")),
        ("AUv2", Path.home() / "Library/Audio/Plug-Ins/Components"),
    ]
    for r in custom_roots or []:
        rp = Path(r)
        if rp.is_dir():
            roots.extend([("VST3", rp), ("AUv2", rp)])

    found: list[dict[str, Any]] = []
    seen_paths: set[str] = set()
    for fmt, root in roots:
        if not root.exists():
            continue
        ext = ".vst3" if fmt == "VST3" else ".component"
        try:
            entries = sorted(root.iterdir())
        except OSError:
            continue
        if scanned_roots is not None:
            scanned_roots.append(str(root.resolve()))
        for entry in entries:
            if entry.suffix.lower() != ext:
                continue
            resolved = str(entry.resolve())
            if resolved in seen_paths:
                continue
            seen_paths.add(resolved)
            name = entry.stem
            identity_key = f"{fmt}:{name}:{resolved}"
            plugin_id = "plg-" + hashlib.sha256(identity_key.encode("utf-8")).hexdigest()[:16]
            try:
                fp = bundle_sha256(resolved)
                avail = "present"
            except OSError:
                fp = None
                avail = "missing"
            found.append({
                "pluginId": plugin_id,
                "name": name,
                "format": fmt,
                "nativeId": resolved,
                "identityKey": identity_key,
                "locatorToken": resolved,
                "fingerprint": fp,
                "availability": avail,
            })
    return found


class PluginWorkerClient:
    """Client for the C++20 JUCE `PluginWorker` binary over 32-bit LE length-prefixed JSON + POSIX shm."""

    MAX_FRAME_BYTES = 1_048_576

    def __init__(self, worker_bin: str | Path, launch_token: str | None = None, timeout_seconds: float = 5.0) -> None:
        if not np.isfinite(timeout_seconds) or timeout_seconds <= 0:
            raise ValueError("Invalid PluginWorker timeout")
        self.worker_bin = str(worker_bin)
        self.launch_token = launch_token or secrets.token_hex(16)
        self.timeout_seconds = timeout_seconds
        self._sequence = 1
        self._audio_shm = None
        env = os.environ.copy()
        env["AUDIOSTUDIO_LAUNCH_TOKEN"] = self.launch_token
        self.proc = subprocess.Popen(
            [self.worker_bin],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            env=env,
            bufsize=0,
            start_new_session=True,
        )
        os.set_blocking(self.proc.stdin.fileno(), False)
        os.set_blocking(self.proc.stdout.fileno(), False)

    def _stop(self) -> None:
        if self.proc.poll() is None:
            try:
                os.killpg(self.proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            except PermissionError:
                # Some hosts deny a group signal while its leader is exiting.
                # Reap/close our child without hiding the original IPC error.
                try:
                    self.proc.kill()
                except ProcessLookupError:
                    pass
            self.proc.wait(timeout=1)
        for handle in (self.proc.stdin, self.proc.stdout):
            if handle is not None and not handle.closed:
                handle.close()
        self._close_audio_shm()

    def _close_audio_shm(self) -> None:
        shm, self._audio_shm = self._audio_shm, None
        if shm is not None:
            try:
                shm.close()
            finally:
                try:
                    shm.unlink()
                except FileNotFoundError:
                    pass

    @staticmethod
    def _ready(fd: int, writing: bool, deadline: float) -> None:
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("PluginWorker request timed out")
            try:
                readable, writable, _ = select.select([] if writing else [fd], [fd] if writing else [], [], remaining)
            except InterruptedError:
                continue
            if readable or writable:
                return

    @classmethod
    def _read_exact(cls, fd: int, count: int, deadline: float) -> bytes:
        data = bytearray()
        while len(data) < count:
            cls._ready(fd, False, deadline)
            try:
                chunk = os.read(fd, min(65536, count - len(data)))
            except BlockingIOError:
                continue
            if not chunk:
                raise RuntimeError("PluginWorker truncated response frame")
            data.extend(chunk)
        return bytes(data)

    def _call(self, payload: dict[str, Any]) -> dict[str, Any]:
        if self.proc.poll() is not None or self.proc.stdin is None or self.proc.stdout is None:
            raise RuntimeError("PluginWorker is not running")
        req = dict(payload)
        req["launchToken"] = self.launch_token
        sequence = self._sequence
        req["seq"] = sequence
        raw = json.dumps(req, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
        if len(raw) > self.MAX_FRAME_BYTES:
            raise ValueError("PluginWorker request frame exceeds 1 MiB")
        if not np.isfinite(self.timeout_seconds) or self.timeout_seconds <= 0:
            raise ValueError("Invalid PluginWorker timeout")
        self._sequence += 1
        deadline = time.monotonic() + self.timeout_seconds
        try:
            frame = memoryview(struct.pack("<I", len(raw)) + raw)
            fd = self.proc.stdin.fileno()
            while frame:
                self._ready(fd, True, deadline)
                try:
                    written = os.write(fd, frame)
                except BlockingIOError:
                    continue
                if written <= 0:
                    raise RuntimeError("PluginWorker closed request pipe")
                frame = frame[written:]
            fd = self.proc.stdout.fileno()
            (size,) = struct.unpack("<I", self._read_exact(fd, 4, deadline))
            if not 0 < size <= self.MAX_FRAME_BYTES:
                raise RuntimeError("PluginWorker response frame exceeds limit")
            response = json.loads(self._read_exact(fd, size, deadline).decode("utf-8"),
                                  parse_constant=lambda value: (_ for _ in ()).throw(ValueError("Non-finite JSON: " + value)))
            if not isinstance(response, dict) or response.get("launchToken") != self.launch_token or type(response.get("seq")) is not int or response["seq"] != sequence:
                raise RuntimeError("PluginWorker response authentication/correlation failed")
            return response
        except Exception:
            self._stop()
            raise

    def hello(self) -> dict[str, Any]:
        return self._call({"op": "hello"})

    def load(self, path: str, fmt: str = "", native_id: str | None = None) -> dict[str, Any]:
        request = {"op": "load", "path": path, "format": fmt}
        if native_id:
            request["nativeId"] = native_id
        return self._call(request)

    def prepare(self, sr: int = 48000, block_size: int = 512, channels: int = 2, key_channels: int = 0) -> dict[str, Any]:
        return self._call({
            "op": "prepare",
            "sampleRate": sr,
            "blockSize": block_size,
            "channels": channels,
            "keyChannels": int(key_channels),
        })

    def read_params(self) -> dict[str, Any]:
        return self._call({"op": "readParams"})

    def set_params(self, params: list[dict[str, Any]]) -> dict[str, Any]:
        return self._call({"op": "setParams", "params": params})

    def get_state(self) -> dict[str, Any]:
        return self._call({"op": "getState"})

    def set_state(self, state_b64: str) -> dict[str, Any]:
        return self._call({"op": "setState", "stateBase64": state_b64})

    def process_shm(self, pcm: np.ndarray, key_pcm: np.ndarray | None = None) -> tuple[np.ndarray, dict[str, Any]]:
        """Process planar float32 LE audio via POSIX shm [main][key][out] (mode 0600, <=4096 frames, <=98304 bytes)."""
        arr = np.ascontiguousarray(pcm, dtype=np.float32)
        if arr.ndim == 1:
            arr = arr[None, :]
        channels, frames = arr.shape
        key_arr: np.ndarray | None = None
        key_channels = 0
        if key_pcm is not None:
            key_arr = np.ascontiguousarray(key_pcm, dtype=np.float32)
            if key_arr.ndim == 1:
                key_arr = key_arr[None, :]
            if key_arr.shape[1] != frames:
                padded = np.zeros((key_arr.shape[0], frames), dtype=np.float32)
                copy_n = min(frames, key_arr.shape[1])
                padded[:, :copy_n] = key_arr[:, :copy_n]
                key_arr = padded
            key_channels = min(2, key_arr.shape[0])
            key_arr = np.ascontiguousarray(key_arr[:key_channels, :], dtype=np.float32)

        if not 1 <= frames <= 4096 or not 1 <= channels <= 2 or not np.isfinite(arr).all():
            raise ValueError("POSIX shm block exceeds contract limit (<=4096 frames, <=2 channels)")
        if key_arr is not None and not np.isfinite(key_arr).all():
            raise ValueError("POSIX shm sidechain block contains non-finite samples")
        main_bytes = channels * frames * 4
        key_bytes = key_channels * frames * 4
        out_bytes_len = channels * frames * 4
        total_bytes = main_bytes + key_bytes + out_bytes_len
        if total_bytes > 98304:
            raise ValueError("POSIX shm block exceeds 98304 bytes")

        from multiprocessing import shared_memory
        if self._audio_shm is None:
            self._audio_shm = shared_memory.SharedMemory(create=True, size=98304)
        shm = self._audio_shm
        shm_name = "/" + shm.name
        try:
            shm.buf[:main_bytes] = arr.tobytes(order="C")
            if key_arr is not None and key_bytes > 0:
                shm.buf[main_bytes : main_bytes + key_bytes] = key_arr.tobytes(order="C")
            shm.buf[main_bytes + key_bytes : total_bytes] = b"\x00" * out_bytes_len
            resp = self._call({
                "op": "process",
                "shmName": shm_name,
                "frames": frames,
                "channels": channels,
                "layout": "tri_region",
                "keyChannels": key_channels,
            })
            if not resp.get("ok"):
                return arr, resp
            out_bytes = bytes(shm.buf[main_bytes + key_bytes : total_bytes])
            out_arr = np.frombuffer(out_bytes, dtype=np.float32).reshape((channels, frames)).copy()
            return out_arr, resp
        except Exception:
            self._close_audio_shm()
            raise

    def reset(self) -> dict[str, Any]:
        return self._call({"op": "reset"})

    def release(self) -> dict[str, Any]:
        try:
            return self._call({"op": "release"})
        finally:
            self._close_audio_shm()

    def shutdown(self) -> dict[str, Any]:
        try:
            return self._call({"op": "shutdown"})
        finally:
            self._close_audio_shm()
            try:
                self.proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self._stop()
            for handle in (self.proc.stdin, self.proc.stdout):
                if handle is not None and not handle.closed:
                    handle.close()


def validate_profile_fail_closed(
    profile: dict[str, Any],
    evidence_records: list[dict[str, Any]],
    installation: dict[str, Any] | None = None,
) -> tuple[bool, str]:
    """Mandatory fail-closed semantic gate (`Plugin_Engine/semantic_validator.py`)."""
    try:
        ok = semantic_validator.profile(profile, evidence_records, installation=installation)
        return bool(ok), "VERIFIED"
    except Exception as exc:
        return False, str(exc)


def _rms_db(x: np.ndarray) -> float:
    val = float(np.sqrt(np.mean(np.square(x.astype(np.float64)))))
    return 20.0 * float(np.log10(max(val, 1e-12)))


def probe_plugin_with_worker(
    worker_bin: str | Path,
    plugin_path: str,
    fmt: str = "VST3",
    installation_id: str | None = None,
    pluginval_hash: str | None = None,
    pluginval_exit: int | None = None,
    native_id: str | None = None,
) -> dict[str, Any]:
    """Run isolated baseline checks; unmeasured canonical calibration stays unknown."""
    client = PluginWorkerClient(worker_bin)
    scan_events: list[dict[str, Any]] = []
    observations: list[dict[str, Any]] = []
    evidence_records: list[dict[str, Any]] = []
    try:
        t0 = time.monotonic()
        hello = client.hello()
        scan_events.append({"stage": "hello", "ok": bool(hello.get("ok")), "elapsedMs": round((time.monotonic() - t0) * 1000, 1)})
        if not hello.get("ok"):
            return {"ok": False, "quarantined": False, "support": "incompatible", "error": hello.get("error", "hello_failed"), "scanEvents": scan_events}
        loaded = client.load(plugin_path, fmt=fmt, **({"native_id": native_id} if native_id else {}))
        scan_events.append({"stage": "load", "ok": bool(loaded.get("ok")), "name": loaded.get("name")})
        if not loaded.get("ok"):
            return {"ok": False, "quarantined": False, "support": "incompatible", "error": loaded.get("error", "load_failed"), "scanEvents": scan_events}
        prep = client.prepare(48000, 1024, 2)
        scan_events.append({"stage": "prepare", "ok": bool(prep.get("ok")), "latencySamples": prep.get("latencySamples", 0)})
        if not prep.get("ok"):
            client.release()
            return {"ok": False, "quarantined": False, "support": "incompatible", "error": prep.get("error", "prepare_failed"), "scanEvents": scan_events}
        params = client.read_params()
        state = client.get_state()
        state_roundtrip = False
        state_b64 = state.get("stateBase64", "") if state.get("ok") else ""
        if state.get("ok"):
            sr_resp = client.set_state(state_b64)
            state_roundtrip = bool(sr_resp.get("ok"))

        # 2-repeat deterministic POSIX shm acoustic block probe + held-out multi-tone block (1024 frames)
        t = np.arange(1024, dtype=np.float32) / 48000.0
        tone = np.vstack([0.25 * np.sin(2.0 * np.pi * 440.0 * t), 0.25 * np.sin(2.0 * np.pi * 440.0 * t)]).astype(np.float32)
        heldout = np.vstack([
            0.15 * np.sin(2.0 * np.pi * 220.0 * t) + 0.10 * np.sin(2.0 * np.pi * 2400.0 * t),
            0.15 * np.sin(2.0 * np.pi * 220.0 * t) + 0.10 * np.sin(2.0 * np.pi * 2400.0 * t),
        ]).astype(np.float32)
        stimulus_hash = hashlib.sha256(tone.tobytes() + heldout.tobytes()).hexdigest()

        out1, r1 = client.process_shm(tone)
        client.reset()
        out2, r2 = client.process_shm(tone)
        out_ho, r_ho = client.process_shm(heldout)
        client.reset()

        repeat_max_diff = float(np.max(np.abs(out1 - out2))) if (r1.get("ok") and r2.get("ok")) else 1.0
        non_finite = int(r1.get("nonFiniteSamples", 0)) + int(r2.get("nonFiniteSamples", 0)) + int(r_ho.get("nonFiniteSamples", 0))
        observations.append({
            "kind": "smoke_2repeat",
            "repeatMaxDiff": round(repeat_max_diff, 6),
            "nonFiniteSamples": non_finite,
            "rmsOut1DB": round(_rms_db(out1), 3),
            "rmsHeldoutDB": round(_rms_db(out_ho), 3),
        })

        aliases = load_parameter_aliases()
        recipes = load_capability_recipes()
        param_list = params.get("parameters", [])
        matched_aliases: list[dict[str, Any]] = []
        matched_by_canonical: dict[str, dict[str, Any]] = {}
        for p in param_list:
            pname = str(p.get("name", "")).lower()
            matched_effects_for_p: set[str] = set()
            for cid, entry in aliases.items():
                if cid in matched_by_canonical:
                    continue
                eff_prefix = cid.split(".")[0]
                if eff_prefix in matched_effects_for_p:
                    continue
                if any(a.lower() in pname for a in entry.get("aliases", [])):
                    rec = {"nativeParamId": str(p["nativeParamId"]), "canonicalId": cid, "name": p["name"]}
                    matched_aliases.append(rec)
                    matched_by_canonical[cid] = rec
                    matched_effects_for_p.add(eff_prefix)

        # Evaluate 4 V1 auto capability recipes (gain, parametric_eq, compressor, limiter)
        inst_id = installation_id or ("inst-" + hashlib.sha256(plugin_path.encode("utf-8")).hexdigest()[:16])
        fingerprint = bundle_sha256(plugin_path)
        import base64
        state_raw_bytes = base64.b64decode(state_b64, validate=True) if state_b64 else b""
        baseline_hash = hashlib.sha256(state_raw_bytes).hexdigest()
        now_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        import platform
        env_obj = {
            "osBuild": platform.mac_ver()[0] or platform.release() or "macOS",
            "architecture": platform.machine(),
            "hostBuild": "6.1.0",
            "juceRevision": str(hello.get("juceRevision") or "unknown"),
            "pluginvalHash": pluginval_hash,
            "pluginvalVersion": "2.0.0" if pluginval_hash else None,
            "testPolicyVersion": "1.0.0",
            "ontologyVersion": "1.0.0",
            "dependencyHashes": {},
            "externalStateKnown": bool(state_roundtrip),
            "processMode": "isolated",
        }
        env_hash = semantic_validator.digest(env_obj)
        ctx = {
            "sampleRate": 48000,
            "channels": 2,
            "blockFrames": 1024,
            "sidechain": False,
            "processingMode": "offline",
            "modeConditions": [],
            "tempoBPM": 120.0,
            "transport": "stopped",
            "mainInputChannels": 2,
            "outputChannels": 2,
            "keyChannels": 0,
        }
        ev_scope = hashlib.sha256(f"{inst_id}:{fingerprint}:{env_hash}:{baseline_hash}:{pluginval_exit}".encode("utf-8")).hexdigest()[:16]
        run_salt = hashlib.sha256(f"{ev_scope}:{time.time_ns()}:{repeat_max_diff:.6f}:{non_finite}".encode("utf-8")).hexdigest()[:8]

        latency_error = None
        if state_b64:
            client.set_state(state_b64)
        client.reset()
        declared_latency = prep.get("latencySamples")
        imp_len = max(8192, (int(declared_latency) + 1024) if isinstance(declared_latency, int) and declared_latency >= 0 else 8192)
        imp_len = min(imp_len, 48000)
        impulse = np.zeros((2, imp_len), dtype=np.float32)
        impulse[:, 0] = 0.25
        imp_out = np.zeros_like(impulse)
        imp_ok = True
        for pos in range(0, imp_len, 1024):
            seg_end = min(imp_len, pos + 1024)
            seg_out, seg_res = client.process_shm(impulse[:, pos:seg_end])
            if not seg_res.get("ok") or not np.isfinite(seg_out).all():
                imp_ok = False
                break
            imp_out[:, pos:seg_end] = seg_out
        if (imp_ok and np.isfinite(imp_out).all()
                and float(np.max(np.abs(imp_out))) > 1e-8
                and isinstance(declared_latency, int) and 0 <= declared_latency < imp_len):
            latency_error = abs(int(np.argmax(np.max(np.abs(imp_out), axis=0))) - declared_latency)

        recipes_evaluated: list[dict[str, Any]] = []
        capabilities: list[dict[str, Any]] = []
        for eff_type in sorted(AUTO_V1_RECIPES):
            recipe = recipes.get(eff_type)
            if not recipe or not recipe.get("autoEnabled"):
                continue
            req_keys = set(recipe.get("required", []))
            avail_keys = {k for k in matched_by_canonical if k.split(".")[0] == eff_type}
            if not req_keys.issubset(avail_keys):
                continue

            # Names and normalized readback cannot establish physical units or
            # a canonical conversion curve. Keep hypotheses separate from proof.
            cap_evidence_ids: list[str] = []
            cap_mappings: list[dict[str, Any]] = []
            observations.append({"kind": "calibration_pending", "effectType": eff_type,
                                 "reason": "canonical_conversion_and_acoustic_response_not_measured"})

            # Measure acoustic recipe metrics across 2 repeats for all 4 V1 recipes
            for rep in (0, 1):
                if state_b64:
                    client.set_state(state_b64)
                client.reset()
                y_rep, r_rep = client.process_shm(tone)
                y_ho_rep, r_ho_rep = client.process_shm(heldout)
                ch_delta = abs(_rms_db(y_rep[0:1]) - _rms_db(y_rep[1:2]))
                metric_vals: dict[str, float | None] = {
                    "pluginval_exit": float(pluginval_exit) if pluginval_exit is not None else None,
                    "host_smoke": 1.0 if (r_rep.get("ok") and int(r_rep.get("nonFiniteSamples", 0)) == 0) else 0.0,
                    "state_roundtrip": 1.0 if state_roundtrip else 0.0,
                    "latency_error_samples": latency_error,
                    "isolation": None,
                    "heldout": 1.0 if (r_ho_rep.get("ok") and bool(np.all(np.isfinite(y_ho_rep)))) else 0.0,
                    "unintended_channel_delta_db": ch_delta,
                }
                for m_id, th in recipe["metrics"].items():
                    if m_id == "mapping_roundtrip_normalized":
                        continue
                    actual_v = metric_vals.get(m_id)
                    passed = actual_v is not None and (th["min"] is None or actual_v >= th["min"]) and (th["max"] is None or actual_v <= th["max"])
                    eid = f"ev-{ev_scope}-{run_salt}-{eff_type}-{m_id}-r{rep}"
                    evidence_records.append({
                        "evidenceId": eid, "installationId": inst_id, "fingerprint": fingerprint,
                        "environmentHash": env_hash, "testId": f"{eff_type}.{m_id}",
                        "context": ctx, "baselineHash": baseline_hash,
                        "recipeVersion": recipe["version"], "metricId": m_id,
                        "stimulusHash": stimulus_hash, "mappingKey": None, "canonicalValue": None,
                        "repeatIndex": rep, "expected": th,
                        "actual": {"value": round(actual_v, 6), "unit": th["unit"]} if actual_v is not None else None,
                        "outcome": "inconclusive" if actual_v is None else ("pass" if passed else "fail"),
                        "reason": "not_measured" if actual_v is None else (None if passed else f"{m_id}_out_of_tolerance"),
                        "logArtifactId": None, "createdAt": now_iso,
                    })
                    cap_evidence_ids.append(eid)

            cap_state = "unknown"
            capabilities.append({
                "capabilityId": f"cap-{eff_type}", "effectType": eff_type, "state": cap_state,
                "scopes": ["track", "bus", "master"],
                "isolationVerified": False,
                "baseline": {
                    "stateArtifactId": f"plugin-state-{baseline_hash}",
                    "stateHash": baseline_hash,
                    "nativeParams": {},
                    "disabledModules": [],
                    "generation": 0,
                },
                "mappings": cap_mappings, "fixedCanonical": {}, "modeConditions": [],
                "contexts": [ctx], "evidenceIds": cap_evidence_ids,
            })
            recipes_evaluated.append({"effectType": eff_type, "state": cap_state, "evidenceCount": len(cap_evidence_ids)})
            observations.append({"kind": f"recipe_{eff_type}", "state": cap_state, "evidenceCount": len(cap_evidence_ids)})

        client.release()
        scan_events.append({"stage": "release", "ok": True, "recipesEvaluated": len(recipes_evaluated)})

        native_descriptors = [
            {
                "nativeParamId": str(p.get("nativeParamId", "")),
                "title": str(p.get("name", "")).strip() or f"Parameter {p.get('nativeParamId', '')}",
                "unit": str(p.get("unit", p.get("label", ""))) or None,
                "group": None,
                "defaultNormalized": float(p.get("defaultNormalized", p.get("defaultValue", 0.0))),
                "currentNormalized": float(p.get("normalized", p.get("value", 0.0))),
                "plainMin": None,
                "plainMax": None,
                "stepCount": int(p.get("stepCount", 0)) or None,
                "readOnly": bool(p.get("readOnly", False)),
                "automatable": bool(p.get("automatable", True)),
                "hidden": bool(p.get("hidden", False)),
                "meter": bool(p.get("meter", False)),
                "generation": 0,
                "enumLabels": [],
            }
            for p in param_list
        ]
        profile_obj: dict[str, Any] = {
            "profileId": f"prof-{ev_scope}",
            "installationId": inst_id,
            "fingerprint": fingerprint,
            "environment": env_obj,
            "environmentHash": env_hash,
            "schemaVersion": 2,
            "testPolicyVersion": "1.0.0",
            "createdAt": now_iso,
            "nativeParameters": native_descriptors,
            "capabilities": capabilities,
            "evidenceIds": [e["evidenceId"] for e in evidence_records],
        }
        content_digest = semantic_validator.digest({k: v for k, v in profile_obj.items() if k not in ("profileId", "profileHash")})
        profile_obj["profileId"] = f"prof-{content_digest[:16]}"
        profile_obj["profileHash"] = semantic_validator.digest({k: v for k, v in profile_obj.items() if k != "profileHash"})

        ok_all = bool(r1.get("ok") and r2.get("ok") and r_ho.get("ok") and non_finite == 0)
        has_verified_cap = any(c["state"] == "verified" for c in capabilities)
        sem_ok = False
        sem_reason = "no_verified_auto_capability"
        if ok_all and has_verified_cap:
            sem_ok, sem_reason = validate_profile_fail_closed(profile_obj, evidence_records)

        support = "auto" if (ok_all and has_verified_cap and sem_ok) else ("manual" if ok_all else "incompatible")
        return {
            "ok": ok_all,
            "quarantined": False,
            "processResp": r1,
            "name": loaded.get("name"),
            "manufacturer": loaded.get("manufacturer"),
            "format": loaded.get("format"),
            "latencySamples": prep.get("latencySamples", 0),
            "numParameters": len(param_list),
            "stateRoundtrip": state_roundtrip,
            "repeatMaxDiff": round(repeat_max_diff, 6),
            "nonFiniteSamples": non_finite,
            "matchedAliases": matched_aliases[:16],
            "shmRoundtripFinite": bool(np.all(np.isfinite(out1)) and np.all(np.isfinite(out_ho))),
            "recipesEvaluated": recipes_evaluated,
            "semanticVerified": sem_ok,
            "semanticReason": sem_reason,
            "profile": profile_obj,
            "evidenceRecords": evidence_records,
            "observations": observations,
            "scanEvents": scan_events,
            "baselineStateBase64": state_b64,
            "support": support,
        }
    except Exception as exc:
        scan_events.append({"stage": "error", "error": str(exc)})
        return {"ok": False, "quarantined": True, "support": "incompatible", "error": str(exc), "scanEvents": scan_events}
    finally:
        try:
            client.shutdown()
        except Exception:
            try:
                client.proc.kill()
            except Exception:
                pass


def rebind_profile_state(profile: dict, artifact_id: str, state_hash: str) -> dict:
    """Bind a draft profile to the store's existing content identity before persistence."""
    semantic_validator.validate(profile, "profile")
    if (not isinstance(artifact_id, str) or not 1 <= len(artifact_id) <= 128
            or not isinstance(state_hash, str) or len(state_hash) != 64
            or profile["profileHash"] != semantic_validator.digest({k: v for k, v in profile.items() if k != "profileHash"})):
        raise ValueError("plugin.invalidDraftProfile")
    rebound = copy.deepcopy(profile)
    for capability in rebound["capabilities"]:
        if capability["baseline"]["stateHash"] != state_hash:
            raise ValueError("plugin.stateHashMismatch")
        capability["baseline"]["stateArtifactId"] = artifact_id
    content = semantic_validator.digest({k: v for k, v in rebound.items() if k not in ("profileId", "profileHash")})
    rebound["profileId"] = "prof-" + content[:16]
    rebound["profileHash"] = semantic_validator.digest({k: v for k, v in rebound.items() if k != "profileHash"})
    return rebound


def process_plugin_node(
    pcm: np.ndarray,
    sr: int,
    worker_bin: str | Path,
    plugin_path: str,
    fmt: str = "VST3",
    params: list[dict[str, Any]] | None = None,
    state_b64: str | None = None,
    key_pcm: np.ndarray | None = None,
    native_id: str | None = None,
) -> tuple[np.ndarray, int]:
    """Render an entire audio buffer through a third-party VST3/AUv2 plugin in 512-frame POSIX shm chunks."""
    arr = pcm.astype(np.float32) if pcm.ndim == 2 else np.vstack([pcm, pcm]).astype(np.float32)
    if arr.shape[0] == 1:
        arr = np.vstack([arr, arr])
    n_frames = arr.shape[1]
    client = PluginWorkerClient(worker_bin)
    try:
        hello_resp = client.hello()
        if not hello_resp.get("ok") or (hello_resp.get("version") is not None and hello_resp.get("version") != "6.1"):
            raise RuntimeError(f"Plugin worker handshake failed: {hello_resp}")
        ld = client.load(plugin_path, fmt=fmt, **({"native_id": native_id} if native_id else {}))
        if not ld.get("ok"):
            raise RuntimeError(f"Plugin load failed: {ld}")
        key_arr = (
            (key_pcm[None, :] if key_pcm.ndim == 1 else key_pcm[:2]).astype(np.float32)
            if key_pcm is not None
            else None
        )
        key_ch = int(key_arr.shape[0]) if key_arr is not None else 0
        block_size = 512
        prep = client.prepare(sr, block_size, 2, key_channels=key_ch)
        if not prep.get("ok"):
            raise RuntimeError(f"Plugin prepare failed: {prep}")
        lat = int(prep.get("latencySamples", 0))
        if state_b64 is not None:
            st_resp = client.set_state(state_b64)
            if not st_resp.get("ok"):
                raise RuntimeError("Plugin state restore failed")
            if isinstance(st_resp.get("latencySamples"), int):
                lat = int(st_resp["latencySamples"])
        if params:
            sp_resp = client.set_params(params)
            if not sp_resp.get("ok"):
                raise RuntimeError("Plugin parameter update failed")
            if isinstance(sp_resp.get("latencySamples"), int):
                lat = int(sp_resp["latencySamples"])
        if not 0 <= lat <= sr * 30:
            raise ValueError("Plugin latency exceeds supported 30-second bound")
        total_frames = n_frames + lat
        out = np.zeros((arr.shape[0], total_frames), dtype=np.float32)
        pos = 0
        while pos < total_frames:
            end = min(total_frames, pos + block_size)
            chunk = np.zeros((arr.shape[0], end - pos), dtype=np.float32)
            available = max(0, min(n_frames, end) - pos)
            if available:
                chunk[:, :available] = arr[:, pos:pos + available]
            key_chunk = None
            if key_arr is not None:
                chunk_len = end - pos
                seg = key_arr[:, pos:min(end, key_arr.shape[1])]
                if seg.shape[1] < chunk_len:
                    padded = np.zeros((key_ch, chunk_len), dtype=np.float32)
                    if seg.shape[1] > 0:
                        padded[:, :seg.shape[1]] = seg
                    key_chunk = padded
                else:
                    key_chunk = seg
            proc_chunk, resp = client.process_shm(chunk, key_pcm=key_chunk)
            if not resp.get("ok"):
                raise RuntimeError(f"Plugin process failed: {resp}")
            if resp.get("nonFiniteSamples", 0) != 0 or proc_chunk.shape != chunk.shape or not np.isfinite(proc_chunk).all():
                raise RuntimeError("Plugin returned invalid or non-finite audio")
            out[:, pos:end] = proc_chunk
            pos = end
        client.release()
        return out, lat
    finally:
        try:
            client.shutdown()
        except Exception:
            try:
                client.proc.kill()
            except Exception:
                pass
