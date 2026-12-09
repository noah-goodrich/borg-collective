"""Unit tests for borg_core.recon.core (pure logic, no I/O)."""

import re
from pathlib import Path

from borg_core.recon import core

VALID_ITEM = {
    "project": "p",
    "source": "s",
    "ref": "r#1",
    "title": "t",
    "state": "open",
    "changed": "c",
    "owner": "you",
    "action_needed": True,
    "urgency": "now",
    "one_line": "ol",
}


def _item(**overrides):
    item = dict(VALID_ITEM)
    item.update(overrides)
    return item


# ── epoch/since ──────────────────────────────────────────────────────────────


def test_epoch_to_iso():
    assert core.epoch_to_iso(1704171845) == "2024-01-02T05:04:05Z"


def test_epoch_to_iso_is_the_shared_timefmt_function():
    # AC5: this used to be a locally-defined function, byte-identical to borg_core.link.core's
    # format_iso and an inline literal in recon/cli.py. Fails before this dedup; after, it re-exports
    # the one shared definition.
    from borg_core import timefmt  # noqa: PLC0415 -- test-local, mirrors module's own import

    assert core.epoch_to_iso is timefmt.epoch_to_iso


def test_resolve_since_explicit_wins():
    assert core.resolve_since("2025-01-02T03:04:05Z", 111, "marker", 222) == "2025-01-02T03:04:05Z"


def test_resolve_since_checkpoint_epoch_when_no_explicit():
    result = core.resolve_since("", 1704171845, "marker", 222)
    assert result == "2024-01-02T05:04:05Z"


def test_resolve_since_marker_when_no_checkpoint():
    assert core.resolve_since("", None, "2023-05-05T05:05:05Z", 222) == "2023-05-05T05:05:05Z"


def test_resolve_since_fallback_when_nothing_else():
    result = core.resolve_since("", None, None, 1704171845)
    assert result == "2024-01-02T05:04:05Z"


def test_resolve_since_empty_marker_falls_through_to_fallback():
    result = core.resolve_since("", None, "", 1704171845)
    assert result == "2024-01-02T05:04:05Z"


# ── adapter dedup ────────────────────────────────────────────────────────────


def test_dedup_adapters_first_wins():
    candidates = [("dup", "/user/recon-adapter-dup"), ("dup", "/repo/recon-adapter-dup")]
    assert core.dedup_adapters(candidates) == [("dup", "/user/recon-adapter-dup")]


def test_dedup_adapters_preserves_order_of_distinct_sources():
    candidates = [("alpha", "/a"), ("beta", "/b")]
    assert core.dedup_adapters(candidates) == [("alpha", "/a"), ("beta", "/b")]


def test_dedup_adapters_empty():
    assert core.dedup_adapters([]) == []


# ── schema validation ────────────────────────────────────────────────────────


def test_validate_item_accepts_well_formed_item():
    assert core.validate_item(VALID_ITEM) is True


def test_validate_item_rejects_bad_owner_enum():
    assert core.validate_item(_item(owner="boss")) is False


def test_validate_item_rejects_bad_urgency_enum():
    assert core.validate_item(_item(urgency="soon")) is False


def test_validate_item_rejects_missing_required_field():
    item = dict(VALID_ITEM)
    del item["ref"]
    assert core.validate_item(item) is False


def test_validate_item_rejects_non_dict():
    assert core.validate_item("not a dict") is False


def test_validate_item_rejects_non_bool_action_needed():
    assert core.validate_item(_item(action_needed="yes")) is False


def test_validate_track_accepts_track_object():
    assert core.validate_track({"source": "s", "summary": "ok", "items": []}) is True


def test_validate_track_rejects_non_dict():
    assert core.validate_track("RAW LOG DUMP not json") is False


def test_validate_track_rejects_missing_items_array():
    assert core.validate_track({"source": "s", "summary": "ok"}) is False


# ── adapter output processing ───────────────────────────────────────────────


def test_process_adapter_output_valid_track_marked_ok():
    raw = f'{{"source":"demo","summary":"1 item","items":[{_item_json()}]}}'
    result = core.process_adapter_output("demo", raw, 0)
    assert result["ok"] is True
    assert len(result["items"]) == 1
    assert result["dropped"] == 0


def _item_json():
    import json

    return json.dumps(VALID_ITEM)


def test_process_adapter_output_nonzero_rc_is_failed_track():
    result = core.process_adapter_output("broken", "RAW LOG DUMP not json", 1)
    assert result["ok"] is False
    assert result["items"] == []


def test_process_adapter_output_malformed_json_is_failed_track():
    result = core.process_adapter_output("broken", "RAW LOG DUMP not json", 0)
    assert result["ok"] is False


def test_process_adapter_output_empty_stdout_is_failed_track():
    result = core.process_adapter_output("empty", "", 0)
    assert result["ok"] is False


def test_process_adapter_output_drops_malformed_items_and_counts_them():
    bad = _item(owner="BOGUS")
    import json

    raw = json.dumps({"source": "mix", "summary": "m", "items": [VALID_ITEM, bad]})
    result = core.process_adapter_output("mix", raw, 0)
    assert len(result["items"]) == 1
    assert result["dropped"] == 1


def test_build_failed_track_shape():
    track = core.build_failed_track("src", 1)
    assert track == {
        "source": "src",
        "summary": "track failed (rc=1) or emitted malformed output",
        "items": [],
        "ok": False,
    }


def test_build_postprocess_failed_track_shape():
    track = core.build_postprocess_failed_track("src")
    assert track["ok"] is False
    assert track["summary"] == "post-processing failed"


# ── merge by repository ──────────────────────────────────────────────────────


def test_merge_by_repository_groups_items_under_repository_key():
    t1 = {"items": [_item(project="alpha")]}
    t2 = {"items": [_item(project="beta"), _item(project="alpha", ref="r#9")]}
    result = core.merge_by_repository([t1, t2])
    assert len(result["alpha"]) == 2
    assert len(result["beta"]) == 1


def test_merge_by_repository_skips_items_without_repository():
    t1 = {"items": [{"source": "s"}]}
    assert core.merge_by_repository([t1]) == {}


# ── checkpoint blockers extraction ──────────────────────────────────────────


def test_extract_checkpoint_blockers_captures_section():
    text = "# checkpoint\n## 4. Blockers\n- repo#7 waiting on review\n## 5. Next Session\ndo stuff\n"
    result = core.extract_checkpoint_blockers(text)
    assert "repo#7 waiting on review" in result
    assert "do stuff" not in result


def test_extract_checkpoint_blockers_no_heading():
    assert core.extract_checkpoint_blockers("# checkpoint\nnothing here\n") == ""


# ── owned items ─────────────────────────────────────────────────────────────

NEXT_SESSION = (
    "## 5. Next Session\n\n"
    "1. **First task.** Do the thing\n"
    "   wrapped onto a second line.\n"
    "   - sub-bullet one\n"
    "   - sub-bullet two\n\n"
    "2. Second task\n"
)


def test_owned_items_new_form_waits_on_you():
    text = "## 4. Blockers\n\nWaits on you:\n- **Rotate key.** by Friday\n- Pick a name\n\n## 5. Next Session\n"
    assert core.checkpoint_owned_items(text) == [
        {"text": "Rotate key. by Friday", "owner": "YOU"},
        {"text": "Pick a name", "owner": "YOU"},
    ]


def test_owned_items_legacy_form_after_a_sentence_and_numbered():
    text = (
        "## 4 Blockers\nNo blockers for the Queen. These wait on Pat:\n\n1. one\n2. two\n   more\n## 5. Next Session\n"
    )
    assert core.checkpoint_owned_items(text) == [
        {"text": "one", "owner": "YOU"},
        {"text": "two more", "owner": "YOU"},
    ]


def test_owned_items_lead_in_is_case_insensitive():
    assert core.checkpoint_owned_items("## 4. Blockers\nWAITS ON YOU:\n- x\n") == [{"text": "x", "owner": "YOU"}]


def test_owned_items_no_blockers_prose_yields_nothing():
    assert core.checkpoint_owned_items("## 4. Blockers\n\nNo blockers.\n\n## 5. Next Session\n") == []


def test_owned_items_waits_on_you_none_yields_nothing():
    assert core.checkpoint_owned_items("## 4. Blockers\n\nWaits on you: none\n- stray bullet\n") == []


def test_owned_items_bullets_without_a_lead_in_are_not_waits():
    assert core.checkpoint_owned_items("## 4. Blockers\n- Noah must copy the file\n") == []


def test_owned_items_stop_at_the_first_prose_line():
    text = "## 4. Blockers\nWaits on you:\n- one\nBack to prose.\n- not a wait\n"
    assert core.checkpoint_owned_items(text) == [{"text": "one", "owner": "YOU"}]


def test_owned_items_next_session_numbered_with_nested_sub_bullets():
    assert core.checkpoint_owned_items("## 4. Blockers\nNo blockers.\n\n" + NEXT_SESSION) == [
        {
            "text": "First task. Do the thing wrapped onto a second line. - sub-bullet one - sub-bullet two",
            "owner": "AGENT",
        },
        {"text": "Second task", "owner": "AGENT"},
    ]


def test_owned_items_strip_emphasis_markers_and_keep_the_words():
    text = (
        "## 4. Blockers\nWaits on you:\n"
        "- **Rotate key** by __Friday__, then *confirm* and _file_ it\n"
        "- Keep snake_case_names and 2 * 3 intact\n"
        "## 5. Next Session\n1. ***Ship*** the `a*b*c` thing\n"
    )
    assert [item["text"] for item in core.checkpoint_owned_items(text)] == [
        "Rotate key by Friday, then confirm and file it",
        "Keep snake_case_names and 2 * 3 intact",
        "Ship the `a*b*c` thing",
    ]


def test_owned_items_never_truncates():
    long = "word " * 100
    assert core.checkpoint_owned_items(f"## 5. Next Session\n1. {long}\n") == [{"text": long.strip(), "owner": "AGENT"}]


def test_owned_items_without_either_section():
    assert core.checkpoint_owned_items("# checkpoint\n## 1. Goal\n- a bullet\n") == []
    assert core.checkpoint_owned_items("") == []


# ── contradiction detection ─────────────────────────────────────────────────


def test_repository_contradictions_flags_resolved_item_still_blocking():
    items = [_item(project="alpha", ref="repo#7", state="merged")]
    result = core.repository_contradictions("alpha", "- repo#7 waiting on review", items)
    assert len(result) == 1
    assert result[0]["ref"] == "repo#7"


def test_repository_contradictions_empty_when_item_not_resolved():
    items = [_item(ref="repo#7", state="open")]
    result = core.repository_contradictions("alpha", "- repo#7 waiting on review", items)
    assert result == []


def test_repository_contradictions_empty_when_no_blockers():
    items = [_item(state="merged")]
    assert core.repository_contradictions("alpha", "", items) == []


def test_repository_contradictions_ignores_non_string_state_or_ref():
    items = [{"state": None, "ref": "repo#7"}]
    assert core.repository_contradictions("alpha", "- repo#7", items) == []


# ── assemble + digest ───────────────────────────────────────────────────────


def test_assemble_builds_expected_shape():
    doc = core.assemble("since", "gen", [{"source": "s"}], {"alpha": []}, [])
    assert doc == {
        "since": "since",
        "generated_at": "gen",
        "sources": [{"source": "s"}],
        "items_by_project": {"alpha": []},
        "contradictions": [],
    }


def test_build_sources_summary():
    tracks = [{"source": "s", "summary": "ok", "items": [VALID_ITEM], "dropped": 2}]
    result = core.build_sources_summary(tracks)
    assert result == [{"source": "s", "summary": "ok", "ok": True, "count": 1, "dropped": 2, "deduped": 0}]


def _dup_item(ref, source, changed="2026-01-01T00:00:00Z", state="open", repository="p"):
    return dict(VALID_ITEM, ref=ref, source=source, changed=changed, state=state, project=repository)


def _dup_track(source, items):
    return {"source": source, "summary": "ok", "ok": True, "dropped": 0, "items": items}


class TestDedupCrossSource:
    def test_the_newer_report_of_a_shared_ref_wins(self):
        tracks = [
            _dup_track("github", [_dup_item("r#1", "github", changed="2026-01-02T00:00:00Z")]),
            _dup_track("tracker", [_dup_item("r#1", "tracker", changed="2026-01-01T00:00:00Z")]),
        ]
        deduped, _ = core.dedup_cross_source(tracks)
        assert [it["source"] for it in deduped[0]["items"]] == ["github"]
        assert deduped[1]["items"] == []
        assert (deduped[0]["deduped"], deduped[1]["deduped"]) == (0, 1)

    def test_prose_prefix_does_not_beat_a_newer_timestamp(self):
        # `changed` is prose; the github adapter emits "updated <ISO>; ...". Raw lexical compare
        # would let any prefix sorting above "2" win forever ("u" > "2"). The embedded timestamp
        # must decide: here the bare-ISO source is NEWER and must win despite the github prefix.
        tracks = [
            _dup_track(
                "github",
                [_dup_item("r#1", "github", changed="updated 2026-01-01T00:00:00Z; state=open")],
            ),
            _dup_track("tracker", [_dup_item("r#1", "tracker", changed="2026-01-02T00:00:00Z")]),
        ]
        deduped, _ = core.dedup_cross_source(tracks)
        assert deduped[0]["items"] == []
        assert [it["source"] for it in deduped[1]["items"]] == ["tracker"]

    def test_items_with_no_timestamp_in_changed_lose_to_any_timestamped_report(self):
        tracks = [
            _dup_track("a", [_dup_item("r#1", "a", changed="recently, honest")]),
            _dup_track("b", [_dup_item("r#1", "b", changed="2026-01-01T00:00:00Z")]),
        ]
        deduped, _ = core.dedup_cross_source(tracks)
        assert [it["source"] for it in deduped[1]["items"]] == ["b"]
        assert deduped[0]["deduped"] == 1

    def test_a_changed_tie_keeps_the_first_track_deterministically(self):
        # Track order is adapter discovery order; the outcome must not depend on dict luck.
        tracks = [
            _dup_track("a", [_dup_item("r#1", "a")]),
            _dup_track("b", [_dup_item("r#1", "b")]),
        ]
        deduped, _ = core.dedup_cross_source(tracks)
        assert [it["source"] for it in deduped[0]["items"]] == ["a"]
        assert deduped[1]["deduped"] == 1

    def test_a_state_disagreement_between_sources_is_a_contradiction(self):
        tracks = [
            _dup_track("github", [_dup_item("r#1", "github", changed="2026-01-02T00:00:00Z", state="merged")]),
            _dup_track("tracker", [_dup_item("r#1", "tracker", changed="2026-01-01T00:00:00Z", state="open")]),
        ]
        _, contradictions = core.dedup_cross_source(tracks)
        assert len(contradictions) == 1
        c = contradictions[0]
        assert c["ref"] == "r#1"
        assert "github" in c["kept_says"] and "merged" in c["kept_says"]
        assert "tracker" in c["dropped_says"] and "open" in c["dropped_says"]

    def test_agreeing_duplicates_dedupe_without_a_contradiction(self):
        tracks = [
            _dup_track("github", [_dup_item("r#1", "github", changed="2026-01-02T00:00:00Z")]),
            _dup_track("tracker", [_dup_item("r#1", "tracker")]),
        ]
        deduped, contradictions = core.dedup_cross_source(tracks)
        assert contradictions == []
        assert deduped[1]["deduped"] == 1

    def test_distinct_refs_pass_through_untouched(self):
        tracks = [
            _dup_track("github", [_dup_item("r#1", "github")]),
            _dup_track("tracker", [_dup_item("PROJ-123", "tracker")]),
        ]
        deduped, contradictions = core.dedup_cross_source(tracks)
        assert len(deduped[0]["items"]) == 1 and len(deduped[1]["items"]) == 1
        assert (deduped[0]["deduped"], deduped[1]["deduped"]) == (0, 0)
        assert contradictions == []

    def test_items_without_a_ref_are_never_deduped(self):
        no_ref = dict(VALID_ITEM, source="a")
        no_ref.pop("ref")
        tracks = [_dup_track("a", [no_ref]), _dup_track("b", [dict(no_ref, source="b")])]
        deduped, _ = core.dedup_cross_source(tracks)
        assert len(deduped[0]["items"]) == 1 and len(deduped[1]["items"]) == 1


def test_dedup_compares_across_utc_offsets_not_strings():
    # Opus review finding 4: -07:00 17:30 IS newer than 23:00Z; string compare would invert it.
    tracks = [
        _dup_track("github", [_dup_item("r#1", "github", changed="updated 2026-08-21T23:00:00Z")]),
        _dup_track("tracker", [_dup_item("r#1", "tracker", changed="2026-08-21T17:30:00-07:00")]),
    ]
    deduped, _ = core.dedup_cross_source(tracks)
    assert deduped[0]["items"] == []
    assert [it["source"] for it in deduped[1]["items"]] == ["tracker"]


def test_dedup_timestamp_without_offset_is_taken_as_utc():
    tracks = [
        _dup_track("a", [_dup_item("r#1", "a", changed="2026-08-21T10:00:00")]),
        _dup_track("b", [_dup_item("r#1", "b", changed="2026-08-21T11:00:00Z")]),
    ]
    deduped, _ = core.dedup_cross_source(tracks)
    assert [it["source"] for it in deduped[1]["items"]] == ["b"]


def test_dedup_repository_divergence_is_a_contradiction():
    # Opus review finding 5: the loser's copy leaves its repository bucket entirely — the
    # --projects filter then drops the item silently unless this surfaces.
    tracks = [
        _dup_track("github", [_dup_item("r#1", "github", changed="2026-01-01T00:00:00Z", repository="ingle")]),
        _dup_track("tracker", [_dup_item("r#1", "tracker", changed="2026-01-02T00:00:00Z", repository="acme-de")]),
    ]
    _, contradictions = core.dedup_cross_source(tracks)
    projected = [c for c in contradictions if "different repositories" in c["note"]]
    assert len(projected) == 1
    assert "acme-de" in projected[0]["kept_says"]
    assert "ingle" in projected[0]["dropped_says"]


def test_render_digest_notes_deduped_items():
    doc = core.assemble(
        "since", "gen", [{"source": "s", "summary": "ok", "ok": True, "dropped": 0, "deduped": 2}], {}, []
    )
    assert "(deduped 2 cross-source)" in core.render_digest(doc)


def test_render_digest_quiet_sweep():
    doc = core.assemble("2025-01-01T00:00:00Z", "2025-01-02T00:00:00Z", [], {}, [])
    output = core.render_digest(doc)
    assert "quiet sweep" in output
    assert "since 2025-01-01T00:00:00Z" in output


def test_render_digest_with_items_and_contradictions():
    doc = core.assemble(
        "since",
        "gen",
        [{"source": "github", "summary": "ok", "ok": True, "count": 1, "dropped": 0}],
        {"alpha": [VALID_ITEM]},
        [{"project": "alpha", "ref": "repo#7", "note": "confirm and update"}],
    )
    output = core.render_digest(doc)
    assert "github: ok" in output
    assert "Contradictions to resolve (1):" in output
    assert "alpha" in output
    assert "ol" in output


def test_render_digest_marks_failed_source():
    doc = core.assemble("since", "gen", [{"source": "s", "summary": "boom", "ok": False, "dropped": 0}], {}, [])
    output = core.render_digest(doc)
    assert "[FAILED]" in output


def test_render_digest_notes_dropped_items():
    doc = core.assemble("since", "gen", [{"source": "s", "summary": "ok", "ok": True, "dropped": 3}], {}, [])
    output = core.render_digest(doc)
    assert "dropped 3 malformed" in output


# ── the link-up template and the parser cannot drift apart ───────────────────────────────────────────

_SKILL = Path(__file__).resolve().parents[2] / "skills" / "borg-link-up" / "SKILL.md"


def _template_example() -> str:
    """The fenced `Waits on you:` example the link-up skill carries, read from the skill file itself."""
    reference = _SKILL.parent / "references" / "decision-card.md"
    found = re.search(r"```markdown\n(Waits on you:\n(?:(?:- |  ).*\n)+)```", reference.read_text(encoding="utf-8"))
    assert found, "borg-link-up/references/decision-card.md no longer carries a fenced `Waits on you:` example"
    return found[1]


def test_the_link_up_templates_own_example_parses_into_a_card_and_a_one_liner():
    example = _template_example()
    body = f"tl;dr x\n\n## 4. Blockers\n\nNo blockers.\n\n{example}\n## 5. Next Session\n\n1. Do the next thing\n"
    items = core.checkpoint_owned_items(body)
    assert [item["owner"] for item in items] == ["YOU", "YOU", "AGENT"]
    card, chore = items[0], items[1]
    assert card["text"].endswith("/issues/97") and "\n" not in card["text"]
    parts = card["decision_card"]
    assert all(label in parts for label in ("Context:", "Why open:", "Options:", "Pro:", "Con:", "Runs:", "Recommend:"))
    assert chore == {"text": "Rotate the demo token in the vault.", "owner": "YOU"}


def test_the_link_up_templates_none_form_yields_no_you_items():
    assert "`Waits on you: none`" in _SKILL.read_text(encoding="utf-8")
    body = "## 4. Blockers\n\nNo blockers.\n\nWaits on you: none\n\n## 5. Next Session\n\n1. Do the next thing\n"
    assert core.checkpoint_owned_items(body) == [{"text": "Do the next thing", "owner": "AGENT"}]


_CARD_TEXT = (
    "## 4. Blockers\n\nWaits on you:\n"
    "- **Close #97 or restate its scope?** https://github.com/o/r/issues/97\n"
    "  - Context: the issue asks for X, but #101 shipped X.\n"
    "  - Options:\n"
    "    - Close it. Pro: clean board. Con: loses the Y ask. Runs: gh issue close 97.\n"
    "    - Restate it. Pro: keeps Y. Con: stays open. Runs: gh issue edit 97.\n"
    "  - Recommend: close it.\n"
    "- Rotate the demo token\n\n## 5. Next Session\n1. go\n"
)


def test_owned_items_decision_card_keeps_the_title_as_text_and_the_whole_card():
    items = core.checkpoint_owned_items(_CARD_TEXT)
    assert [item["owner"] for item in items] == ["YOU", "YOU", "AGENT"]
    card = items[0]
    assert card["text"] == "Close #97 or restate its scope? https://github.com/o/r/issues/97"
    assert card["decision_card"].splitlines()[0] == card["text"]
    assert "  - Recommend: close it." in card["decision_card"].splitlines()
    assert "    - Close it. Pro: clean board. Con: loses the Y ask. Runs: gh issue close 97." in card["decision_card"]


def test_owned_items_one_liner_beside_a_card_stays_a_plain_item():
    assert core.checkpoint_owned_items(_CARD_TEXT)[1] == {"text": "Rotate the demo token", "owner": "YOU"}


def test_owned_items_wrapped_one_liner_is_not_a_card():
    text = "## 4. Blockers\nWaits on you:\n- Rotate the\n  demo token\n"
    assert core.checkpoint_owned_items(text) == [{"text": "Rotate the demo token", "owner": "YOU"}]


def test_owned_items_plain_sub_bullet_detail_stays_in_the_one_liner():
    text = "## 4. Blockers\nWaits on you:\n- Merge #551\n  - blocked on the macOS check, rerun first\n"
    assert core.checkpoint_owned_items(text) == [
        {"text": "Merge #551 - blocked on the macOS check, rerun first", "owner": "YOU"}
    ]


def test_owned_items_wrapped_card_title_is_joined_before_emphasis_is_stripped():
    text = (
        "## 4. Blockers\nWaits on you:\n"
        "- **Close #97 or restate\n"
        "  its scope?** https://github.com/o/r/issues/97\n"
        "  - Context: the issue asks for X.\n"
        "  - Recommend: close it.\n"
    )
    card = core.checkpoint_owned_items(text)[0]
    assert card["text"] == "Close #97 or restate its scope? https://github.com/o/r/issues/97"
    assert "*" not in card["decision_card"]
    assert card["decision_card"].splitlines()[0] == card["text"]
    assert card["decision_card"].splitlines()[1] == "  - Context: the issue asks for X."


def test_owned_items_lone_context_sub_bullet_is_detail_not_a_card():
    text = "## 4. Blockers\nWaits on you:\n- Rotate the demo token\n  - Context: it expires Friday.\n"
    assert core.checkpoint_owned_items(text) == [
        {"text": "Rotate the demo token - Context: it expires Friday.", "owner": "YOU"}
    ]


def test_owned_items_context_with_a_decision_field_is_still_a_card():
    text = "## 4. Blockers\nWaits on you:\n- Pick one?\n  - Context: two ways.\n  - Why open: blocks the release.\n"
    item = core.checkpoint_owned_items(text)[0]
    assert item["text"] == "Pick one?"
    assert "  - Context: two ways." in item["decision_card"]


def test_owned_items_wrapped_one_liner_with_numbered_continuation_keeps_all_its_text():
    text = "## 4. Blockers\nWaits on you:\n- Choose between the plans,\n  1) Option A or\n  2) Recommend B\n"
    assert core.checkpoint_owned_items(text) == [
        {"text": "Choose between the plans, 1) Option A or 2) Recommend B", "owner": "YOU"}
    ]


def test_the_decision_card_reference_example_parses_into_a_card_and_a_one_liner():
    reference = (_SKILL.parent / "references" / "decision-card.md").read_text(encoding="utf-8")
    found = re.search(r"```markdown\n(Waits on you:\n(?:(?:- |  ).*\n)+)```", reference)
    assert found, "borg-link-up/references/decision-card.md no longer carries a fenced `Waits on you:` example"
    body = f"## 4. Blockers\n\n{found[1]}\n## 5. Next Session\n\n1. go\n"
    items = core.checkpoint_owned_items(body)
    assert [item["owner"] for item in items] == ["YOU", "YOU", "AGENT"]
    card = items[0]
    assert "\n" not in card["text"] and card["text"].endswith("/issues/97")
    assert all(label in card["decision_card"] for label in ("Context:", "Why open:", "Options:", "Recommend:"))
    assert items[1] == {"text": "Rotate the demo token in the vault.", "owner": "YOU"}


def test_owned_items_old_one_line_card_shape_still_parses():
    text = (
        "## 4. Blockers\nWaits on you:\n- Close #97?\n"
        "  - Context: stale. Why open: blocks the board. Options: close or restate. Recommend: close.\n"
    )
    item = core.checkpoint_owned_items(text)[0]
    assert item["text"] == "Close #97?"
    assert item["decision_card"].splitlines()[0] == "Close #97?"
    assert "Recommend: close." in item["decision_card"]


def test_owned_items_lone_context_chore_stays_plain_detail_with_no_field_words():
    text = "## 4. Blockers\nWaits on you:\n- Rotate the token\n  - Context: the vault entry, expires Friday.\n"
    item = core.checkpoint_owned_items(text)[0]
    assert "decision_card" not in item
