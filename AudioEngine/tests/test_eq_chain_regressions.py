import numpy as np

from AudioEngine.dsp import apply_effect
from AudioEngine.graph import apply_persisted_chain


def signal():
    return np.random.default_rng(6).normal(0, 0.1, size=(2, 12000)).astype(np.float32)


def test_c11_auto_eq_retains_every_proposal():
    pcm = signal()
    proposals = [{"effect": "parametric_eq", "params": {"parametric_eq.frequency": frequency, "parametric_eq.gain": -6, "parametric_eq.q": 1}}
                 for frequency in [300, 3000]]
    node = {"id": "eq", "type": "parametric_eq", "mode": "auto", "params": {}, "paramLocks": [], "latencySamples": 0}
    expected = pcm
    for proposal in proposals:
        expected, _ = apply_effect("parametric_eq", expected, 48000, proposal["params"])
    actual, _, _ = apply_persisted_chain(pcm, 48000, [node], [], actions=proposals)
    np.testing.assert_allclose(actual, expected, atol=1e-6)


def test_c11_flat_automation_does_not_discard_existing_eq_bands():
    pcm = signal()
    band = {"parametric_eq.frequency": 300, "parametric_eq.gain": -6, "parametric_eq.q": 1}
    node = {"id": "eq", "type": "parametric_eq", "mode": "manual", "params": {"bands": [{"id": "band", "params": band}]}, "paramLocks": [], "latencySamples": 0}
    lane = {"effectId": "eq", "targetParam": "parametric_eq.gain", "mode": "manual", "bounds": [-18, 18], "smoothingMs": 20,
            "points": [{"frame": 0, "value": 0}, {"frame": 11999, "value": 0}]}
    expected, _ = apply_effect("parametric_eq", pcm, 48000, band)
    actual, _, _ = apply_persisted_chain(pcm, 48000, [node], [lane])
    np.testing.assert_allclose(actual, expected, atol=1e-6)
