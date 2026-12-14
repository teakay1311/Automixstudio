import numpy as np
import pytest

from AudioEngine.mixer import mix_tracks, score_mix_candidate


def audio():
    sr = 8000
    t = np.arange(sr, dtype=np.float32) / sr
    envelope = np.where((t * 8) % 1 < 0.2, 1.0, 0.15)
    left = 0.2 * envelope * (np.sin(2*np.pi*90*t) + 0.4*np.sin(2*np.pi*1200*t))
    right = 0.15 * envelope * (np.sin(2*np.pi*90*t) + 0.6*np.sin(2*np.pi*1700*t))
    return np.vstack([left, right]).astype(np.float32)


@pytest.mark.parametrize("goal", ["bass", "space", "punch"])
def test_c08_each_existing_goal_changes_render_without_changing_source(goal):
    pcm = audio()
    original = pcm.copy()
    neutral = {"vocal": 50, "bass": 50, "space": 50, "punch": 50}
    tracks = [{"id": "track", "role": "other", "pcm": pcm}]
    low = mix_tracks(tracks, 8000, "Fast", goals={**neutral, goal: 0})
    high = mix_tracks(tracks, 8000, "Fast", goals={**neutral, goal: 100})
    assert np.max(np.abs(low["pcm"] - high["pcm"])) > 1e-5
    assert np.isfinite(high["pcm"]).all()
    np.testing.assert_array_equal(pcm, original)


@pytest.mark.parametrize("goal", ["bass", "space", "punch"])
def test_c08_score_reads_each_requested_goal(goal):
    neutral = {"vocal": 50, "bass": 50, "space": 50, "punch": 50}
    low = score_mix_candidate(audio(), 8000, {**neutral, goal: 0})
    high = score_mix_candidate(audio(), 8000, {**neutral, goal: 100})
    assert abs(low["intentFit"] - high["intentFit"]) > 1e-4


def test_c08_explicit_goal_cannot_override_manual_master_eq():
    pcm = audio()
    tracks = [{"id": "track", "role": "other", "pcm": pcm, "groupBusId": "master"}]
    buses = [{"id": "master", "type": "master", "parentBusId": None, "effectIds": ["manual-eq"]}]
    effects = [{"id": "manual-eq", "type": "parametric_eq", "mode": "manual", "params": {"parametric_eq.gain": 0}, "paramLocks": ["parametric_eq.gain"], "latencySamples": 0}]
    low = mix_tracks(tracks, 8000, "Fast", goals={"bass": 0}, buses=buses, effects=effects)
    high = mix_tracks(tracks, 8000, "Fast", goals={"bass": 100}, buses=buses, effects=effects)
    np.testing.assert_array_equal(low["pcm"], high["pcm"])
