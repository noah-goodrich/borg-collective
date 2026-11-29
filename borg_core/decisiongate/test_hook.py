"""Tests for the turn boundary and the once-per-turn rule of `hook.verdict`. Entries are synthetic: only the fields
that tell an injected or typed entry apart are reproduced."""

import json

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
