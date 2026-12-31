"""Tier 1 tests for the recall retro loop (AC 12): the Stop-hook trigger, the dedupe by signature, the cap of 2 per
session, the misses with no retro that `borg link` shows, and `retro done`."""

from __future__ import annotations

import json
import subprocess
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
    # Each logged row is an hour after the last, so unrelated misses are never one search episode; the episode tests
    # pin `usage.now_iso` themselves.
    clock = iter(range(1000))

    def stamp() -> str:
        return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 3 * 86400 + next(clock) * 3600))

    monkeypatch.setattr(usage, "now_iso", stamp)
    # The freshness check reads the checkout the code runs from; point it at a directory that is no git repository so
    # the tests do not depend on how far behind the developer's clone is.
    monkeypatch.setattr(retro, "REPOSITORY", str(tmp_path / "not-a-checkout"))


def _rows(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]


def _miss(terms: str, session: str = "s1", **kw: Any) -> dict[str, Any]:
    return usage.log_zero_hit(terms, session_id=session, cwd="/work", transcript_path="/t/s1.jsonl", **kw)


def test_the_brief_names_every_root_cause_the_directive_lists_and_the_golden_fields() -> None:
    text = retro.brief(_miss("alpha"))
    for cause in retro.ROOT_CAUSES:
        assert cause in text
    for field in ("`id`", "`q`", "`expect`", "`key`", "`miss`", "`repo`", "`retro`"):
        assert field in text
    assert "borg recall retro done" in text


def test_a_miss_from_another_session_or_another_origin_is_not_noted() -> None:
    _miss("alpha", session="other")
    _miss("beta", origin="eval")
    _miss("gamma", origin="subagent")
    assert retro.verdict({"session_id": "s1"}) is None


def test_the_same_signature_is_deduped_within_and_across_sessions() -> None:
    _miss("alpha beta")
    _miss("beta  ALPHA")
    _miss("alpha beta", session="s2")
    assert len(retro.pending()) == 1
    assert retro.verdict({"session_id": "s2"}) is None


def test_stop_hook_active_is_never_noted() -> None:
    _miss("alpha")
    assert retro.verdict({"session_id": "s1", "stop_hook_active": True}) is None


def test_a_payload_without_a_session_id_notes_nothing() -> None:
    _miss("alpha", session="unknown")
    assert retro.verdict({}) is None
    assert retro.verdict({"session_id": "unknown"}) is None


def test_an_unwritable_ledger_means_no_note(monkeypatch: pytest.MonkeyPatch) -> None:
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


def test_the_hook_notes_a_stale_retro_once_and_then_stays_quiet() -> None:
    row = _miss("alpha")
    _ledger(row["signature"], "started", retro.STALE_AFTER_HOURS + 1)
    result = retro.verdict({"session_id": "s1"})
    assert result is not None and "1 past-session recall miss" in result["systemMessage"]
    assert retro.verdict({"session_id": "s1"}) is None


def _deny(target: str, session: str = "s1") -> dict[str, Any]:
    return usage.log_miss("deny", subject=target, session_id=session, cwd="/work", transcript_path="/t/s1.jsonl")


TOOL_RESULTS = "~/.claude/projects/-x/abc/tool-results/%s.txt"


def test_deny_misses_of_one_class_are_one_pending_item_not_one_per_command() -> None:
    _deny(f"sed -n '1,9p' {TOOL_RESULTS % 'b1'}")
    _deny(f"grep -o x {TOOL_RESULTS % 'b2'} | sort -u")
    assert len(retro.mine("s1")) == 1


def test_a_new_miss_of_a_class_with_a_retro_in_flight_is_recorded_but_starts_nothing() -> None:
    _deny(f"cat {TOOL_RESULTS % 'b1'}")
    _ledger(retro.pending()[0]["signature"], "started", 1)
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
    assert [r["session_id"] for r in retro.mine("s1")] == ["s1"]
    assert retro.verdict({"session_id": "s1"}) is not None


def test_a_plain_transcript_read_has_no_class() -> None:
    assert retro.miss_class({"kind": "deny", "target": "cat ~/.claude/projects/-x/s.jsonl"}) is None


def _reworded(terms: str, session: str = "s1") -> dict[str, Any]:
    return usage.log_reworded(terms, session_id=session, cwd="/work", transcript_path="/t/s1.jsonl")


def test_two_reworded_misses_of_one_search_episode_collapse_to_one_pending_item(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    stamps = iter(["2026-12-15T10:00:00Z", "2026-12-15T10:00:06Z"])
    monkeypatch.setattr(usage, "now_iso", lambda: next(stamps))
    _reworded("user group")
    _reworded("meetups")
    assert len(retro.pending()) == 1


def test_a_zero_hit_and_the_reworded_that_follows_it_are_one_pending_item(monkeypatch: pytest.MonkeyPatch) -> None:
    stamps = iter(["2026-12-15T10:00:00Z", "2026-12-15T10:00:30Z"])
    monkeypatch.setattr(usage, "now_iso", lambda: next(stamps))
    _miss("zzzfirst")
    _reworded("alpha")
    assert [r["kind"] for r in retro.pending()] == ["zero_hit"]


def test_query_misses_far_apart_or_in_different_sessions_stay_separate(monkeypatch: pytest.MonkeyPatch) -> None:
    stamps = iter(["2026-12-15T10:00:00Z", "2026-12-15T10:00:05Z", "2026-12-15T10:30:00Z"])
    monkeypatch.setattr(usage, "now_iso", lambda: next(stamps))
    _reworded("user group")
    _reworded("meetups", session="s2")
    _reworded("much later")
    assert len(retro.pending()) == 3


def test_the_stop_hook_never_blocks_or_demands_a_spawn() -> None:
    _miss("alpha")
    result = retro.verdict({"session_id": "s1"})
    assert result is not None and "decision" not in result
    text = result["systemMessage"]
    assert "1 past-session recall miss" in text and "borg recall retro pending" in text
    for demand in ("spawn", "verbatim", "Before you stop", "Do not do the retro"):
        assert demand not in text
    assert "borg-nanoprobe" not in text


def test_the_note_is_shown_once_per_miss_and_pending_keeps_the_miss() -> None:
    _miss("alpha")
    assert retro.verdict({"session_id": "s1"}) is not None
    assert retro.verdict({"session_id": "s1"}) is None
    assert retro.summary()["count"] == 1


def test_a_note_for_another_session_or_with_stop_hook_active_is_not_shown() -> None:
    _miss("alpha", session="other")
    assert retro.verdict({"session_id": "s1"}) is None
    _miss("beta")
    assert retro.verdict({"session_id": "s1", "stop_hook_active": True}) is None


def test_pending_briefs_prints_each_brief_on_demand(capsys: pytest.CaptureFixture[str]) -> None:
    sig = _miss("alpha beta")["signature"]
    assert retro.main(["pending"]) == 0
    assert "=== Retro brief" not in capsys.readouterr().out
    assert retro.main(["pending", "--briefs"]) == 0
    out = capsys.readouterr().out
    assert "=== Retro brief 1 of 1 ===" in out and sig in out and "borg recall retro done" in out


def test_a_long_chain_of_query_misses_each_close_to_the_last_stays_one_pending_item(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Episodes chain: each miss within EPISODE_SECONDS of the one before it joins, however long the run gets."""
    stamps = iter(f"2026-12-15T10:{m:02d}:{s:02d}Z" for m, s in ((0, 0), (1, 40), (3, 20), (5, 0), (6, 40)))
    monkeypatch.setattr(usage, "now_iso", lambda: next(stamps))
    for words in ("one", "two", "three", "four", "five"):
        _miss(f"zzz{words}")
    assert len(retro.pending()) == 1


class _Git:
    """A stand-in for subprocess.run that records each call and answers like `git rev-list --count`."""

    def __init__(self, stdout: str = "6\n", returncode: int = 0, error: Exception | None = None) -> None:
        self.calls: list[list[str]] = []
        self.stdout, self.returncode, self.error = stdout, returncode, error

    def __call__(self, cmd: list[str], **_kw: Any) -> subprocess.CompletedProcess[str]:
        self.calls.append(list(cmd))
        if self.error:
            raise self.error
        return subprocess.CompletedProcess(cmd, self.returncode, self.stdout, "")


def test_a_checkout_behind_origin_main_leads_the_note_with_the_behind_line_and_never_touches_the_network(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    git = _Git("6\n")
    monkeypatch.setattr(retro.subprocess, "run", git)
    _miss("alpha")
    result = retro.verdict({"session_id": "s1"})
    assert result is not None
    first, _, rest = result["systemMessage"].partition("\n")
    assert first == "6 commits behind origin/main, pull before reviewing misses."
    assert "1 past-session recall miss pending review" in rest
    assert git.calls and all("rev-list" in cmd for cmd in git.calls)
    assert not any(word in cmd for cmd in git.calls for word in ("fetch", "pull", "ls-remote", "remote"))


def test_one_commit_behind_is_singular(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(retro.subprocess, "run", _Git("1\n"))
    assert retro.freshness_line() == "1 commit behind origin/main, pull before reviewing misses."


@pytest.mark.parametrize(
    "git",
    [
        _Git(error=OSError("no git")),
        _Git(error=subprocess.TimeoutExpired("git", 2)),
        _Git(stdout="", returncode=128),
        _Git(stdout="not a number\n"),
        _Git(stdout="0\n"),
    ],
    ids=["no-git", "timeout", "not-a-repo", "garbage", "up-to-date"],
)
def test_a_git_error_or_an_up_to_date_checkout_adds_no_line(monkeypatch: pytest.MonkeyPatch, git: _Git) -> None:
    monkeypatch.setattr(retro.subprocess, "run", git)
    _miss("alpha")
    result = retro.verdict({"session_id": "s1"})
    assert result is not None and result["systemMessage"] == retro.note(1)


def test_the_behind_line_is_not_checked_when_there_is_nothing_to_surface(monkeypatch: pytest.MonkeyPatch) -> None:
    git = _Git("6\n")
    monkeypatch.setattr(retro.subprocess, "run", git)
    assert retro.verdict({"session_id": "s1"}) is None
    assert git.calls == []


def test_pending_prints_the_behind_line_first_and_only_when_it_lists_misses(
    monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setattr(retro.subprocess, "run", _Git("3\n"))
    assert retro.main(["pending"]) == 0
    assert capsys.readouterr().out == ""
    sig = _miss("alpha")["signature"]
    assert retro.main(["pending"]) == 0
    lines = capsys.readouterr().out.splitlines()
    assert lines[0] == "3 commits behind origin/main, pull before reviewing misses."
    assert lines[1].startswith(sig)


def test_the_brief_tells_the_worker_to_fetch_branch_from_fresh_origin_main_and_reproduce_before_fixing() -> None:
    text = retro.brief(_miss("alpha"))
    assert " fetch -q origin" in text and "worktree from `origin/main`" in text
    assert "never from local HEAD" in text
    assert "PYTHONPATH=. python3 -m borg_core.recall.cli" in text
    assert text.index("Reproduce") < text.index("Fix it")


def test_the_brief_says_no_repro_on_origin_main_means_a_note_and_no_pr() -> None:
    text = retro.brief(_miss("alpha"))
    assert "does not reproduce on origin/main" in text
    assert "--note" in text and "already fixed on main" in text and "not archived" in text
    assert "open no PR" in text


def test_the_brief_keeps_session_ids_paths_and_private_names_out_of_the_pr() -> None:
    text = retro.brief(_miss("alpha"))
    assert "session IDs, local paths and private names" in text
