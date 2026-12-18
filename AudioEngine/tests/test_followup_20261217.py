"""Scoped Antigravity follow-up regressions; no application data or model downloads."""
import copy
import sys
from pathlib import Path
import pytest
from AudioEngine.intent_parser import parse_intent

@pytest.mark.parametrize("text,expected", [
    ("giảm đồng thời bass 30% và vocal 20% và punch", {"bass":30,"vocal":20,"punch":35}),
    ("giảm đồng thời bass và vocal 20% và punch", {"bass":35,"vocal":20,"punch":35}),
    ("tăng đồng thời bass 30% và vocal 20% và punch", {"bass":30,"vocal":20,"punch":65}),
])
def test_shared_direction_crosses_middle_absolute_value(text,expected):
    result=parse_intent(text)
    assert result["status"]=="INTENT_OK"
    for key,value in expected.items(): assert result["goals"][key]==value

@pytest.mark.parametrize("suffix",["nhé","nha","đi","ạ"])
def test_polite_suffix_is_not_an_unknown_instruction(suffix):
    result=parse_intent("giảm mạnh đồng thời bass và punch "+suffix)
    control=parse_intent("giảm mạnh đồng thời bass và punch")
    assert result["status"]==control["status"]=="INTENT_OK"
    assert result["goals"]==control["goals"]

def test_polite_text_inside_quotes_stays_data_and_negation_does_not_mutate():
    result=parse_intent('giảm mạnh đồng thời bass và punch "nha"')
    control=parse_intent('giảm mạnh đồng thời bass và punch "nhé"')
    assert result["status"]==control["status"]
    negated=parse_intent("không giảm đồng thời bass và punch nha")
    assert negated["goals"]=={"vocal":50,"bass":50,"space":50,"punch":50}

def test_bool_evidence_cannot_satisfy_numeric_zero_measurements():
    plugin=Path(__file__).resolve().parents[2]/"Plugin_Engine"
    sys.path.insert(0,str(plugin))
    import semantic_validator as sv
    import test_semantic as fixtures
    profile,evidence=fixtures.fixture()
    assert sv.profile(profile,evidence,fixtures.INST)
    rows=copy.deepcopy(evidence)
    changed=0
    for row in rows:
        if row["metricId"]=="mapping_roundtrip_normalized" and row["canonicalValue"]==0:
            row["canonicalValue"]=False;changed+=1
    assert changed==2
    with pytest.raises(ValueError,match="mapping measurement"):
        sv.profile(profile,rows,fixtures.INST)


def test_enum_membership_does_not_coerce_false_to_zero(monkeypatch):
    plugin=Path(__file__).resolve().parents[2]/"Plugin_Engine"
    sys.path.insert(0,str(plugin))
    import semantic_validator as sv
    import test_semantic as fixtures
    mapping=copy.deepcopy(fixtures.M)
    mapping["evidenceIds"]=["enum-evidence"]
    mapping["domain"]={"min":None,"max":None,"allowedValues":[False]}
    mapping["conversion"]={"kind":"enum","points":[],"enumMap":{"false":0.5}}
    alias=copy.deepcopy(sv.AL["gain.db"])
    alias["enum"]=[0]
    alias["type"]="string"
    monkeypatch.setitem(sv.AL,"gain.db",alias)
    with pytest.raises(ValueError,match="outside canonical enum"):
        sv.mapping(mapping,{"g":fixtures.DESC})
