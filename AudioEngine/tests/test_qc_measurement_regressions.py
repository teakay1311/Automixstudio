import numpy as np

import AudioEngine.analyzer as analyzer
import AudioEngine.qc as qc


def test_e31_qc_reuses_actual_feature_measurements(monkeypatch):
    counts = {"loudness": 0, "truePeak": 0}
    loudness, true_peak = analyzer.measure_loudness_bs1770, analyzer.measure_true_peak_dbtp

    def measure_loudness(*a, **kw):
        counts["loudness"] += 1
        return loudness(*a, **kw)

    def measure_peak(*a, **kw):
        counts["truePeak"] += 1
        return true_peak(*a, **kw)

    monkeypatch.setattr(analyzer, "measure_loudness_bs1770", measure_loudness)
    monkeypatch.setattr(analyzer, "measure_true_peak_dbtp", measure_peak)
    monkeypatch.setattr(qc, "measure_loudness_bs1770", measure_loudness, raising=False)
    monkeypatch.setattr(qc, "measure_true_peak_dbtp", measure_peak, raising=False)
    t = np.arange(48000, dtype=np.float32) / 48000
    pcm = np.vstack([0.2*np.sin(2*np.pi*1000*t)]*2)
    result = qc.run_qc(pcm, 48000)
    assert counts == {"loudness": 1, "truePeak": 1}
    assert result["truePeakDBTP"] == true_peak(pcm, 48000)
    assert result["integratedLUFS"] == loudness(pcm, 48000)["integratedLUFS"]
