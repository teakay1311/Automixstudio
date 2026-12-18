"""Deterministic VI/EN natural-language intent parser (`QC-03`, `01_EXECUTION_RULES.md` §8)."""

from __future__ import annotations

import re
import unicodedata
from typing import Any


def _strip_accents_lower(text: str) -> str:
    nfc = unicodedata.normalize("NFC", text.strip().lower().replace("đ", "d"))
    nfkd = unicodedata.normalize("NFKD", nfc)
    return "".join(ch for ch in nfkd if not unicodedata.combining(ch))


# A quoted name is data, not an instruction. A contraction such as "don't"
# cannot open a name; apostrophes inside a single-quoted name do not close it.
_QUOTED_NAME = re.compile(
    r'"(?:\\.|[^"\\])*"|“[^”]*”|(?<!\w)\'(?:\\.|[^\'\\]|\'(?=\w))*\'(?!\w)|‘(?:[^’]|’(?=\w))*’(?!\w)'
)


_TARGETS = {
    "vocal": ("vocal", "giong", "voice"),
    "bass": ("bass", "am tram", "low-end", "low end"),
    "space": ("khong gian", "space", "reverb"),
    "punch": ("luc", "punch", "transient", "dong"),
}
_DESCRIPTIONS = {
    "vocal": ("ro", "clear", "clarity", "sang"),
    "bass": ("manh", "strong"),
    "space": ("rong", "hep", "wider", "narrower"),
    "punch": ("manh", "strong"),
}
_NOUN = re.compile(r"\b(?:" + "|".join(re.escape(word) for words in _TARGETS.values() for word in words) + r")\b")


def parse_intent(text: str, current_goals: dict[str, int] | None = None) -> dict[str, Any]:
    """Parse VI/EN intent deterministically without LLM or shell execution."""
    goals = {"vocal": 50, "bass": 50, "space": 50, "punch": 50}
    goals.update(current_goals or {})
    quoted_names: list[str] = []
    marker = "\ufffc"
    while marker in text:
        marker += marker

    def hide_name(match: re.Match[str]) -> str:
        quoted_names.append(match.group())
        return f"{marker}{len(quoted_names) - 1}{marker}"

    def restore_names(clause: str) -> str:
        return re.sub(marker + r"(\d+)" + marker, lambda match: quoted_names[int(match[1])], clause)

    masked = _QUOTED_NAME.sub(hide_name, text)
    masked = re.sub(r"\b(?:nhé|nha|đi|ạ)\b(?=\s*(?:[,;.!?…]|$))", " ", unicodedata.normalize("NFC", masked), flags=re.IGNORECASE)
    norm = _strip_accents_lower(masked).replace("’", "'")
    if not norm:
        return {"status": "INTENT_UNSUPPORTED", "goals": goals, "styleTarget": None, "preservePitchTiming": True, "changes": []}

    # Stage changes privately. No proposed goal, style or loudness is returned
    # until every clause (including any later prohibition) has been checked.
    original_goals = dict(goals)

    def ambiguous(target: str) -> dict[str, Any]:
        return {"status": "INTENT_AMBIGUOUS", "conflict": target, "goals": original_goals, "changes": [], "preservePitchTiming": True}

    def has(clause: str, phrases: tuple[str, ...]) -> bool:
        return any(re.search(r"(?<!\w)" + re.escape(phrase) + r"(?!\w)", clause) for phrase in phrases)

    # Keep decimal separators inside numbers so invalid fractional percentages
    # are rejected as a whole rather than interpreted as two instructions.
    # Split the whole connector before "dong" can be read as a punch request.
    separators = r"\b(?:va|and|nhung|but|roi|dong\s+thoi)\b|[;!?。！？…\r\n]|[.,](?!\d)|(?<=[^\d\s])[.,]"
    # Keep a prohibition with its verb when a second request has no punctuation.
    keep = ("keep", "giu nguyen", "khong doi", "khong thay doi", "dung doi", "dung thay doi",
            "do not change", "don't change", "no change")
    action = re.compile(
        r"\b(?:" + "|".join(keep) + r"|(?:(?:khong|dung|do not|don't|not|no)\s+)?"
        r"(?:tang|giam|bot|increase|decrease|reduce|more|less))\b"
    )
    def described(fragment):
        return any(has(fragment, names) and has(fragment, _DESCRIPTIONS[goal])
                   for goal, names in _TARGETS.items()) or has(fragment, (*_DESCRIPTIONS["space"], "lon hon", "louder", "to hon"))

    clauses = []
    # Carry a keep instruction across a list of bare names only. A new
    # description or absolute value belongs to its own target.
    parts = re.split("(" + separators + ")", norm)
    # "Giảm đồng thời bass và punch" shares the verb (including negation)
    # across targets with trailing modifiers. A separate value or description
    # belongs to its own target.
    intensity = r"(?:nhe|manh|rat manh)"
    for i in range(1, len(parts), 2):
        if not re.fullmatch(r"dong\s+thoi", parts[i]):
            continue
        verb = parts[i-1].strip()
        direction = re.fullmatch(rf"((?:(?:khong|dung)\s+)?(?:tang|giam|bot))(?:\s+{intensity})?", verb)
        if not direction:
            continue
        for j in range(i+1, len(parts), 2):
            if j > i+1 and parts[j-1] not in ("va", "and", ","):
                break
            target = parts[j].strip()
            noun = _NOUN.match(target)
            if not noun:
                break
            # Keep a post-noun intensity in its own clause, but ignore it
            # when deciding whether the shared verb reaches the next noun.
            rest = target[noun.end():].strip()
            modifier = re.match(rf"^{intensity}\b", rest)
            if modifier:
                rest = rest[modifier.end():].strip()
            # Polite suffixes do not end a shared instruction or its veto.
            suffix = re.sub(re.escape(marker) + r"\d+" + re.escape(marker), "", rest).strip()
            if re.fullmatch(r"(?:(?:hon|cho toi|giup toi|giup minh|mot chut|xuong|nhe)(?:\s+|$))*", suffix):
                rest = ""
            if j > i+1 and rest and not action.match(rest):
                # Only a value or description on this noun ends the group.
                # A following noun can have its own value ("punch cho vocal 65%").
                following = _NOUN.search(rest)
                current = noun.group() + " " + (rest[:following.start()] if following else rest)
                # An absolute percentage belongs to this noun, but does not end
                # the shared verb for later nouns. A separate description does.
                if described(current):
                    break
            parts[i-1] = ""
            parts[j] = f"{direction[1] if modifier else verb} {target}"
            if rest:
                if (not action.search(rest) and "%" not in rest
                        and not _NOUN.search(rest) and not described(noun.group() + " " + rest)):
                    return ambiguous(noun.group())
                if "%" not in rest or action.search(rest) or _NOUN.search(rest):
                    break
    for i in range(0, len(parts), 2):
        part = parts[i].strip()
        if not part:
            continue
        if i and parts[i-1] in ("va", "and", ",") and clauses and has(clauses[-1], keep):
            name = _NOUN.match(part)
            if name:
                rest = part[name.end():].strip()
                # A value or description on the *next* noun ends the list.
                # A value directly on this noun (e.g. "vocal 65%") belongs to it.
                target = re.sub(r"^cho\s+", "", rest)
                if not rest or action.match(rest) or (_NOUN.match(target) and ("%" in target or described(target))):
                    clauses[-1] += " " + name.group()
                    if not rest:
                        continue
                    part = target
        starts = [m.start() for m in action.finditer(part)]
        prefix = part[:starts[0]] if starts else ""
        split_at = 0 if "%" in prefix or described(prefix) else 1
        boundaries = [0, *starts[split_at:], len(part)]
        for a, b in zip(boundaries, boundaries[1:]):
            nouns = [m.start() for m in _NOUN.finditer(part, a, b)]
            start = a
            for pos, end in zip(nouns[1:], nouns[2:] + [b]):
                fragment = part[pos:end]
                if "%" in fragment or described(fragment):
                    clauses.append(part[start:pos].strip())
                    start = pos
            if part[start:b].strip():
                clauses.append(part[start:b].strip())
    changes: list[dict[str, Any]] = []
    style_target: str | None = None
    loudness_delta = 0
    seen_directions: dict[str, int] = {}
    explicit_goals: dict[str, int] = {}
    prohibited: set[tuple[str, int]] = set()
    unsupported_clauses: list[str] = []
    requested_styles: set[str] = set()
    forbidden_styles: set[str] = set()

    for clause in clauses:
        negation_text = clause.replace("khong gian", "space").replace("not only", "also")
        no_change = has(negation_text, keep)
        constrained = no_change or has(negation_text, (
            "khong", "dung", "do not", "don't", "not", "no increase", "no decrease",
        ))
        is_neg = has(negation_text, ("giam", "bot", "less", "reduce", "decrease", "narrower", "hep"))
        # An instruction to keep the current value prohibits changes in both directions.
        forbidden = (-1, 1) if no_change else ((-1,) if is_neg else (1,))
        percentages = re.findall(r"(?<![\w.,])(-?(?:\d+(?:[.,]\d+)?|[.,]\d+))\s*%", clause)
        if percentages and (len(percentages) != 1 or not percentages[0].isdigit() or not 0 <= int(percentages[0]) <= 100):
            return {"status": "INTENT_UNSUPPORTED", "reason": "invalid_percentage", "goals": original_goals, "changes": [], "preservePitchTiming": True}
        absolute = int(percentages[0]) if percentages else None
        step = 20 if has(clause, ("rat", "manh", "very", "strong")) else (10 if has(clause, ("nhe", "slightly", "a bit")) else 15)

        if has(clause, ("pitch", "timing", "cao do", "nhip")):
            # Never auto-enable pitch/timing from text
            unsupported_clauses.append(restore_names(clause))
            continue

        matched = False
        vocal = has(clause, _TARGETS["vocal"])
        # Scope the direction to the voice, not to another target such as harshness.
        vocal_adjustment = re.search(
            r"\b(?:tang|giam|bot|increase|reduce|decrease|less|more)\s+"
            r"(?:in\s+)?(?:(?:nhe|manh|rat manh|slightly|the)\s+)?(?:vocal|giong|voice)\b", clause
        )
        targets = {
            "vocal": vocal and (no_change or absolute is not None or vocal_adjustment or has(clause, _DESCRIPTIONS["vocal"])),
            "bass": has(clause, _TARGETS["bass"]),
            "space": has(clause, _TARGETS["space"] + _DESCRIPTIONS["space"]),
            "punch": has(clause, _TARGETS["punch"]),
        }
        if absolute is not None and sum(map(bool, targets.values())) != 1:
            return ambiguous("percentage")
        for goal, targeted in targets.items():
            if not targeted:
                continue
            if constrained:
                prohibited.update((goal, sign) for sign in forbidden)
                delta = 0
            elif absolute is not None:
                # Two different final values conflict even when both changes
                # point in the same direction, or the first equals the baseline.
                if goal in explicit_goals:
                    if explicit_goals[goal] != absolute:
                        return ambiguous(goal)
                    if goals[goal] == absolute:
                        matched = True
                        continue
                explicit_goals[goal] = absolute
                delta = absolute - goals[goal]
            else:
                delta = -step if is_neg else step
            if delta:
                direction = 1 if delta > 0 else -1
                if seen_directions.setdefault(goal, direction) != direction:
                    return ambiguous(goal)
            goals[goal] = max(0, min(100, goals[goal] + delta))
            changes.append({"goal": goal, "delta": delta})
            matched = True

        if has(clause, ("choi", "gat", "harsh", "sibilance", "sibilant")):
            wants_brighter = (not is_neg) and has(clause, ("choi hon", "tang choi", "more harsh", "harsher"))
            if constrained:
                # A veto on de-harshing is not a veto on unrelated vocal changes.
                prohibited.update(("harshness", sign) for sign in forbidden)
                changes.append({"goal": "vocal", "delta": 0})
            else:
                direction = 1 if wants_brighter else -1
                seen_directions["harshness"] = direction
                if seen_directions.setdefault("vocal", direction) != direction:
                    return ambiguous("vocal")
                delta = direction * min(step, 10)
                goals["vocal"] = max(0, min(100, goals["vocal"] + delta))
                changes.append({"goal": "vocal", "delta": delta})
                if not wants_brighter and style_target is None:
                    style_target = "Warm"
            matched = True

        style = None
        if has(clause.replace("am tram", "bass").replace("am luong", "volume"), ("am", "warm")):
            style = "Warm"
        elif has(clause, ("tu nhien", "natural")):
            style = "Natural"
        elif not vocal and has(
            clause.replace("sang tac", "").replace("doi sang", "").replace("chuyen sang", ""),
            ("sang", "bright"),
        ):
            style = "Bright"

        if style:
            if constrained or (style == "Bright" and is_neg):
                forbidden_styles.add(style)
            else:
                # Only explicit profile requests compete. A corrective effect's
                # implicit Warm fallback can still yield to an explicit choice.
                if requested_styles and style not in requested_styles:
                    return ambiguous("styleTarget")
                requested_styles.add(style)
                style_target = style
            matched = True
        elif has(clause, ("lon hon", "louder", "to hon")) or (
            constrained and has(clause, ("am luong", "volume", "loudness"))
        ):
            if constrained:
                prohibited.update(("loudness", sign) for sign in forbidden)
            else:
                seen_directions["loudness"] = 1
                loudness_delta += 1
            matched = True

        if not matched:
            unsupported_clauses.append(restore_names(clause))

    # Validate the entire draft, including prohibitions after the requested change.
    for goal, direction in seen_directions.items():
        if (goal, direction) in prohibited:
            return ambiguous(goal)
    # Include the implicit Warm proposal from harshness correction, if retained.
    if requested_styles & forbidden_styles or style_target in forbidden_styles:
        return ambiguous("styleTarget")

    if not changes and style_target is None and loudness_delta == 0:
        return {
            "status": "INTENT_UNSUPPORTED",
            "unsupportedClauses": unsupported_clauses,
            "goals": goals,
            "styleTarget": style_target,
            "preservePitchTiming": True,
            "changes": [],
        }

    return {
        "status": "INTENT_PARTIAL" if unsupported_clauses else "INTENT_OK",
        "unsupportedClauses": unsupported_clauses,
        "goals": goals,
        "styleTarget": style_target,
        "loudnessDeltaLU": loudness_delta,
        "preservePitchTiming": True,
        "changes": changes,
    }
