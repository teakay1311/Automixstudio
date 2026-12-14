"""Regression coverage for Bright and contradictory vocal requests at the worker boundary."""

import pytest

from AudioEngine.worker_main import handle_request


def parse(text, **goals):
    response = handle_request({"op": "intent.parse", "text": text, "goals": goals})
    assert response["ok"]
    return response["intent"]


@pytest.mark.parametrize("text,style", [
    ("sáng", "Bright"), ("BRIGHT", "Bright"), ("sang hon", "Bright"),
    ("đổi sang sáng", "Bright"), ("chuyển sang bright", "Bright"), ("ấm", "Warm"), ("tự nhiên", "Natural"),
])
def test_style_aliases(text, style):
    draft = parse(text)
    assert draft["status"] == "INTENT_OK"
    assert draft["styleTarget"] == style
    assert draft["changes"] == []


@pytest.mark.parametrize("text", [
    "không làm sáng", "đừng làm sáng", "not bright", "less bright",
    "sáng tác", "chuyển sang rock", "giọng sáng hơn",
])
def test_not_a_bright_profile_request(text):
    assert parse(text)["styleTarget"] is None


@pytest.mark.parametrize("text,expected", [
    ("giảm vocal", 35), ("tăng vocal", 65), ("reduce voice", 35),
    ("giảm nhẹ vocal", 40), ("không giảm vocal", 50), ("vocal 30%", 30),
    ("giảm chói vocal", 40),
])
def test_single_vocal_adjustment(text, expected):
    draft = parse(text)
    assert draft["status"] == "INTENT_OK"
    assert draft["goals"]["vocal"] == expected
    assert draft["preservePitchTiming"] is True


@pytest.mark.parametrize("text,initial", [
    ("Giọng rõ hơn nhưng giảm vocal", 50),
    ("giảm vocal và tăng vocal", 68),
    ("bright and increase vocal but reduce vocal", 38),
])
def test_conflict_preserves_draft(text, initial):
    draft = parse(text, vocal=initial, bass=42)
    assert draft["status"] == "INTENT_AMBIGUOUS"
    assert draft["conflict"] == "vocal"
    assert draft["goals"] == dict(vocal=initial, bass=42, space=50, punch=50)
    assert draft["changes"] == []
    assert draft.get("styleTarget") is None


@pytest.mark.parametrize("text", [
    "Tăng vocal. Giảm vocal.", "Giọng rõ hơn! Giảm vocal!",
    "Increase vocal? Reduce vocal.", "Tăng vocal…Giảm vocal",
    "Tăng vocal, Giảm vocal", "Tăng vocal; Giảm vocal",
    "Tăng vocal\nGiảm vocal", "Tăng vocal?! Giảm vocal.",
])
def test_punctuation_does_not_hide_conflicts(text):
    draft = parse(text)
    assert draft["status"] == "INTENT_AMBIGUOUS"
    assert draft["conflict"] == "vocal"
    assert draft["goals"]["vocal"] == 50
    assert draft["changes"] == []


@pytest.mark.parametrize("text,style,vocal", [
    ("sáng hơn. Tăng vocal.", "Bright", 65),
    ("không làm sáng. Tăng vocal.", None, 65),
    ("Bright! Don't increase vocal.", "Bright", 50),
    ("sáng hơn. Vocal 80%.", "Bright", 80),
])
def test_punctuated_style_and_vocal_are_independent(text, style, vocal):
    draft = parse(text)
    assert draft["status"] == "INTENT_OK"
    assert draft["styleTarget"] == style
    assert draft["goals"]["vocal"] == vocal


@pytest.mark.parametrize("value", ["80.5%", "80,5%", ".5%", "80.5 %"])
def test_decimal_percentage_is_not_split_into_commands(value):
    draft = parse(f"Tăng vocal. Bass {value}.", vocal=42)
    assert draft["status"] == "INTENT_UNSUPPORTED"
    assert draft["reason"] == "invalid_percentage"
    assert draft["goals"]["vocal"] == 42
    assert draft["changes"] == []


def test_punctuation_keeps_percentages_on_their_own_goals():
    draft = parse("vocal 30%,bass 80%; space 70%. Punch 60 %!")
    assert draft["status"] == "INTENT_OK"
    assert draft["goals"] == dict(vocal=30, bass=80, space=70, punch=60)


@pytest.mark.parametrize("constraint,instruction,goal", [
    ("Không tăng bass", "Tăng bass", "bass"),
    ("Đừng tăng bass", "Bass 80%", "bass"),
    ("Do not increase bass", "Increase bass", "bass"),
    ("Don't increase vocal", "Tăng vocal", "vocal"),
    ("Don’t reduce vocal", "Giảm vocal", "vocal"),
    ("Không tăng không gian", "Rộng hơn", "space"),
    ("Không giảm lực", "Giảm lực", "punch"),
])
@pytest.mark.parametrize("reverse", [False, True])
def test_prohibitions_are_draft_wide_and_directional(constraint, instruction, goal, reverse):
    first, second = (instruction, constraint) if reverse else (constraint, instruction)
    initial = dict(vocal=42, bass=51, space=49, punch=64)
    draft = parse(f"Bright. {first}. {second}!", **initial)
    assert draft["status"] == "INTENT_AMBIGUOUS"
    assert draft["conflict"] == goal
    assert draft["goals"] == initial
    assert draft["changes"] == []
    assert draft.get("styleTarget") is None


@pytest.mark.parametrize("text,bass,vocal", [
    ("Không tăng bass. Giảm bass.", 35, 50),
    ("Giảm bass. Không tăng bass.", 35, 50),
    ("Do not increase bass. Reduce bass.", 35, 50),
    ("Không tăng bass. Tăng vocal.", 50, 65),
    ("Don't increase bass. Don't reduce vocal. Increase vocal.", 50, 65),
    ("Don’t increase bass; bass 40%.", 40, 50),
    ("Không tăng bass. Bass 50%.", 50, 50),
])
def test_prohibition_does_not_suppress_compatible_or_independent_goals(text, bass, vocal):
    draft = parse(text)
    assert draft["status"] == "INTENT_OK"
    assert draft["goals"] == dict(vocal=vocal, bass=bass, space=50, punch=50)


@pytest.mark.parametrize("name", [
    '"Bright! Punch"', '“Bright! Punch”', "'Bright! Punch'", "‘Bright! Punch’",
    '"Đừng tăng bass. Vocal 20%!"', '"Tăng vocal và giảm vocal"',
    '"A. Pitch? Bass 80,5%!"', '"Don’t! Increase vocal!"', "'Don't increase bass!'",
])
def test_quoted_track_name_does_not_supply_keywords_or_punctuation(name):
    assert parse(f"Track {name}: giảm bass.") == parse('Track "Lead 1": giảm bass.')


def test_quoted_name_preserves_spelling_outside_normalized_command():
    name = '“Bản thu SÁNG! Punch, 80%”'
    draft = parse(f"Track {name}. Giảm bass.")
    assert draft["unsupportedClauses"] == [f"track {name}"]
    assert draft["goals"] == dict(vocal=50, bass=35, space=50, punch=50)
    assert draft.get("styleTarget") is None


def test_profile_and_decimal_validation_outside_quoted_name_still_apply():
    draft = parse('Track "Warm! Bass": Bright. Vocal 80%.')
    assert draft["status"] == "INTENT_OK"
    assert draft["styleTarget"] == "Bright"
    assert draft["goals"] == dict(vocal=80, bass=50, space=50, punch=50)
    assert parse('Track "Vocal 20%": bass 80.5%.')["reason"] == "invalid_percentage"


_INITIAL = dict(vocal=43, bass=55, space=35, punch=60)


@pytest.mark.parametrize("constraint,request_text,conflict", [
    ("Không đổi vocal", "Tăng vocal", "vocal"),
    ("Đừng thay đổi bass", "Giảm bass", "bass"),
    ("Đừng đổi bass", "Bass 54%", "bass"),
    ("Do not change vocal", "Reduce vocal", "vocal"),
    ("Don’t change voice", "Vocal 44%", "vocal"),
    ("Không thay đổi không gian", "Space 36%", "space"),
    ("Đừng đổi lực", "Giảm lực", "punch"),
    ("Do not decrease vocal", "Vocal 42%", "vocal"),
    ("No increase in vocal", "Vocal 44%", "vocal"),
    ("No decrease in the vocal", "Giảm vocal", "vocal"),
    ("Not bright", "Bright", "styleTarget"),
    ("Không làm sáng", "Sáng hơn", "styleTarget"),
    ("Not warm", "Warm", "styleTarget"),
    ("Không đổi sang tự nhiên", "Natural", "styleTarget"),
    ("Không tăng âm lượng", "Âm lượng lớn hơn", "loudness"),
    ("Not louder", "Louder", "loudness"),
    ("Không giảm chói", "Giảm chói", "harshness"),
    ("Không giảm vocal", "Giảm chói", "vocal"),
    ("Not warm", "Giảm chói", "styleTarget"),
])
@pytest.mark.parametrize("reverse", [False, True])
def test_prohibition_rejects_the_entire_draft(constraint, request_text, conflict, reverse):
    first, second = (request_text, constraint) if reverse else (constraint, request_text)
    # Even earlier independent proposals must not leak into an ambiguous draft.
    prefix = "Bass 68%." if conflict != "bass" else "Vocal 68%."
    draft = parse(f"{prefix} {first}. {second}.", **_INITIAL)
    assert draft["status"] == "INTENT_AMBIGUOUS"
    assert draft["conflict"] == conflict
    assert draft["goals"] == _INITIAL
    assert draft["changes"] == []
    assert draft.get("styleTarget") is None
    assert draft.get("loudnessDeltaLU", 0) == 0
    assert draft["preservePitchTiming"] is True


@pytest.mark.parametrize("text,overrides,style,loudness", [
    ("Không tăng bass. Giảm bass.", {"bass": 40}, None, 0),
    ("Đừng thay đổi bass. Bass 55%.", {}, None, 0),
    ("Không đổi vocal. Bass 54%.", {"bass": 54}, None, 0),
    ("Don't decrease vocal. Increase vocal.", {"vocal": 58}, None, 0),
    ("Không giảm chói. Giảm vocal.", {"vocal": 28}, None, 0),
    ("Không tăng chói. Giảm chói.", {"vocal": 33}, "Warm", 0),
    ("Not warm. Natural. Giảm chói.", {"vocal": 33}, "Natural", 0),
    ("Không giảm âm lượng. Louder.", {}, None, 1),
    ("Không làm sáng. Tự nhiên.", {}, "Natural", 0),
    ('Track "Not bright! Đừng đổi bass.": Bright. Giảm bass.', {"bass": 40}, "Bright", 0),
])
def test_compatible_constraints_remain_local(text, overrides, style, loudness):
    draft = parse(text, **_INITIAL)
    assert draft["status"] == "INTENT_OK"
    assert draft["goals"] == {**_INITIAL, **overrides}
    assert draft["styleTarget"] == style
    assert draft["loudnessDeltaLU"] == loudness


def test_conflict_discards_style_loudness_and_goal_proposals_together():
    draft = parse("Sáng hơn. Louder! Tăng vocal. Đừng thay đổi bass. Giảm bass.", **_INITIAL)
    assert draft["status"] == "INTENT_AMBIGUOUS"
    assert draft["goals"] == _INITIAL
    assert draft["changes"] == []
    assert draft.get("styleTarget") is None
    assert draft.get("loudnessDeltaLU", 0) == 0


@pytest.mark.parametrize("first,second,conflict", [
    ("Bass 40%", "Bass 30%", "bass"),
    ("Bass 70%", "Âm trầm 90%", "bass"),
    ("Bass 55%", "Low end 40%", "bass"),  # first equals the starting value
    ("Vocal 10%", "Voice 15%", "vocal"),
    ("Không gian 60%", "Reverb 70%", "space"),
    ("Lực 80%", "Punch 90%", "punch"),
    ("Bass 0%", "Bass 100%", "bass"),
    ("Ấm hơn", "Sáng hơn", "styleTarget"),
    ("Natural", "Bright", "styleTarget"),
    ("Warm", "Tự nhiên", "styleTarget"),
])
@pytest.mark.parametrize("reverse", [False, True])
def test_incompatible_single_value_assignments_restore_entire_draft(first, second, conflict, reverse):
    if reverse:
        first, second = second, first
    prefix = "Louder. Bass 40%." if conflict == "styleTarget" else "Louder. Bright."
    draft = parse(f"{prefix} {first} và {second}.", **_INITIAL)
    assert draft["status"] == "INTENT_AMBIGUOUS"
    assert draft["conflict"] == conflict
    assert draft["goals"] == _INITIAL
    assert draft["changes"] == []
    assert draft.get("styleTarget") is None
    assert draft.get("loudnessDeltaLU", 0) == 0
    assert draft["preservePitchTiming"] is True


@pytest.mark.parametrize("first,duplicate", [
    ("Bass 40%", "Âm trầm 40%"),
    ("Bass 0%", "Bass 0 %"),
    ("Space 35%", "Reverb 35%"),
    ("Punch 100%", "Lực 100%"),
    ("Vocal 35%", "Voice 035%"),
    ("Warm", "Ấm hơn"),
    ("Bright", "Sáng hơn"),
    ("Tự nhiên", "Natural"),
])
def test_repeated_canonical_assignment_is_idempotent(first, duplicate):
    assert parse(f"{first} and {duplicate}", **_INITIAL) == parse(first, **_INITIAL)


def test_assignments_preserve_compatible_other_fields_and_existing_delta_rules():
    draft = parse('Track "Bright! Punch": Warm. Bass 40%. Vocal 80%.', **_INITIAL)
    assert draft["status"] == "INTENT_OK"
    assert draft["styleTarget"] == "Warm"
    assert draft["goals"] == {**_INITIAL, "bass": 40, "vocal": 80}
    assert parse("Tăng bass. Bass 70%.", **_INITIAL)["goals"]["bass"] == 70
    assert parse("Bass 70%. Tăng bass.", **_INITIAL)["goals"]["bass"] == 85
    assert parse("Không tăng bass. Bass 40%.", **_INITIAL)["goals"]["bass"] == 40
    assert parse("Bass 40,5%. Bass 30%.", **_INITIAL)["reason"] == "invalid_percentage"
    assert parse("Giảm chói. Tự nhiên.", **_INITIAL)["styleTarget"] == "Natural"
