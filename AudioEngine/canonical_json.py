"""RFC 8785-aligned canonical JSON & SHA-256 shared with Swift `CanonicalJSON`."""

from __future__ import annotations

import hashlib
import json
import math
import unicodedata
from typing import Any


def _normalize(value: Any) -> Any:
    if value is None or isinstance(value, bool):
        return value
    if isinstance(value, int):
        return value
    if isinstance(value, float):
        if not math.isfinite(value):
            raise ValueError(f"Non-finite float not allowed in canonical JSON: {value}")
        if value == 0.0:
            return 0
        if value.is_integer():
            return int(value)
        return value
    if isinstance(value, str):
        return unicodedata.normalize("NFC", value)
    if isinstance(value, (list, tuple)):
        return [_normalize(v) for v in value]
    if isinstance(value, dict):
        return {
            unicodedata.normalize("NFC", str(k)): _normalize(v)
            for k, v in sorted(value.items(), key=lambda kv: unicodedata.normalize("NFC", str(kv[0])))
        }
    raise TypeError(f"Unsupported type in canonical JSON: {type(value).__name__}")


def canonical_dumps(obj: Any) -> str:
    """Serialize to compact UTF-8 sorted-key JSON with NFC strings and finite numbers."""
    normalized = _normalize(obj)
    return json.dumps(normalized, ensure_ascii=False, separators=(",", ":"), sort_keys=True, allow_nan=False)


def canonical_sha256(obj: Any) -> str:
    """Return lowercase 64-char hex SHA-256 digest of canonical JSON."""
    payload = canonical_dumps(obj).encode("utf-8")
    return hashlib.sha256(payload).hexdigest()
