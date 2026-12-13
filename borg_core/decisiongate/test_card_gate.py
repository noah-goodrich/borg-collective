"""Tests for the card check: a checkpoint a turn wrote whose `Waits on you` holds a one-line decision with no card.
Maps to the directive 2026-12-07-link-up-enforces-decision-cards.md, AC1 to AC4 and AC6."""

import json
from pathlib import Path

import pytest

from borg_core.decisiongate import core, hook

ONE_LINER = "Which of #12 or #13 should ship first? Decide whether to hold the release."
CARD = "\n".join(
    [
        "- Pick the release order",
        "  - Why open: two PRs touch the same file",
        "  - Options: ship #12 first, or ship #13 first",
        "  - Recommend: #12 first",
    ]
)


def _checkpoint(waits: str, extra: str = "") -> str:
    return f"# Session\n{extra}\n## 4. Blockers\n\nWaits on you:\n{waits}\n\n## 5. Next Session\n\n- keep going\n"


def _user(content):
    return {"type": "user", "message": {"role": "user", "content": content}, "origin": {"kind": "human"}, "uuid": "u1"}


def _assistant(*blocks):
    return {"type": "assistant", "message": {"role": "assistant", "content": list(blocks)}}


def _write(path, name="Write"):
    return {"type": "tool_use", "id": "w1", "name": name, "input": {"file_path": str(path), "content": "x"}}


def _text(text):
    return {"type": "text", "text": text}


def _turn(tmp_path, *, text="Done.", tool="Write", content=None):
    """A repository under tmp_path, a checkpoint in it holding `content`, and a payload whose turn wrote it."""
    repo = tmp_path / "myrepo"
    folder = repo / ".borg" / "checkpoints"
    folder.mkdir(parents=True)
    path = folder / "2026-12-13T10-00.md"
    if content is not None:
        path.write_text(content, encoding="utf-8")
    entries = [_user("link up"), _assistant(_write(path, tool)), _assistant(_text(text))]
    transcript = tmp_path / "t.jsonl"
    transcript.write_text("\n".join(json.dumps(e) for e in entries) + "\n", encoding="utf-8")
    return {"session_id": "s1", "transcript_path": str(transcript)}, path


@pytest.fixture(autouse=True)
def _state(tmp_path, monkeypatch):
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.delenv("BORG_CARD_GATE", raising=False)
    monkeypatch.delenv("BORG_DECISION_GATE", raising=False)
    monkeypatch.delenv("BORG_NO_SESSION_HOOKS", raising=False)


def _ledger(tmp_path):
    path = tmp_path / "state" / "borg" / "card-gate.jsonl"
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]


def test_core_flags_a_one_line_decision_and_skips_a_card():
    """The pure check: a one-liner the detector calls a decision is flagged, a card is not."""
    flagged = core.card_gaps(_checkpoint(f"- {ONE_LINER}\n{CARD}"))
    assert flagged == [ONE_LINER]


def test_core_skips_chore_none_and_auto_checkpoint():
    assert core.card_gaps(_checkpoint("- merge #14")) == []
    assert core.card_gaps(_checkpoint("- none")) == []
    assert core.card_gaps(_checkpoint(f"- {ONE_LINER}", "<!-- borg:auto-checkpoint -->")) == []


def test_ac1_dry_logs_one_row_per_item_and_never_blocks(tmp_path):
    other = "Decide whether to drop the flaky eval."
    payload, path = _turn(tmp_path, content=_checkpoint(f"- {ONE_LINER}\n- {other}"))
    assert hook.verdict(payload) is None
    rows = _ledger(tmp_path)
    assert [r["title"] for r in rows] == [ONE_LINER, other]
    assert {r["repository"] for r in rows} == {"myrepo"}
    assert {r["checkpoint"] for r in rows} == {str(path)}


def test_ac1_dry_is_the_default_and_dry_value_is_explicit(tmp_path, monkeypatch):
    payload, _ = _turn(tmp_path, content=_checkpoint(f"- {ONE_LINER}"))
    monkeypatch.setenv("BORG_CARD_GATE", "dry")
    assert hook.verdict(payload) is None
    assert len(_ledger(tmp_path)) == 1


@pytest.mark.parametrize("tool", ["Write", "Edit", "MultiEdit"])
def test_ac1_write_edit_and_multiedit_all_count(tmp_path, tool):
    payload, _ = _turn(tmp_path, tool=tool, content=_checkpoint(f"- {ONE_LINER}"))
    assert hook.verdict(payload) is None
    assert len(_ledger(tmp_path)) == 1


@pytest.mark.parametrize("mode", ["dry", "block"])
@pytest.mark.parametrize("waits", [CARD, "- merge #14", "- none"])
def test_ac2_card_chore_none_produce_no_row_and_no_block(tmp_path, monkeypatch, mode, waits):
    monkeypatch.setenv("BORG_CARD_GATE", mode)
    payload, _ = _turn(tmp_path, content=_checkpoint(waits))
    assert hook.verdict(payload) is None
    assert _ledger(tmp_path) == []


@pytest.mark.parametrize("mode", ["dry", "block"])
def test_ac2_auto_checkpoint_produces_no_row_and_no_block(tmp_path, monkeypatch, mode):
    monkeypatch.setenv("BORG_CARD_GATE", mode)
    content = _checkpoint(f"- {ONE_LINER}", "<!-- borg:auto-checkpoint -->")
    payload, _ = _turn(tmp_path, content=content)
    assert hook.verdict(payload) is None
    assert _ledger(tmp_path) == []


@pytest.mark.parametrize("mode", ["dry", "block"])
def test_ac2_a_checkpoint_the_turn_did_not_write_is_not_judged(tmp_path, monkeypatch, mode):
    monkeypatch.setenv("BORG_CARD_GATE", mode)
    payload, path = _turn(tmp_path, content=_checkpoint(f"- {ONE_LINER}"))
    other = path.with_name("other.md")
    other.write_text(_checkpoint(f"- {ONE_LINER}"), encoding="utf-8")
    entries = [_user("go"), _assistant(_write(tmp_path / "notes.md")), _assistant(_text("Done."))]
    Path(payload["transcript_path"]).write_text("\n".join(json.dumps(e) for e in entries) + "\n", encoding="utf-8")
    assert hook.verdict(payload) is None
    assert _ledger(tmp_path) == []


def test_ac2_a_write_in_an_earlier_turn_is_not_judged(tmp_path, monkeypatch):
    monkeypatch.setenv("BORG_CARD_GATE", "block")
    payload, path = _turn(tmp_path, content=_checkpoint(f"- {ONE_LINER}"))
    entries = [
        _user("link up"),
        _assistant(_write(path)),
        _assistant(_text("Done.")),
        _user("thanks, anything else?"),
        _assistant(_text("No.")),
    ]
    Path(payload["transcript_path"]).write_text("\n".join(json.dumps(e) for e in entries) + "\n", encoding="utf-8")
    assert hook.verdict(payload) is None


def test_ac3_block_names_every_flagged_title_once_and_the_retry_passes(tmp_path, monkeypatch):
    monkeypatch.setenv("BORG_CARD_GATE", "block")
    other = "Decide whether to drop the flaky eval."
    payload, _ = _turn(tmp_path, content=_checkpoint(f"- {ONE_LINER}\n- {other}"))
    first = hook.verdict(payload)
    assert first and first["decision"] == "block"
    assert ONE_LINER in first["reason"] and other in first["reason"]
    assert "references/decision-card.md" in first["reason"]
    assert hook.verdict(payload) is None
    assert _ledger(tmp_path) == []


def test_ac4_one_block_per_turn_across_both_checks(tmp_path, monkeypatch):
    monkeypatch.setenv("BORG_CARD_GATE", "block")
    final = "Done.\n\n## Needs Noah\n- #97, close or restate scope\n"
    payload, _ = _turn(tmp_path, text=final, content=_checkpoint(f"- {ONE_LINER}"))
    first = hook.verdict(payload)
    assert first and first["decision"] == "block"
    assert core.reason() in first["reason"] and ONE_LINER in first["reason"]
    assert hook.verdict(payload) is None


def test_ac4_a_final_message_block_spends_the_turn_so_the_card_check_stays_quiet(tmp_path, monkeypatch):
    monkeypatch.setenv("BORG_CARD_GATE", "block")
    payload, path = _turn(tmp_path, text="Done.", content=_checkpoint(f"- {ONE_LINER}"))
    marker = hook._marker(payload, payload["transcript_path"])  # pylint: disable=protected-access
    marker.parent.mkdir(parents=True)
    marker.write_text(hook._read_turn(payload["transcript_path"]).key)  # pylint: disable=protected-access
    assert hook.verdict(payload) is None
    assert path.exists()


def test_ac4_our_own_card_block_fed_back_is_not_a_prompt():
    reason = core.card_reason(["Pick the order"])
    assert hook._is_feedback(f"Stop hook feedback: {reason}")  # pylint: disable=protected-access


@pytest.mark.parametrize("failure", ["unreadable", "no_state"])
def test_ac6_internal_errors_let_the_turn_end(tmp_path, monkeypatch, failure):
    monkeypatch.setenv("BORG_CARD_GATE", "block")
    payload, path = _turn(tmp_path, content=_checkpoint(f"- {ONE_LINER}"))
    if failure == "unreadable":
        path.unlink()
    else:
        monkeypatch.setattr(core, "card_gaps", lambda text: (_ for _ in ()).throw(RuntimeError("boom")))
    assert hook.verdict(payload) is None


def test_ac6_a_ledger_that_cannot_be_written_lets_dry_pass(tmp_path, monkeypatch):
    payload, _ = _turn(tmp_path, content=_checkpoint(f"- {ONE_LINER}"))
    (tmp_path / "state").mkdir()
    (tmp_path / "state" / "borg").write_text("a file where the state root should be")
    assert hook.verdict(payload) is None


def test_ac6_card_gate_zero_turns_the_check_off(tmp_path, monkeypatch):
    monkeypatch.setenv("BORG_CARD_GATE", "0")
    payload, _ = _turn(tmp_path, content=_checkpoint(f"- {ONE_LINER}"))
    assert hook.verdict(payload) is None
    assert _ledger(tmp_path) == []


def test_ac6_card_gate_zero_keeps_the_final_message_check(tmp_path, monkeypatch):
    monkeypatch.setenv("BORG_CARD_GATE", "0")
    final = "Done.\n\n## Needs Noah\n- #97, close or restate scope\n"
    payload, _ = _turn(tmp_path, text=final, content=_checkpoint(f"- {ONE_LINER}"))
    result = hook.verdict(payload)
    assert result and result["reason"] == core.reason()


@pytest.mark.parametrize("mode", ["dry", "block"])
def test_ac6_decision_gate_zero_turns_off_both_checks(tmp_path, monkeypatch, capsys, mode):
    monkeypatch.setenv("BORG_CARD_GATE", mode)
    monkeypatch.setenv("BORG_DECISION_GATE", "0")
    payload, _ = _turn(tmp_path, content=_checkpoint(f"- {ONE_LINER}"))
    monkeypatch.setattr("builtins.open", lambda *a, **k: (_ for _ in ()).throw(AssertionError("read stdin")))
    hook.main()
    assert capsys.readouterr().out == ""
    assert _ledger(tmp_path) == []
