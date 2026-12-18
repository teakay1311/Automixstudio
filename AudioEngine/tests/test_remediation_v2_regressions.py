"""Targeted regression tests for Remediation v2 (M-01, H-04, L-01)."""
from __future__ import annotations

import base64
from pathlib import Path
from typing import Any

import numpy as np
import pytest

from AudioEngine import mastering, plugin_probe


class _FakeSidechainClient:
    """Fake PluginWorkerClient that records prepare/process_shm calls without spawning a binary."""

    instances: list["_FakeSidechainClient"] = []

    def __init__(self, worker_bin: str | Path) -> None:
        self.worker_bin = worker_bin
        self.prepared_key_ch: int | None = None
        self.key_chunks: list[np.ndarray | None] = []
        self.released = False
        self.shut_down = False
        _FakeSidechainClient.instances.append(self)

    def hello(self) -> dict[str, Any]:
        return {"ok": True}

    def load(self, path: str, fmt: str = "VST3") -> dict[str, Any]:
        return {"ok": True, "name": "FakeSidechain"}

    def prepare(self, sr: int, max_block: int, channels: int, key_channels: int = 0) -> dict[str, Any]:
        self.prepared_key_ch = key_channels
        return {"ok": True, "latencySamples": 0}

    def set_state(self, state_b64: str) -> dict[str, Any]:
        return {"ok": True}

    def set_params(self, params: list[dict[str, Any]]) -> dict[str, Any]:
        return {"ok": True}

    def process_shm(self, pcm: np.ndarray, key_pcm: np.ndarray | None = None) -> tuple[np.ndarray, dict[str, Any]]:
        self.key_chunks.append(None if key_pcm is None else key_pcm.copy())
        return pcm.copy(), {"ok": True, "nonFiniteSamples": 0}

    def release(self) -> dict[str, Any]:
        self.released = True
        return {"ok": True}

    def shutdown(self) -> None:
        self.shut_down = True


def test_m01_process_plugin_node_handles_1d_and_short_tail_key_pcm(monkeypatch: pytest.MonkeyPatch) -> None:
    """M-01: 1D key_pcm must not raise IndexError and short tail chunks must be zero-padded, not dropped."""
    _FakeSidechainClient.instances.clear()
    monkeypatch.setattr(plugin_probe, "PluginWorkerClient", _FakeSidechainClient)

    main_pcm = np.full((2, 700), 0.25, dtype=np.float32)
    key_1d = np.linspace(0.1, 0.9, 600, dtype=np.float32)

    out, lat = plugin_probe.process_plugin_node(
        main_pcm, 48000, "/fake/worker", "/fake/plugin.vst3", key_pcm=key_1d
    )
    assert out.shape == (2, 700)
    assert lat == 0
    client = _FakeSidechainClient.instances[-1]
    assert client.prepared_key_ch == 1
    assert len(client.key_chunks) == 2
    assert client.key_chunks[0] is not None and client.key_chunks[0].shape == (1, 512)
    assert np.allclose(client.key_chunks[0][0], key_1d[:512])
    assert client.key_chunks[1] is not None and client.key_chunks[1].shape == (1, 188)
    assert np.allclose(client.key_chunks[1][0, :88], key_1d[512:600])
    assert np.all(client.key_chunks[1][0, 88:] == 0.0)

    # 2D stereo key shorter than main buffer must also zero-pad tail
    key_2d = np.ones((2, 550), dtype=np.float32) * 0.5
    out2, _ = plugin_probe.process_plugin_node(
        main_pcm, 48000, "/fake/worker", "/fake/plugin.vst3", key_pcm=key_2d
    )
    assert out2.shape == (2, 700)
    client2 = _FakeSidechainClient.instances[-1]
    assert client2.prepared_key_ch == 2
    assert client2.key_chunks[1] is not None and client2.key_chunks[1].shape == (2, 188)
    assert np.allclose(client2.key_chunks[1][:, :38], 0.5)
    assert np.all(client2.key_chunks[1][:, 38:] == 0.0)


def test_h04_content_addressed_state_artifact_and_profile_ids(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    """H-04: Profiles/evidence vary with validation context; identical state bytes share one artifact."""
    dummy_bundle = tmp_path / "DummyGain.vst3"
    dummy_bundle.write_bytes(b"fake-vst3-binary-v1")

    state_holder = {"b64": base64.b64encode(b"baseline-state-A").decode("ascii")}

    class _FakeScanClient:
        def __init__(self, worker_bin: str | Path) -> None:
            self.gain = 1.0

        def hello(self) -> dict[str, Any]:
            return {"ok": True}

        def load(self, path: str, fmt: str = "VST3") -> dict[str, Any]:
            return {"ok": True, "name": "DummyGain", "manufacturer": "Test", "format": fmt}

        def prepare(self, sr: int, max_block: int, channels: int, key_channels: int = 0) -> dict[str, Any]:
            return {"ok": True, "latencySamples": 0}

        def read_params(self) -> dict[str, Any]:
            return {
                "ok": True,
                "parameters": [
                    {"nativeParamId": "0", "name": "Gain", "defaultNormalized": 0.5, "normalized": 0.5, "automatable": True},
                ],
            }

        def get_state(self) -> dict[str, Any]:
            return {"ok": True, "stateBase64": state_holder["b64"]}

        def set_state(self, state_b64: str) -> dict[str, Any]:
            return {"ok": True}

        def reset(self) -> dict[str, Any]:
            return {"ok": True}

        def set_params(self, params: list[dict[str, Any]]) -> dict[str, Any]:
            for p in params:
                self.gain = 0.25 + float(p.get("normalized", 0.5)) * 1.5
            return {"ok": True}

        def process_shm(self, pcm: np.ndarray, key_pcm: np.ndarray | None = None) -> tuple[np.ndarray, dict[str, Any]]:
            return (pcm * self.gain).astype(np.float32), {"ok": True, "nonFiniteSamples": 0}

        def release(self) -> dict[str, Any]:
            return {"ok": True}

        def shutdown(self) -> None:
            pass

    monkeypatch.setattr(plugin_probe, "PluginWorkerClient", _FakeScanClient)

    def _run(state_bytes: bytes, pv_exit: int) -> dict[str, Any]:
        state_holder["b64"] = base64.b64encode(state_bytes).decode("ascii")
        return plugin_probe.probe_plugin_with_worker(
            "/fake/worker",
            str(dummy_bundle),
            fmt="VST3",
            installation_id="inst-test-h04",
            pluginval_hash="a" * 64,
            pluginval_exit=pv_exit,
        )

    res_a = _run(b"baseline-state-A", 0)
    res_b = _run(b"baseline-state-B", 0)
    res_c = _run(b"baseline-state-A", 1)

    prof_a = res_a["profile"]["profileId"]
    prof_b = res_b["profile"]["profileId"]
    prof_c = res_c["profile"]["profileId"]
    art_a = res_a["profile"]["capabilities"][0]["baseline"]["stateArtifactId"]
    art_b = res_b["profile"]["capabilities"][0]["baseline"]["stateArtifactId"]
    art_c = res_c["profile"]["capabilities"][0]["baseline"]["stateArtifactId"]

    assert prof_a != prof_b, "Different baseline state bytes must produce distinct profileId"
    assert art_a != art_b, "Different baseline state bytes must produce distinct stateArtifactId"
    assert prof_a != prof_c, "Different pluginvalExit must produce distinct profileId"
    assert art_a == art_c, "Identical state bytes must reuse the same artifact across validation contexts"


def test_l01_master_audio_accepts_capitalized_style_targets() -> None:
    """L-01: master_audio must normalize capitalized profile names from intent_parser (Warm/Natural)."""
    sr = 48000
    t = np.linspace(0, 0.5, sr // 2, endpoint=False, dtype=np.float32)
    stereo = np.vstack([0.15 * np.sin(2 * np.pi * 440 * t), 0.15 * np.sin(2 * np.pi * 440 * t)])
    for name, expected in (("Warm", "warm"), ("Natural", "natural"), ("Balanced", "balanced"), ("  BRIGHT ", "bright")):
        res = mastering.master_audio(stereo, sr, profile_name=name)
        assert res["pcm"].shape == stereo.shape
        assert res["profile"] == expected


def test_h05_rescan_fail_then_pass_produces_distinct_profile_and_evidence_ids(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """H-05: Identical baseline state + pluginvalExit across a fail->pass rescan must yield distinct profileId and evidenceIds."""
    dummy_bundle = tmp_path / "FlakyGain.vst3"
    dummy_bundle.write_bytes(b"fake-vst3-binary-flaky")
    b64_state = base64.b64encode(b"identical-baseline-state").decode("ascii")
    behavior = {"pass_recipe": False}

    class _FlakyScanClient:
        def __init__(self, worker_bin: str | Path) -> None:
            self.norm = 0.5
            self.gain = 1.0

        def hello(self) -> dict[str, Any]:
            return {"ok": True}

        def load(self, path: str, fmt: str = "VST3") -> dict[str, Any]:
            return {"ok": True, "name": "FlakyGain", "manufacturer": "Test", "format": fmt}

        def prepare(self, sr: int, max_block: int, channels: int, key_channels: int = 0) -> dict[str, Any]:
            return {"ok": True, "latencySamples": 0}

        def read_params(self) -> dict[str, Any]:
            reported = self.norm if behavior["pass_recipe"] else 0.0
            return {
                "ok": True,
                "parameters": [
                    {"nativeParamId": "0", "name": "Gain", "defaultNormalized": 0.5, "normalized": reported, "automatable": True},
                ],
            }

        def get_state(self) -> dict[str, Any]:
            return {"ok": True, "stateBase64": b64_state}

        def set_state(self, state_b64: str) -> dict[str, Any]:
            self.norm = 0.5
            self.gain = 1.0
            return {"ok": True}

        def reset(self) -> dict[str, Any]:
            return {"ok": True}

        def set_params(self, params: list[dict[str, Any]]) -> dict[str, Any]:
            for p in params:
                self.norm = float(p.get("normalized", 0.5))
            return {"ok": True}

        def process_shm(self, pcm: np.ndarray, key_pcm: np.ndarray | None = None) -> tuple[np.ndarray, dict[str, Any]]:
            return (pcm * self.gain).astype(np.float32), {"ok": True, "nonFiniteSamples": 0}

        def release(self) -> dict[str, Any]:
            return {"ok": True}

        def shutdown(self) -> None:
            pass

    monkeypatch.setattr(plugin_probe, "PluginWorkerClient", _FlakyScanClient)

    behavior["pass_recipe"] = False
    res_fail = plugin_probe.probe_plugin_with_worker(
        "/fake/worker",
        str(dummy_bundle),
        fmt="VST3",
        installation_id="inst-test-h05",
        pluginval_hash="b" * 64,
        pluginval_exit=0,
    )

    behavior["pass_recipe"] = True
    res_pass = plugin_probe.probe_plugin_with_worker(
        "/fake/worker",
        str(dummy_bundle),
        fmt="VST3",
        installation_id="inst-test-h05",
        pluginval_hash="b" * 64,
        pluginval_exit=0,
    )

    assert res_fail["profile"]["profileId"] != res_pass["profile"]["profileId"]
    assert res_fail["profile"]["profileHash"] != res_pass["profile"]["profileHash"]
    fail_eids = set(res_fail["profile"]["evidenceIds"])
    pass_eids = set(res_pass["profile"]["evidenceIds"])
    assert fail_eids and pass_eids
    assert fail_eids.isdisjoint(pass_eids), f"Rescan evidenceIds must not collide: {fail_eids & pass_eids}"
    # A changed native report gets independent immutable evidence; this
    # passthrough fixture never proves canonical gain calibration.
    assert res_fail["profile"]["nativeParameters"][0]["currentNormalized"] == 0.0
    assert res_pass["profile"]["nativeParameters"][0]["currentNormalized"] == 0.5
    assert all(c["state"] == "unknown" for c in res_fail["profile"]["capabilities"])
    assert all(c["state"] == "unknown" for c in res_pass["profile"]["capabilities"])
