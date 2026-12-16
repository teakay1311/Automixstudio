"""Deterministic track role classifier (`INT-01`, `01_EXECUTION_RULES.md` §2)."""

from __future__ import annotations

import re
import json
import unicodedata
from pathlib import Path
from typing import Any

# Weights strictly per 01_EXECUTION_RULES.md §2
W_TOKEN = 0.40
W_CLASSIFIER = 0.30
W_ACOUSTIC = 0.20
W_CONTEXT = 0.10
ROLE_PROFILES = json.loads((Path(__file__).resolve().parent.parent / "registries/role_profiles.json").read_text())
ROLE_IDS = set(ROLE_PROFILES)

TOKEN_ALIASES: dict[str, str] = {
    "vox": "lead_vocal",
    "vocal": "lead_vocal",
    "leadvocal": "lead_vocal",
    "giongchinh": "lead_vocal",
    "bgv": "backing_vocal",
    "backing": "backing_vocal",
    "be": "backing_vocal",
    "harm": "harmony",
    "harmony": "harmony",
    "double": "double_vocal",
    "adlib": "adlib",
    "beat": "beat",
    "inst": "beat",
    "instrumental": "beat",
    "nhacnen": "beat",
    "kick": "kick",
    "bd": "kick",
    "snare": "snare",
    "sd": "snare",
    "hh": "hat",
    "hihat": "hat",
    "cym": "cymbal",
    "crash": "cymbal",
    "tom": "tom",
    "perc": "percussion",
    "drums": "drum_kit",
    "kit": "drum_kit",
    "bass": "electric_bass",
    "bassgtr": "electric_bass",
    "synthbass": "synth_bass",
    "sub": "sub_bass",
    "808": "sub_bass",
    "acousticgtr": "acoustic_guitar",
    "egtr": "electric_guitar",
    "rhythmgtr": "rhythm_guitar",
    "leadgtr": "lead_guitar",
    "piano": "piano",
    "keys": "keys",
    "organ": "organ",
    "synth": "synth",
    "strings": "strings",
    "brass": "brass",
    "woodwind": "woodwinds",
    "woodwinds": "woodwinds",
    "fx": "fx",
    "ambience": "ambience",
    "room": "room",
}


def _normalize_tokens(filename: str) -> list[str]:
    stem = Path(filename).stem
    norm = unicodedata.normalize("NFKD", stem).encode("ascii", "ignore").decode("ascii").lower()
    raw_tokens = re.split(r"[^a-z0-9]+", norm)
    joined = re.sub(r"[^a-z0-9]+", "", norm)
    return [t for t in raw_tokens if t] + ([joined] if joined else [])


def classify_track_role(
    filename: str,
    features: dict[str, Any],
    locked_role: str | None = None,
    classifier_scores: dict[str, float] | None = None,
) -> dict[str, Any]:
    """Return canonical role ID, confidence [0,1], and auto/suggest/neutral decision."""
    if locked_role:
        locked_role = {"unknown": "other", "woodwind": "woodwinds"}.get(locked_role, locked_role)
        if locked_role not in ROLE_IDS:
            raise ValueError("role.invalidRole")
        return {"role": locked_role, "confidence": 1.0, "status": "locked", "reason": "user_locked"}

    tokens = _normalize_tokens(filename)
    token_hits: dict[str, float] = {}
    for tok in tokens:
        if tok in TOKEN_ALIASES:
            role = TOKEN_ALIASES[tok]
            # Ambiguous single tokens "lead"/"bass" capped below 1.0
            token_hits[role] = max(token_hits.get(role, 0.0), 0.7 if tok in ("bass", "sub") else 0.95)

    # Acoustic prior from ERB24 low/mid/high balance
    erb = features.get("erb24DB", [-120.0] * 24)
    low_e = sum(erb[:5]) / 5.0
    mid_e = sum(erb[7:15]) / 8.0
    high_e = sum(erb[17:]) / 7.0
    acoustic_scores: dict[str, float] = {}
    if low_e > mid_e + 4.0 and low_e > high_e + 6.0:
        acoustic_scores["electric_bass"] = 0.75
        acoustic_scores["kick"] = 0.65
    elif mid_e >= low_e and features.get("activeFraction", 0.0) > 0.25:
        acoustic_scores["lead_vocal"] = 0.65
    elif high_e > low_e + 4.0:
        acoustic_scores["hat"] = 0.6

    candidates = (set(token_hits) | set(acoustic_scores) | set(classifier_scores or {})) & ROLE_IDS
    if not candidates:
        return {"role": "other", "confidence": 0.0, "status": "neutral", "reason": "no_evidence"}

    final_scores: dict[str, float] = {}
    for r in candidates:
        w_sum = 0.0
        weighted = 0.0
        if r in token_hits:
            weighted += W_TOKEN * token_hits[r]
            w_sum += W_TOKEN
        if classifier_scores and r in classifier_scores:
            weighted += W_CLASSIFIER * classifier_scores[r]
            w_sum += W_CLASSIFIER
        if r in acoustic_scores:
            weighted += W_ACOUSTIC * acoustic_scores[r]
            w_sum += W_ACOUSTIC
        score = weighted / max(w_sum, 1e-6)
        coverage = w_sum
        final_scores[r] = (score, coverage)

    ordered = sorted(final_scores.items(), key=lambda kv: kv[1][0], reverse=True)
    winner, (w_score, w_cov) = ordered[0]
    runner_score = ordered[1][1][0] if len(ordered) > 1 else 0.0
    margin = w_score - runner_score

    if w_score > 0.65 and runner_score > 0.65 and margin < 0.15:
        return {"role": "other", "confidence": 0.4, "status": "ask_user", "reason": "role_family_conflict"}

    confidence = min(1.0, w_score * (0.5 + 0.5 * w_cov) * min(1.0, 0.5 + margin / 0.4))
    if not classifier_scores:
        confidence = min(confidence, 0.79)  # Rule-only cap per §2

    if confidence >= 0.8 and margin >= 0.2:
        status = "auto"
    elif confidence >= 0.5:
        status = "suggest"
    else:
        status = "neutral"

    return {"role": winner, "confidence": round(confidence, 4), "status": status, "reason": "evidence_weighted"}
