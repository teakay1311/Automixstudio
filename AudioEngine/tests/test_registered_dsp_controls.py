"""Measured behavior for existing registered controls (BUG-11)."""
import numpy as np
import pytest

from AudioEngine.dsp import apply_effect


def signal():
    t = np.arange(4800, dtype=np.float32) / 48000
    x = (0.4 * np.sin(2 * np.pi * 330 * t)).astype(np.float32)
    x[:500] *= np.linspace(0, 1, 500)
    return np.vstack([x, x])


@pytest.mark.parametrize("effect,params", [
    ("multiband", {"multiband.bandEnabled": False}),
    ("multiband", {"multiband.dryWet": 0}),
    ("transient", {"transient.attack": 75, "transient.dryWet": 0}),
])
def test_disabled_or_fully_dry_effect_preserves_input(effect, params):
    pcm = signal()
    out, _ = apply_effect(effect, pcm, 48000, params, mode="manual")
    np.testing.assert_allclose(out, pcm, atol=1e-7)


@pytest.mark.parametrize("effect", ["transient", "saturation"])
def test_output_gain_works_even_when_shaping_is_neutral(effect):
    pcm = signal()
    neutral, _ = apply_effect(effect, pcm, 48000, {}, mode="manual")
    quieter, _ = apply_effect(effect, pcm, 48000, {effect + ".outputGain": -6}, mode="manual")
    np.testing.assert_allclose(quieter, neutral * np.float32(10 ** (-6 / 20)), atol=1e-7)


@pytest.mark.parametrize("component", ["mid", "side"])
def test_stereo_component_gain_changes_only_the_selected_component(component):
    pcm = signal()
    if component == "side":
        pcm[1] *= -1
    out, _ = apply_effect("stereo", pcm, 48000, {"stereo." + component + "Gain": -6}, mode="manual")
    np.testing.assert_allclose(out, pcm * np.float32(10 ** (-6 / 20)), atol=1e-7)


def test_stereo_mid_gain_preserves_side_component():
    pcm = signal()
    pcm[1] *= 0.25
    out, _ = apply_effect("stereo", pcm, 48000, {"stereo.midGain": -6}, mode="manual")
    np.testing.assert_allclose((out[0] - out[1]) / 2, (pcm[0] - pcm[1]) / 2, atol=1e-7)
