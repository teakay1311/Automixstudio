"""Opt-in headless checks; never opens an editor or changes user presets."""
import base64
import os
from pathlib import Path

import pytest
import numpy as np

from AudioEngine.plugin_probe import PluginWorkerClient

ROOT = Path(__file__).resolve().parents[2]


@pytest.fixture
def native():
    path = os.environ.get("AUTOMIX_NATIVE_QA_PLUGIN")
    if not path:
        pytest.skip("Explicit installed QA plugin path is required")
    client = PluginWorkerClient(os.environ.get("AUTOMIX_NATIVE_QA_WORKER",str(ROOT / "NativeWorkers/build/PluginWorker_artefacts/PluginWorker")), timeout_seconds=3)
    try:
        assert client.hello()["ok"]
        assert client.load(path, fmt="VST3")["ok"]
        yield client
    finally:
        client.shutdown()


@pytest.mark.parametrize("rate,block,channels,key_channels", [(0, 512, 2, 0), (48000, 0, 2, 0), (48000, 512, 3, 0), (48000, 512, 2, 3)])
def test_c13_invalid_prepare_is_rejected_before_state_changes(native, rate, block, channels, key_channels):
    response = native.prepare(rate, block, channels, key_channels)
    assert response["ok"] is False
    assert response["error"] == "INVALID_PREPARE"
    assert native.prepare(48000, 512, 2)["ok"] is True


def test_c14_native_state_uses_standard_base64_and_roundtrips(native):
    assert native.prepare(48000, 512, 2)["ok"]
    state = native.get_state()
    assert state["ok"]
    raw = base64.b64decode(state["stateBase64"], validate=True)
    assert len(raw) == state["bytes"]
    parameter = next(p for p in native.read_params()["parameters"] if not p["discrete"] and not p["readOnly"])
    changed = 1.0 if parameter["value"] < 0.5 else 0.0
    assert native.set_params([{"index": parameter["index"], "normalized": changed}])["ok"]
    assert native.set_state(base64.b64encode(raw).decode())["ok"]
    restored = native.read_params()["parameters"][parameter["index"]]["value"]
    assert restored == pytest.approx(parameter["value"], abs=1e-5)


def test_c13_missing_sidechain_bus_is_not_silently_ignored(native):
    assert native.prepare(48000, 512, 2, 1)["ok"] is False


def test_c13_process_cannot_change_prepared_channel_layout(native):
    assert native.prepare(48000, 512, 2)["ok"]
    _, result = native.process_shm(np.zeros((1, 32), dtype=np.float32))
    assert result["ok"] is False


def test_c13_unknown_parameter_never_reports_success(native):
    result = native.set_params([{"nativeParamId": "__missing__", "normalized": 0.5}])
    assert result["ok"] is False


def test_c13_invalid_parameter_batch_is_not_partially_applied(native):
    parameter = next(p for p in native.read_params()["parameters"] if not p["discrete"] and not p["readOnly"])
    result = native.set_params([{"index": parameter["index"], "normalized": 1.0 if parameter["value"] < 0.5 else 0.0}, {"nativeParamId": "__missing__", "normalized": 0.5}])
    assert result["ok"] is False
    assert native.read_params()["parameters"][parameter["index"]]["value"] == parameter["value"]


@pytest.mark.parametrize("index", ["bad",None,False,True,0.5,2**62,-1])
def test_followup_invalid_index_never_changes_parameter_zero(native,index):
    before=native.read_params()["parameters"][0]["value"]
    response=native.set_params([{"index":index,"normalized":.9}])
    assert not response["ok"] and response["error"]=="INVALID_PARAMETER"
    assert native.read_params()["parameters"][0]["value"]==before


@pytest.mark.parametrize("payload", [{},{"stateBase64":None},{"stateBase64":False},{"stateBase64":123},{"stateBase64":"!invalid!"}])
def test_followup_invalid_state_is_not_applied(native,payload):
    before=native.get_state()["stateBase64"]
    result=native._call({"op":"setState",**payload})
    assert not result["ok"] and result["error"]=="INVALID_STATE"
    assert native.get_state()["stateBase64"]==before


def test_followup_load_response_matches_strict_schema(native):
    import json
    from jsonschema import Draft202012Validator
    response=native.load(os.environ['AUTOMIX_NATIVE_QA_PLUGIN'],fmt='VST3')
    schema=json.loads((ROOT/'Plugin_Engine/contracts/plugin_worker_response.schema.json').read_text())
    Draft202012Validator(schema).validate(response)
    assert response['nativeId']


def test_unnamed_native_parameter_produces_a_schema_valid_profile(native):
    import json
    from jsonschema import Draft202012Validator
    from AudioEngine.plugin_probe import probe_plugin_with_worker
    result = probe_plugin_with_worker(
        os.environ['AUTOMIX_NATIVE_QA_WORKER'], os.environ['AUTOMIX_NATIVE_QA_PLUGIN'],
        installation_id='qa-unnamed')
    assert result['ok'], result
    profile = result['profile']
    assert profile['nativeParameters']
    assert all(row['title'].strip() for row in profile['nativeParameters'])
    schema = json.loads((ROOT/'Plugin_Engine/contracts/plugin_domain.schema.json').read_text())
    validator = Draft202012Validator(schema)
    validator.evolve(schema={'$ref':'#/$defs/profile'}).validate(profile)
