"""Subsystem 5 Verification: C++20/JUCE PluginWorker, POSIX Shm, Discovery, Aliases & Fail-Closed Semantic Gate."""

from __future__ import annotations

import hashlib
import os
from pathlib import Path

import pytest

from AudioEngine.plugin_probe import (
    AUTO_V1_RECIPES,
    bundle_sha256,
    discover_plugins,
    load_capability_recipes,
    load_parameter_aliases,
    probe_plugin_with_worker,
    validate_profile_fail_closed,
)


def _find_plugin_worker() -> Path | None:
    root = Path(__file__).resolve().parent.parent.parent
    for rel in [
        "NativeWorkers/build/PluginWorker_artefacts/PluginWorker",
        "NativeWorkers/build/PluginWorker_artefacts/Debug/PluginWorker",
        "NativeWorkers/build/PluginWorker_artefacts/Release/PluginWorker",
        "NativeWorkers/build/PluginWorker",
    ]:
        p = root / rel
        if p.exists() and os.access(p, os.X_OK):
            return p
    return None


def test_discovery_aliases_and_4_v1_recipes() -> None:
    plugins = discover_plugins()
    assert isinstance(plugins, list)
    if plugins:
        sha = bundle_sha256(plugins[0]["locatorToken"])
        assert len(sha) == 64

    aliases = load_parameter_aliases()
    assert "gain.db" in aliases
    recipes = load_capability_recipes()
    for r in AUTO_V1_RECIPES:
        assert r in recipes
        assert recipes[r]["autoEnabled"] is True


def test_semantic_validator_fail_closed_gate() -> None:
    # Missing/corrupted profile must fail closed (never auto-enable)
    ok, reason = validate_profile_fail_closed({"profileId": "bad"}, [])
    assert ok is False
    assert len(reason) > 0


def test_live_plugin_worker_posix_shm_roundtrip() -> None:
    worker = _find_plugin_worker()
    if worker is None:
        pytest.skip("PluginWorker binary not built yet")

    plugins = discover_plugins()
    if not plugins:
        pytest.skip("No VST3/AUv2 plugins installed on host")

    # Prefer a real effect plugin (e.g., Ozone 12 Equalizer VST3) rather than system codec AUs
    preferred = [p for p in plugins if "Ozone 12 Equalizer" in p["name"]]
    vst3 = [p for p in plugins if p["format"] == "VST3"]
    target = preferred[0] if preferred else (vst3[0] if vst3 else plugins[0])
    res = probe_plugin_with_worker(worker, target["locatorToken"], fmt=target["format"])
    assert res["ok"] is True, f"Probe failed: {res}"
    assert res["shmRoundtripFinite"] is True
    assert res["support"] == "manual"  # Fail-closed without full 2-repeat verified profile
