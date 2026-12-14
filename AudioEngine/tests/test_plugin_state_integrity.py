"""Snapshot render pins must select and verify the exact effect instance state."""
import base64
import hashlib
from pathlib import Path

import numpy as np
import pytest

from AudioEngine import plugin_probe, worker_main
from AudioEngine.graph import apply_persisted_chain


def node(effect_id, state, fingerprint):
    return {"id": effect_id, "type": "external_plugin", "mode": "manual", "params": {}, "paramLocks": [],
            "pluginPin": {"installationId": "same-installation", "fingerprint": fingerprint, "format": "VST3",
                          "stateArtifactId": effect_id + "-state", "stateHash": hashlib.sha256(state).hexdigest()}}


def context(tmp_path):
    bundle = tmp_path / "Demo.vst3"
    bundle.mkdir()
    (bundle / "binary").write_bytes(b"qa-bundle")
    return bundle, plugin_probe.bundle_sha256(bundle)


def test_same_installation_keeps_distinct_effect_states(tmp_path, monkeypatch):
    bundle, fingerprint = context(tmp_path)
    sources = {"same-installation": {"locatorToken": str(bundle)}}
    chain = []
    expected = [b"state-one", b"state-two"]
    for index, state in enumerate(expected):
        effect_id = "effect-" + str(index)
        state_path = tmp_path / (effect_id + ".bin")
        state_path.write_bytes(state)
        sources["effect:" + effect_id] = {"locatorToken": str(bundle), "statePath": str(state_path)}
        chain.append(node(effect_id, state, fingerprint))
    seen = []
    def process(pcm, sr, worker_bin, plugin_path, **kwargs):
        raw = kwargs.get("state_b64")
        seen.append(base64.b64decode(raw) if raw else None)
        return pcm, 0
    monkeypatch.setattr(plugin_probe, "process_plugin_node", process)
    pcm = np.ones((2, 128), dtype=np.float32) * 0.1
    actual, latency, _ = apply_persisted_chain(pcm, 48000, chain, [], plugin_sources=sources)
    assert seen == expected
    assert latency == 0 and np.array_equal(actual, pcm)


@pytest.mark.parametrize("damage", ["missing", "changed-state", "changed-plugin"])
def test_damaged_pin_stops_before_loading_plugin(tmp_path, monkeypatch, damage):
    bundle, fingerprint = context(tmp_path)
    state = b"original-state"
    state_path = tmp_path / "state.bin"
    if damage != "missing":
        state_path.write_bytes(b"wrong" if damage == "changed-state" else state)
    if damage == "changed-plugin":
        (bundle / "binary").write_bytes(b"replacement")
    calls = []
    def process(pcm, *args, **kwargs):
        calls.append(True)
        return pcm, 0
    monkeypatch.setattr(plugin_probe, "process_plugin_node", process)
    with pytest.raises(ValueError):
        apply_persisted_chain(np.zeros((2, 128), np.float32), 48000, [node("effect", state, fingerprint)], [],
                              plugin_sources={"same-installation": {"locatorToken": str(bundle), "statePath": str(state_path)}})
    assert calls == []


def test_missing_plugin_has_no_valid_fingerprint(tmp_path):
    with pytest.raises((FileNotFoundError, ValueError)):
        plugin_probe.bundle_sha256(tmp_path / "missing.vst3")


def test_probe_cannot_select_an_arbitrary_worker_executable(tmp_path, monkeypatch):
    calls = []
    monkeypatch.delenv("AUDIOSTUDIO_LAUNCH_TOKEN", raising=False)
    monkeypatch.setattr(worker_main, "probe_plugin_with_worker", lambda *args, **kwargs: calls.append(args))
    with pytest.raises(ValueError):
        worker_main.handle_request({"op": "plugin.probe", "workerBin": "/bin/sh", "path": str(tmp_path)})
    assert calls == []
