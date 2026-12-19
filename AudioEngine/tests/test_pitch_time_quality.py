"""Independent acoustic acceptance checks for the pinned pitch/time backend."""
import numpy as np
import pytest
from scipy.signal import butter, hilbert, sosfiltfilt
from AudioEngine.dsp import apply_effect
from AudioEngine.pitch_time import stretch


def modulation(pcm, sr, base):
    phase = np.unwrap(np.angle(hilbert(pcm[0].astype(float))))
    frequency = np.diff(phase) * sr / (2*np.pi)
    cents = 1200*np.log2(np.maximum(frequency, 1)/base)
    cents = sosfiltfilt(butter(3, 15, fs=sr, output='sos'), cents)
    stride = max(1, round(sr/100))
    values = cents[sr:-sr:stride]
    times = np.arange(1, pcm.shape[1])/sr
    times = times[sr:-sr:stride]
    design = np.array([np.ones(len(times)), np.sin(2*np.pi*6*times), np.cos(2*np.pi*6*times)]).T
    fit = np.linalg.lstsq(design, values, rcond=None)[0]
    return float(fit[0]), float(np.linalg.norm(fit[1:]))


def formants(pcm, sr):
    audio = pcm[0, sr:-sr].astype(float)
    power = abs(np.fft.rfft(audio*np.hanning(len(audio))))**2
    frequency = np.fft.rfftfreq(len(audio), 1/sr)
    result = []
    for lo, hi in [(400, 1050), (1200, 2350)]:
        mask = (frequency > lo) & (frequency < hi)
        result.append(float(np.sum(frequency[mask]*power[mask])/np.sum(power[mask])))
    return np.array(result)


@pytest.mark.parametrize('sr', [44100, 48000, 96000])
def test_pitch_center_vibrato_formants_and_timing(sr, tmp_path):
    time = np.arange(sr*6)/sr
    frequency = 220*2**((35+25*np.sin(2*np.pi*6*time))/1200)
    source = (.1*np.sin(2*np.pi*np.cumsum(frequency)/sr))[None, :].astype(np.float32)
    depths = []
    for preserve in [True, False]:
        output, _ = apply_effect('pitch', source, sr, {
            'pitch.key': 'A', 'pitch.scale': 'major', 'pitch.strength': 100,
            'pitch.maxShift': 100, 'pitch.retune': 20, 'pitch.preserveVibrato': preserve,
        }, permissions={'pitch': True})
        assert output.shape == source.shape and np.isfinite(output).all()
        center, depth = modulation(output, sr, 220)
        assert abs(center) < 5
        depths.append(depth)
        if preserve:
            assert abs(depth-25)/25 < .15
        else:
            assert depth < 12.5
    harmonics = np.arange(1, 160)*100
    amplitudes = np.exp(-.5*((harmonics-700)/90)**2)+.7*np.exp(-.5*((harmonics-1700)/130)**2)
    voiced = sum(a*np.sin(2*np.pi*f*time) for a, f in zip(amplitudes, harmonics))[None, :].astype(np.float32)*.04
    mapping = (np.array([0, len(time)-1]), np.array([4., 4.]))
    kept = stretch(voiced, sr, pitch_map=mapping, preserve_formant=True)
    shifted = stretch(voiced, sr, pitch_map=mapping, preserve_formant=False)
    centers = formants(kept, sr)
    original = formants(voiced, sr)
    assert np.all(abs(centers-original)/original < .05)
    assert np.all(formants(shifted, sr) > original*1.15)
    timed = stretch(voiced, sr, ratio=1.1, preserve_formant=True)
    assert timed.shape[1] == round(voiced.shape[1]*1.1)
    assert np.all(abs(formants(timed, sr)-original)/original < .05)
    print({'sampleRate': sr, 'vibratoDepths': depths, 'formants': centers.tolist(), 'timingFrames': timed.shape[1]})
