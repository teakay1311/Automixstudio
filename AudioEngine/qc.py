"""10-Gate Quality Control (QC) Inspector (`QC-01..03`, `01_EXECUTION_RULES.md §6`)."""

from __future__ import annotations

from typing import Any

import numpy as np

from .analyzer import analyze_audio


def run_qc(
    pcm: np.ndarray,
    sr: int,
    target_lufs: float = -14.0,
    tp_max_db: float = -1.0,
) -> dict[str, Any]:
    """Evaluate all 10 QC gates with `±0.5 LU` integrated loudness spec, `not_measured` on silence & EBU LRA."""
    feats = analyze_audio(pcm, sr)
    loud = feats["loudness"]
    lufs = loud.get("integratedLUFS")
    tp_db = feats["truePeakDBTP"]

    lra = loud.get("lraLU")
    crest = float(feats.get("crestDB", 10.0))
    dc = abs(float(feats.get("dcOffset", 0.0)))
    mono_loss = float(feats.get("monoLossDB", 0.0))
    corr = float(feats.get("correlation", 1.0))
    clips = int(feats.get("clipPlateaus", 0))

    mono = np.mean(np.abs(pcm), axis=0) if pcm.ndim == 2 else np.abs(pcm)
    thresh = 10.0 ** (-60.0 / 20.0)
    nz = np.flatnonzero(mono > thresh)
    if len(nz) > 0:
        head_sil_s = float(nz[0]) / float(sr)
        tail_sil_s = float(len(mono) - 1 - nz[-1]) / float(sr)
    else:
        head_sil_s = float(len(mono)) / float(sr)
        tail_sil_s = 0.0

    erb = np.asarray(feats.get("erb24DB", [-30.0] * 24), dtype=np.float64)
    tilt = float(np.mean(erb[16:]) - np.mean(erb[:6]))

    gates: list[dict[str, Any]] = []

    def add_gate(gate_id: str, value: float | int | str | None, status: str, threshold: str, detail: str) -> None:
        gates.append({
            "id": gate_id,
            "value": round(float(value), 3) if isinstance(value, float) else value,
            "status": status,
            "threshold": threshold,
            "detail": detail,
        })

    # 1. true_peak
    add_gate(
        "true_peak",
        tp_db,
        "FAIL" if tp_db > tp_max_db + 0.1 else ("WARN" if tp_db > tp_max_db - 0.1 else "PASS"),
        f"<= {tp_max_db:.1f} dBTP",
        f"True peak measured at {tp_db:.2f} dBTP",
    )
    # 2. integrated_lufs (±0.5 LU PASS, ±1.5 LU WARN, not_measured on silence)
    if lufs is None or not np.isfinite(lufs):
        add_gate("integrated_lufs", "not_measured", "WARN", f"{target_lufs:.1f} +/- 0.5 LUFS", "Not measured (silence or clip < 400 ms)")
    else:
        lufs_err = abs(float(lufs) - target_lufs)
        add_gate(
            "integrated_lufs",
            float(lufs),
            "FAIL" if lufs_err > 1.5 else ("WARN" if lufs_err > 0.5 else "PASS"),
            f"{target_lufs:.1f} +/- 0.5 LUFS",
            f"Integrated loudness {float(lufs):.2f} LUFS (target {target_lufs:.1f})",
        )
    # 3. lra
    if lra is None:
        add_gate("lra", "not_measured", "WARN", "2.0 .. 18.0 LU", "Not enough valid short-term loudness windows")
    else:
        add_gate("lra", float(lra), "WARN" if (float(lra) > 18.0 or float(lra) < 2.0) else "PASS", "2.0 .. 18.0 LU", f"Loudness range {float(lra):.2f} LU")
    # 4. crest_factor
    add_gate("crest_factor", crest, "FAIL" if crest < 3.0 else ("WARN" if crest < 6.0 else "PASS"), ">= 6.0 dB", f"Crest factor {crest:.2f} dB")
    # 5. dc_offset
    add_gate("dc_offset", dc, "FAIL" if dc > 0.02 else ("WARN" if dc > 0.005 else "PASS"), "<= 0.005", f"DC offset {dc:.5f}")
    # Mono/silence has no measured stereo pair; never present defaults as a measurement.
    if feats.get("stereoMeasured", False):
        add_gate("mono_compatibility", mono_loss, "FAIL" if mono_loss > 6.0 else ("WARN" if mono_loss > 3.0 else "PASS"), "<= 3.0 dB loss", f"Mono fold-down loss {mono_loss:.2f} dB")
        add_gate("stereo_correlation", corr, "FAIL" if corr < -0.2 else ("WARN" if corr < 0.2 else "PASS"), ">= +0.20", f"Phase correlation {corr:.2f}")
    else:
        add_gate("mono_compatibility", "not_measured", "WARN", "<= 3.0 dB loss", "No active stereo pair")
        add_gate("stereo_correlation", "not_measured", "WARN", ">= +0.20", "No active stereo pair")
    # 8. silence_head_tail
    add_gate("silence_head_tail", max(head_sil_s, tail_sil_s), "WARN" if max(head_sil_s, tail_sil_s) > 5.0 else "PASS", "<= 5.0 s", f"Head silence {head_sil_s:.2f}s, tail silence {tail_sil_s:.2f}s")
    # 9. clipping_plateaus
    add_gate("clipping_plateaus", clips, "FAIL" if clips > 10 else ("WARN" if clips > 0 else "PASS"), "0 plateaus", f"Detected {clips} digital clipping plateaus")
    # 10. spectral_tilt
    add_gate("spectral_tilt", tilt, "WARN" if abs(tilt) > 18.0 else "PASS", "-18 .. +18 dB", f"High/low spectral tilt {tilt:.2f} dB")

    statuses = {g["status"] for g in gates}
    overall = "FAIL" if "FAIL" in statuses else ("WARN" if "WARN" in statuses else "PASS")
    return {"overall": overall, "gates": gates, "gateCount": len(gates), "integratedLUFS": lufs, "truePeakDBTP": tp_db}
