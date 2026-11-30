"""Tests for the turn boundary and the once-per-turn rule of `hook.verdict`. Entries are synthetic: only the fields
that tell an injected or typed entry apart are reproduced."""

import json
import os
import time

import pytest

from borg_core.decisiongate import core, hook

DECISION = "Done.\n\n## Needs Noah\n- #97, close or restate scope\n"


def _user(content, **extra):
    return {"type": "user", "message": {"role": "user", "content": content}, **extra}


def _assistant(*blocks):
    return {"type": "assistant", "message": {"role": "assistant", "content": list(blocks)}}


def _text(text):
    return {"type": "text", "text": text}


ASK = {"type": "tool_use", "id": "tu1", "name": "AskUserQuestion", "input": {"questions": []}}
RESULT = {"type": "tool_result", "tool_use_id": "tu1", "content": "ok"}


def _payload(tmp_path, entries, **extra):
    path = tmp_path / "t.jsonl"
    path.write_text("\n".join(json.dumps(e) for e in entries) + "\n", encoding="utf-8")
    return {"session_id": "s1", "transcript_path": str(path), **extra}


def _asked_then(injected):
    return [
        _user("what is open?", origin={"kind": "human"}, uuid="u1"),
        _assistant(ASK),
        _user([RESULT]),
        injected,
        _assistant(_text(DECISION)),
    ]


def test_task_notification_origin_is_not_a_prompt(tmp_path):
    note = _user("<task-notification>done</task-notification>", origin={"kind": "task-notification"}, uuid="u2")
    assert hook.verdict(_payload(tmp_path, _asked_then(note))) is None


def test_peer_origin_is_not_a_prompt(tmp_path):
    peer = _user("hello from another session", origin={"kind": "peer"}, uuid="u2")
    assert hook.verdict(_payload(tmp_path, _asked_then(peer))) is None


def test_injected_opening_tag_without_origin_is_not_a_prompt(tmp_path):
    note = _user("<task-notification>done</task-notification>", uuid="u2")
    reminder = _user([_text("<system-reminder>x</system-reminder>")], uuid="u3")
    assert hook.verdict(_payload(tmp_path, _asked_then(note))) is None
    assert hook.verdict(_payload(tmp_path, _asked_then(reminder), session_id="s2")) is None


def test_a_typed_prompt_after_an_ask_still_starts_a_new_turn(tmp_path):
    typed = _user("and now?", origin={"kind": "human"}, uuid="u2")
    assert hook.verdict(_payload(tmp_path, _asked_then(typed))) == {"decision": "block", "reason": core.reason()}


def test_image_only_prompt_starts_a_turn(tmp_path):
    image = _user([{"type": "image", "source": {"type": "base64", "data": "x"}}], uuid="u2")
    assert hook.verdict(_payload(tmp_path, _asked_then(image))) == {"decision": "block", "reason": core.reason()}


def test_a_second_stop_for_the_same_turn_passes_without_stop_hook_active(tmp_path):
    entries = [_user("what is open?", uuid="u1"), _assistant(_text(DECISION))]
    payload = _payload(tmp_path, entries)
    assert hook.verdict(payload) == {"decision": "block", "reason": core.reason()}
    assert hook.verdict(payload) is None


def test_the_next_turn_can_block_again(tmp_path):
    first = [_user("what is open?", uuid="u1"), _assistant(_text(DECISION))]
    assert hook.verdict(_payload(tmp_path, first)) is not None
    second = first + [_user("and now?", uuid="u2"), _assistant(_text(DECISION))]
    assert hook.verdict(_payload(tmp_path, second)) is not None


def test_another_session_is_not_silenced_by_a_marker(tmp_path):
    entries = [_user("what is open?", uuid="u1"), _assistant(_text(DECISION))]
    assert hook.verdict(_payload(tmp_path, entries)) is not None
    assert hook.verdict(_payload(tmp_path, entries, session_id="s2")) is not None


def test_our_own_block_fed_back_is_not_a_new_prompt(tmp_path):
    feedback = _user("Stop hook feedback:\n" + core.reason(), uuid="u2")
    entries = [
        _user("what is open?", uuid="u1"),
        _assistant(ASK),
        _user([RESULT]),
        feedback,
        _assistant(_text(DECISION)),
    ]
    assert hook.verdict(_payload(tmp_path, entries)) is None


def _cortex_user(text, entry_id):
    return {"id": entry_id, "role": "user", "content": [{"type": "text", "text": text, "is_user_prompt": True}]}


def _cortex_assistant(text, entry_id):
    return {"id": entry_id, "role": "assistant", "content": [{"type": "text", "text": text}]}


def test_cortex_repeated_prompt_text_is_a_new_turn_by_entry_id(tmp_path):
    first = [_cortex_user("continue", "u1"), _cortex_assistant(DECISION, "a1")]
    assert hook.verdict(_payload(tmp_path, first)) is not None
    second = first + [_cortex_user("continue", "u2"), _cortex_assistant(DECISION, "a2")]
    assert hook.verdict(_payload(tmp_path, second)) is not None
    assert hook.verdict(_payload(tmp_path, second)) is None


NOTE = _user("<task-notification>done</task-notification>", origin={"kind": "task-notification"}, uuid="u2")


def _decision_then_note(*after):
    return [
        _user("what is open?", origin={"kind": "human"}, uuid="u1"),
        _assistant(_text("Waits on you: merge #97 or close it?")),
        NOTE,
        *after,
    ]


def test_a_notification_ends_the_run_so_a_later_plain_message_passes(tmp_path):
    entries = _decision_then_note(_assistant(_text("Agent finished; all green.")))
    assert hook.verdict(_payload(tmp_path, entries)) is None


def test_a_decision_list_after_the_notification_still_blocks(tmp_path):
    entries = _decision_then_note(_assistant(_text(DECISION)))
    assert hook.verdict(_payload(tmp_path, entries)) == {"decision": "block", "reason": core.reason()}


def test_an_ask_before_the_notification_still_counts_for_the_turn(tmp_path):
    assert hook.verdict(_payload(tmp_path, _asked_then(NOTE))) is None


def _blocks(payload):
    return hook.verdict(payload) == {"decision": "block", "reason": core.reason()}


def test_a_borg_link_on_a_later_prompt_line_is_still_gated(tmp_path):
    first = [_user("/borg-link --overview", uuid="u1"), _assistant(_text("```\nthe page\n```\n" + DECISION))]
    assert hook.verdict(_payload(tmp_path, first)) is None
    later = [_user("notes first\n/borg-link --overview", uuid="u1"), _assistant(_text(DECISION))]
    assert _blocks(_payload(tmp_path, later, session_id="s2"))
    tagged = [_user("see this\n<command-name>/borg-link</command-name>", uuid="u1"), _assistant(_text(DECISION))]
    assert _blocks(_payload(tmp_path, tagged, session_id="s3"))


def test_a_truncated_read_that_lost_the_prompt_passes(tmp_path, monkeypatch):
    monkeypatch.setattr(hook, "TAIL_BYTES", 1200)
    filler = [_assistant(_text("x" * 100)) for _ in range(30)]
    lost = [_user("/borg-link", uuid="u1"), *filler, _assistant(_text(DECISION))]
    assert hook.verdict(_payload(tmp_path, lost)) is None
    kept = [*filler, _user("what is open?", uuid="u2"), _assistant(_text(DECISION))]
    assert _blocks(_payload(tmp_path, kept, session_id="s2"))


def test_an_untruncated_transcript_with_no_prompt_still_blocks(tmp_path):
    assert _blocks(_payload(tmp_path, [_assistant(_text(DECISION))]))


@pytest.mark.parametrize(
    "wrap",
    [
        "Stop hook feedback:\n{reason}",
        "Stop hook feedback:\n[/home/x/hooks/borg-decision-gate.sh]: {reason}",
        "Stop hook feedback: [/home/x/hooks/borg-decision-gate.sh]: {reason}",
        "[/home/x/hooks/borg-decision-gate.sh]: Stop hook feedback: {reason}",
        "Stop hook feedback:\n- {reason}",
        "- Stop hook feedback: {reason}",
        "  Stop hook feedback:\n  {reason}\n",
    ],
)
def test_a_prefixed_feedback_keeps_the_turn_key_so_the_second_stop_passes(tmp_path, wrap):
    first = [_user("what is open?", uuid="u1"), _assistant(_text(DECISION))]
    assert hook.verdict(_payload(tmp_path, first))
    feedback = _user(wrap.format(reason=core.reason()), uuid="u2")
    again = [*first, feedback, _assistant(_text(DECISION))]
    assert hook.verdict(_payload(tmp_path, again)) is None


def test_a_typed_prompt_that_starts_like_the_feedback_is_a_turn(tmp_path):
    for session, text in (("s1", "Stop hook feedback is noisy, what now?"), ("s2", core.reason())):
        entries = [
            _user("what is open?", uuid="u1"),
            _assistant(ASK),
            _user([RESULT]),
            _user(text, uuid="u2"),
            _assistant(_text(DECISION)),
        ]
        assert _blocks(_payload(tmp_path, entries, session_id=session))


def test_trailing_injected_entries_leave_the_last_text_run_as_the_final_message(tmp_path):
    entries = [_user("what is open?", uuid="u1"), _assistant(_text(DECISION)), NOTE]
    assert _blocks(_payload(tmp_path, entries))
    entries = [_user("what is open?", uuid="u1"), _assistant(_text(DECISION)), NOTE, _assistant(_text("fine."))]
    assert hook.verdict(_payload(tmp_path, entries, session_id="s2")) is None


def test_a_message_that_asks_nothing_returns_before_the_transcript_is_read(tmp_path, monkeypatch):
    def boom(_path):
        raise AssertionError("transcript read")

    monkeypatch.setattr(hook, "_transcript_lines", boom)
    payload = {"session_id": "s1", "transcript_path": str(tmp_path / "t.jsonl"), "last_assistant_message": "All done."}
    assert hook.verdict(payload) is None


def test_writing_a_marker_prunes_markers_older_than_a_week(tmp_path):
    root = hook.paths.state_root() / "decision-gate"
    root.mkdir(parents=True, exist_ok=True)
    old, fresh = root / "old-session", root / "fresh-session"
    old.write_text("k")
    fresh.write_text("k")
    stale = time.time() - 8 * 86400
    os.utime(old, (stale, stale))
    entries = [_user("what is open?", uuid="u1"), _assistant(_text(DECISION))]
    assert _blocks(_payload(tmp_path, entries))
    assert not old.exists()
    assert fresh.exists()
    assert (root / "s1").exists()


def _ask_for(question):
    ask = {"questions": [{"question": question}]}
    return {"type": "tool_use", "id": "tu1", "name": "AskUserQuestion", "input": ask}


ASK_97 = _ask_for("Close or restate noah-goodrich/borg-collective#97? It blocks the 0.9.13 board.")


def _asked(final, *, ask=ASK_97):
    return [
        _user("what is open?", origin={"kind": "human"}, uuid="u1"),
        _assistant(ask),
        _user([RESULT]),
        _assistant(_text(final)),
    ]


def test_an_ask_does_not_excuse_a_plain_text_list_of_the_other_decisions(tmp_path):
    assert _blocks(_payload(tmp_path, _asked("Asked #97 above.\n\nNeeds Noah: #98, #99 merge or close")))


def test_an_ask_does_not_excuse_a_bold_list_of_other_decisions(tmp_path):
    final = "Asked #97.\n\n**Needs Noah:**\n- #98, merge or wait\n- #99, close or restate"
    assert _blocks(_payload(tmp_path, _asked(final)))


def test_a_report_of_the_decisions_the_ask_covered_passes(tmp_path):
    final = "Asked #97 above.\n\n## Needs Noah\n- #97, close or restate"
    assert hook.verdict(_payload(tmp_path, _asked(final))) is None


def test_an_ask_whose_text_cannot_be_read_covers_the_turn(tmp_path):
    blank = {"type": "tool_use", "id": "tu1", "name": "AskUserQuestion", "input": {}}
    assert hook.verdict(_payload(tmp_path, _asked(DECISION, ask=blank))) is None


def _peer(uuid):
    return _user("hello from another session", origin={"kind": "peer"}, uuid=uuid)


def test_a_peer_driven_session_that_ends_two_turns_with_lists_blocks_both(tmp_path):
    first = [_user("what is open?", origin={"kind": "human"}, uuid="u1"), _assistant(_text(DECISION))]
    assert _blocks(_payload(tmp_path, first))
    second = [*first, _peer("p1"), _assistant(_text(DECISION))]
    assert _blocks(_payload(tmp_path, second))
    assert hook.verdict(_payload(tmp_path, second)) is None
    third = [*second, _peer("p2"), _assistant(_text(DECISION))]
    assert _blocks(_payload(tmp_path, third))


def test_an_old_ask_does_not_exempt_a_turn_a_peer_message_opened(tmp_path):
    entries = [*_asked("Asked #97 above."), _peer("p1"), _assistant(_text(DECISION))]
    assert _blocks(_payload(tmp_path, entries))


def test_an_injected_entry_after_a_tool_result_stays_in_the_turn(tmp_path):
    entries = [*_asked("working"), _user([RESULT]), _peer("p1"), _assistant(_text(DECISION))]
    assert hook.verdict(_payload(tmp_path, entries)) is None


def test_a_block_in_a_prompt_less_span_does_not_silence_the_next_injected_turn(tmp_path):
    entries = [_peer("p1"), _assistant(_text(DECISION))]
    assert _blocks(_payload(tmp_path, entries))
    assert _blocks(_payload(tmp_path, [*entries, _peer("p2"), _assistant(_text(DECISION))]))


def test_stop_hook_active_from_a_foreign_block_does_not_ungate_a_decision_list(tmp_path):
    entries = [_user("what is open?", uuid="u1"), _assistant(_text(DECISION))]
    payload = _payload(tmp_path, entries, stop_hook_active=True)
    assert _blocks(payload)
    assert hook.verdict(payload) is None


def test_stop_hook_active_with_an_unwritable_marker_never_blocks(tmp_path, monkeypatch):
    plain = tmp_path / "plain-file"
    plain.write_text("x")
    monkeypatch.setattr(hook, "_marker", lambda *_: plain / "marker")
    entries = [_user("what is open?", uuid="u1"), _assistant(_text(DECISION))]
    assert hook.verdict(_payload(tmp_path, entries, stop_hook_active=True)) is None
    assert _blocks(_payload(tmp_path, entries))


@pytest.mark.parametrize(
    "wrap",
    ["{reason}", "Hook said: {reason}", "Stop hook feedback (cortex):\n\n{reason}", "[gate] {reason} (once)"],
)
def test_our_block_is_recognized_by_its_reason_under_any_prefix_even_with_an_origin(tmp_path, wrap):
    first = [_user("what is open?", uuid="u1"), _assistant(_text(DECISION))]
    assert _blocks(_payload(tmp_path, first))
    text = wrap.format(reason=core.reason())
    for origin in ({}, {"origin": {"kind": "hook"}}):
        again = [*first, _user(text, uuid="u2", **origin), _assistant(_text(DECISION))]
        if wrap == "{reason}" and not origin:
            continue  # a prompt that is exactly the reason is typed
        assert hook.verdict(_payload(tmp_path, again)) is None
