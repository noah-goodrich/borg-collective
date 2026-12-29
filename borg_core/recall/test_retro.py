"""Tier 1 tests for the recall retro loop (AC 12): the Stop-hook trigger, the dedupe by signature, the cap of 2 per
session, the misses with no retro that `borg link` shows, and `retro done`."""

from __future__ import annotations

import json
import time
from pathlib import Path
from typing import Any

import pytest

from borg_core.recall import retro, usage


@pytest.fixture(autouse=True)
def _env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    for name in (usage.ENV_ORIGIN, usage.ENV_AGENT, "CLAUDE_CODE_ENTRYPOINT", "BORG_RECALL_RETRO"):
        monkeypatch.delenv(name, raising=False)


def _rows(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]


def _miss(terms: str, session: str = "s1", **kw: Any) -> dict[str, Any]:
    return usage.log_zero_hit(terms, session_id=session, cwd="/work", transcript_path="/t/s1.jsonl", **kw)


def test_an_unreviewed_miss_from_this_session_blocks_with_a_nanoprobe_brief() -> None:
    row = _miss("alpha beta")
    result = retro.verdict({"session_id": "s1"})
    assert result is not None and result["decision"] == "block"
    text = result["reason"]
    assert "borg-collective:borg-nanoprobe" in text and "run_in_background true" in text
    assert "NO model and NO effort" in text
    assert row["signature"] in text and "alpha beta" in text
    assert "Shell rules" in text and "run-in /path" in text
    assert "optional" not in text and "if time" not in text and "as needed" not in text


def test_the_brief_names_every_root_cause_the_directive_lists_and_the_golden_fields() -> None:
    text = retro.brief(_miss("alpha"))
    for cause in retro.ROOT_CAUSES:
        assert cause in text
    for field in ("`id`", "`q`", "`expect`", "`key`", "`miss`", "`repo`", "`retro`"):
        assert field in text
    assert "borg recall retro done" in text


def test_the_block_is_written_to_the_ledger_first_so_a_second_stop_passes() -> None:
    _miss("alpha")
    assert retro.verdict({"session_id": "s1"}) is not None
    assert retro.verdict({"session_id": "s1"}) is None
    assert [r["state"] for r in _rows(retro.retros_path())] == ["started"]


def test_a_miss_from_another_session_or_another_origin_does_not_block() -> None:
    _miss("alpha", session="other")
    _miss("beta", origin="eval")
    _miss("gamma", origin="subagent")
    assert retro.verdict({"session_id": "s1"}) is None


def test_the_same_signature_is_deduped_within_and_across_sessions() -> None:
    _miss("alpha beta")
    _miss("beta  ALPHA")
    result = retro.verdict({"session_id": "s1"})
    assert result is not None and result["reason"].count("=== Retro brief") == 1
    _miss("alpha beta", session="s2")
    assert retro.verdict({"session_id": "s2"}) is None


def test_at_most_two_retros_start_per_session() -> None:
    for terms in ("one", "two", "three", "four"):
        _miss(terms)
    first = retro.verdict({"session_id": "s1"})
    assert first is not None and first["reason"].count("=== Retro brief") == 2
    _miss("five")
    assert retro.verdict({"session_id": "s1"}) is None
    assert len(_rows(retro.retros_path())) == 2
    assert retro.summary()["count"] == 3  # three, four and five wait for the Queen


def test_the_cap_counts_a_retro_started_in_an_earlier_stop() -> None:
    _miss("one")
    assert retro.verdict({"session_id": "s1"}) is not None
    _miss("two")
    _miss("three")
    second = retro.verdict({"session_id": "s1"})
    assert second is not None and second["reason"].count("=== Retro brief") == 1


def test_stop_hook_active_never_blocks_again() -> None:
    _miss("alpha")
    assert retro.verdict({"session_id": "s1", "stop_hook_active": True}) is None


def test_a_payload_without_a_session_id_blocks_nothing() -> None:
    _miss("alpha", session="unknown")
    assert retro.verdict({}) is None
    assert retro.verdict({"session_id": "unknown"}) is None


def test_an_unwritable_ledger_means_no_block(monkeypatch: pytest.MonkeyPatch) -> None:
    _miss("alpha")
    monkeypatch.setattr(retro, "_append", lambda *_a, **_k: False)
    assert retro.verdict({"session_id": "s1"}) is None


def test_a_torn_misses_line_is_skipped() -> None:
    _miss("alpha")
    with open(usage.misses_path(), "a", encoding="utf-8") as fh:
        fh.write('{"torn":\n')
    assert retro.summary()["count"] == 1


def test_summary_counts_misses_with_no_retro_newest_first() -> None:
    assert retro.summary() == {"count": 0, "newest": []}
    for terms in ("one", "two", "three", "four"):
        _miss(terms)
    summary = retro.summary()
    assert summary["count"] == 4 and summary["newest"][0] == "zero_hit: four"
    assert len(summary["newest"]) == retro.SHOWN_MAX


def test_done_appends_a_golden_row_and_clears_the_miss(
    capsys: pytest.CaptureFixture[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    sig = _miss("alpha beta")["signature"]
    monkeypatch.setattr(usage, "now_iso", lambda: "2026-12-15T10:00:00Z")
    code = retro.main(
        ["done", sig, "--pr", "https://x/pr/9", "--q", "alpha beta", "--expect", "p1", "--expect", "p2", "--repo", "r"]
    )
    assert code == 0 and "recorded" in capsys.readouterr().out
    (golden,) = _rows(retro.golden_path())
    assert golden == {
        "id": f"retro-{sig}",
        "q": "alpha beta",
        "expect": ["p1", "p2"],
        "key": "",
        "miss": "zero_hit",
        "repo": "r",
        "retro": "2026-12-15 https://x/pr/9",
    }
    assert retro.summary()["count"] == 0


def test_done_for_an_unknown_signature_fails() -> None:
    assert retro.main(["done", "nope", "--pr", "x"]) == 1
    assert not retro.golden_path().exists()


def test_done_with_neither_a_golden_row_nor_a_note_is_refused_and_the_miss_stays_pending() -> None:
    sig = _miss("alpha")["signature"]
    assert retro.main(["done", sig, "--pr", "https://x/pr/9"]) == 1
    assert retro.main(["done", sig, "--q", "alpha"]) == 1
    assert retro.summary()["count"] == 1


def test_done_with_a_note_closes_a_miss_that_did_not_reproduce() -> None:
    sig = _miss("alpha")["signature"]
    assert retro.main(["done", sig, "--note", "not reproducible: archived later"]) == 0
    assert not retro.golden_path().exists()
    assert retro.summary()["count"] == 0


def _ledger(sig: str, state: str, hours_ago: float, session: str = "s1") -> None:
    ts = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - hours_ago * 3600))
    retro._append(retro.retros_path(), {"ts": ts, "session_id": session, "signature": sig, "state": state})


def test_a_stale_started_row_with_no_done_row_is_pending_again() -> None:
    row = _miss("alpha")
    _ledger(row["signature"], "started", retro.STALE_AFTER_HOURS + 1)
    assert [r["signature"] for r in retro.pending()] == [row["signature"]]
    assert retro.summary()["count"] == 1


def test_a_fresh_started_row_stays_handled() -> None:
    row = _miss("alpha")
    _ledger(row["signature"], "started", retro.STALE_AFTER_HOURS - 1)
    assert retro.pending() == []
    assert retro.verdict({"session_id": "s1"}) is None


def test_a_stale_started_row_with_a_done_row_is_not_pending() -> None:
    row = _miss("alpha")
    _ledger(row["signature"], "started", retro.STALE_AFTER_HOURS + 5)
    _ledger(row["signature"], "done", 1)
    assert retro.pending() == []


def test_the_hook_restarts_a_stale_retro_once_and_then_stays_quiet() -> None:
    row = _miss("alpha")
    _ledger(row["signature"], "started", retro.STALE_AFTER_HOURS + 1)
    result = retro.verdict({"session_id": "s1"})
    assert result is not None and row["signature"] in result["reason"]
    assert retro.verdict({"session_id": "s1"}) is None


def _deny(target: str, session: str = "s1") -> dict[str, Any]:
    return usage.log_miss("deny", subject=target, session_id=session, cwd="/work", transcript_path="/t/s1.jsonl")


TOOL_RESULTS = "~/.claude/projects/-x/abc/tool-results/%s.txt"


def test_deny_misses_of_one_class_start_one_worker_not_one_per_command() -> None:
    _deny(f"sed -n '1,9p' {TOOL_RESULTS % 'b1'}")
    _deny(f"grep -o x {TOOL_RESULTS % 'b2'} | sort -u")
    result = retro.verdict({"session_id": "s1"})
    assert result is not None and result["reason"].count("=== Retro brief") == 1
    assert len(retro.pending()) == 0


def test_a_new_miss_of_a_class_with_a_retro_in_flight_is_recorded_but_starts_nothing() -> None:
    _deny(f"cat {TOOL_RESULTS % 'b1'}")
    assert retro.verdict({"session_id": "s1"}) is not None
    later = _deny(f"tail {TOOL_RESULTS % 'b9'}", session="s2")
    assert later["signature"] in {r["signature"] for r in _rows(usage.misses_path())}
    assert retro.verdict({"session_id": "s2"}) is None
    assert retro.summary()["count"] == 0


def test_a_class_with_an_open_pr_stays_covered_until_the_window_passes() -> None:
    first = _deny(f"cat {TOOL_RESULTS % 'b1'}")
    ledger = {"ts": usage.now_iso(), "session_id": "s1", "signature": first["signature"], "state": "done", "pr": "u/1"}
    retro._append(retro.retros_path(), ledger)
    _deny(f"cat {TOOL_RESULTS % 'b2'}", session="s2")
    assert retro.verdict({"session_id": "s2"}) is None
    stamped = retro._epoch(ledger["ts"])
    assert stamped is not None
    old = stamped - (retro.OPEN_PR_DAYS + 1) * 86400
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(old))
    retro.retros_path().write_text(json.dumps({**ledger, "ts": stamp}) + "\n", encoding="utf-8")
    assert retro.verdict({"session_id": "s2"}) is not None


def test_different_classes_and_unclassed_denies_each_get_a_retro() -> None:
    _deny(f"cat {TOOL_RESULTS % 'b1'}")
    _deny("cat ~/.claude/projects/-x/abc/workflows/scripts/wf.js")
    _deny("find ~/.claude/projects -name 'agent-1*'")
    _deny("find ~/.claude/projects -name 'agent-2*'")
    pending = retro.pending()
    assert len(pending) == 4


def test_miss_class_names_the_path_shape() -> None:
    assert retro.miss_class({"kind": "deny", "target": f"cat {TOOL_RESULTS % 'b1'}"}) == "deny:tool-results.txt"
    assert retro.miss_class({"kind": "deny", "target": "cat ~/.claude/projects/-x/a/tool-results/../s.jsonl"}) == (
        "deny:tool-results+climb"
    )
    assert retro.miss_class({"kind": "deny", "target": "find ~/.claude/projects -name x"}) is None
    assert retro.miss_class({"kind": "zero_hit", "terms": "tool-results"}) is None


def test_miss_class_sees_a_trailing_climb_out_and_a_config_dir_path() -> None:
    assert retro.miss_class({"kind": "deny", "target": "find ~/.claude/projects/-x/a/tool-results/.. -name x"}) == (
        "deny:tool-results+climb"
    )
    assert retro.miss_class({"kind": "deny", "target": "cat $CLAUDE_CONFIG_DIR/projects/-x/a/tool-results/b.txt"}) == (
        "deny:tool-results.txt"
    )


def test_an_older_same_class_miss_from_another_session_does_not_hide_this_sessions_miss() -> None:
    _deny(f"cat {TOOL_RESULTS % 'b1'}", session="other")
    _deny(f"cat {TOOL_RESULTS % 'b2'}", session="s1")
    result = retro.verdict({"session_id": "s1"})
    assert result is not None and result["reason"].count("=== Retro brief") == 1


def test_a_plain_transcript_read_has_no_class() -> None:
    assert retro.miss_class({"kind": "deny", "target": "cat ~/.claude/projects/-x/s.jsonl"}) is None
