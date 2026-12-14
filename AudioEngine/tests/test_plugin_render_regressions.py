import numpy as np
import pytest

import AudioEngine.plugin_probe as probe


class DelayClient:
    failure = None

    def __init__(self, *args):
        self.pending = np.zeros((2, 4), dtype=np.float32)

    def hello(self): return {"ok": True}
    def load(self, *a, **kw): return {"ok": True}
    def prepare(self, *a, **kw): return {"ok": True, "latencySamples": 4}
    def set_state(self, *a): return {"ok": self.failure != "state"}
    def set_params(self, *a): return {"ok": self.failure != "params"}
    def release(self): return {"ok": True}
    def shutdown(self): return {"ok": True}

    def process_shm(self, pcm, **kwargs):
        merged = np.concatenate([self.pending, pcm], axis=1)
        out, self.pending = merged[:, :pcm.shape[1]], merged[:, pcm.shape[1]:]
        if self.failure == "nan": out[:] = np.nan
        return out, {"ok": True, "nonFiniteSamples": 1 if self.failure == "nonfinite" else 0}


def test_c14_plugin_flushes_latency_without_losing_last_impulse(monkeypatch):
    monkeypatch.setattr(probe, "PluginWorkerClient", DelayClient)
    pcm = np.zeros((2, 515), dtype=np.float32)
    pcm[:, -1] = 1
    out, latency = probe.process_plugin_node(pcm, 48000, "qa-worker", "qa-plugin")
    assert latency == 4
    assert out.shape[1] >= pcm.shape[1] + latency
    np.testing.assert_allclose(out[:, latency:latency + pcm.shape[1]], pcm)


@pytest.mark.parametrize("failure", ["state", "params", "nonfinite", "nan"])
def test_c14_plugin_rejects_failed_state_params_or_nonfinite_audio(monkeypatch, failure):
    class FailedClient(DelayClient): pass
    FailedClient.failure = failure
    monkeypatch.setattr(probe, "PluginWorkerClient", FailedClient)
    with pytest.raises((RuntimeError, ValueError), match="[Pp]lugin"):
        probe.process_plugin_node(np.ones((2, 515), dtype=np.float32), 48000, "qa-worker", "qa-plugin", state_b64="QA", params=[{"nativeParamId": "0", "normalized": 0.5}])


def test_e31_shared_audio_region_is_reused_and_released(monkeypatch):
    from multiprocessing import shared_memory
    allocations = []

    class Region:
        def __init__(self, create, size):
            self.name = "qa"
            self.buf = bytearray(size)
            self.closed = self.unlinked = False
            allocations.append(self)

        def close(self): self.closed = True
        def unlink(self): self.unlinked = True

    monkeypatch.setattr(shared_memory, "SharedMemory", Region)
    client = probe.PluginWorkerClient.__new__(probe.PluginWorkerClient)
    client._audio_shm = None

    def call(request):
        if request["op"] == "process":
            n = request["frames"] * request["channels"] * 4
            allocations[-1].buf[n:2*n] = allocations[-1].buf[:n]
        return {"ok": True}

    client._call = call
    for frames in [512, 300, 512]:
        pcm = np.ones((2, frames), dtype=np.float32)
        actual, _ = client.process_shm(pcm)
        np.testing.assert_array_equal(actual, pcm)
    assert len(allocations) == 1
    client.release()
    assert allocations[0].closed and allocations[0].unlinked
