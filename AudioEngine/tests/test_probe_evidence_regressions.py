import numpy as np

import AudioEngine.plugin_probe as probe


class PassthroughGain:
    def __init__(self, *args): self.value = 0.5
    def hello(self): return {"ok": True, "version": "6.1"}
    def load(self, *args, **kwargs): return {"ok": True}
    def prepare(self, *args): return {"ok": True, "latencySamples": 9}
    def get_state(self): return {"ok": True, "stateBase64": "eA=="}
    def set_state(self, *args): self.value = 0.5; return {"ok": True}
    def set_params(self, params): self.value = params[0]["normalized"]; return {"ok": True}
    def read_params(self):
        return {"ok": True, "parameters": [{"nativeParamId": "0", "name": "Gain", "value": self.value, "normalized": self.value, "defaultValue": 0.5, "unit": "dB"}]}
    def reset(self): return {"ok": True}
    def process_shm(self, pcm): return pcm.copy(), {"ok": True, "nonFiniteSamples": 0}
    def release(self): return {"ok": True}
    def shutdown(self): return {"ok": True}


def test_c12_unmeasured_gain_conversion_cannot_be_verified(tmp_path, monkeypatch):
    monkeypatch.setattr(probe, "PluginWorkerClient", PassthroughGain)
    plugin = tmp_path / "QA.vst3"
    plugin.write_bytes(b"QA plugin")
    result = probe.probe_plugin_with_worker("qa-worker", str(plugin), pluginval_hash="a"*64, pluginval_exit=0)
    gain = next(cap for cap in result["profile"]["capabilities"] if cap["effectType"] == "gain")
    assert gain["state"] == "unknown"
    assert not any(mapping["status"] == "verified" for mapping in gain["mappings"])
    assert result["support"] != "auto"


def test_c12_latency_evidence_is_measured_or_inconclusive(tmp_path, monkeypatch):
    monkeypatch.setattr(probe, "PluginWorkerClient", PassthroughGain)
    plugin = tmp_path / "QA.vst3"
    plugin.write_bytes(b"QA plugin")
    result = probe.probe_plugin_with_worker("qa-worker", str(plugin), pluginval_hash="a"*64, pluginval_exit=0)
    rows = [r for r in result["evidenceRecords"] if r["metricId"] == "latency_error_samples"]
    assert rows
    for row in rows:
        assert row["outcome"] == "inconclusive" if row["actual"] is None else row["actual"]["value"] == 9
