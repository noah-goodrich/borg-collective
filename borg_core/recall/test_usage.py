"""Tier 1 tests for the recall usage logs (AC 11): event writer, misses writer, stats, purge --all."""

from __future__ import annotations

import calendar
import json
import time
from pathlib import Path
from typing import Any

import pytest

from borg_core.recall import purge, usage

NOW = calendar.timegm((2026, 12, 10, 12, 0, 0))


def _ts(offset: float) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW + offset))


@pytest.fixture(autouse=True)
def _env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    for name in (
        usage.ENV_ORIGIN,
        usage.ENV_AGENT,
        "CLAUDE_CODE_ENTRYPOINT",
        "CLAUDECODE",
        "CLAUDE_SESSION_ID",
        "CLAUDE_CODE_SESSION_ID",
        "BORG_SESSION_ID",
    ):
        monkeypatch.delenv(name, raising=False)


def _lines(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]


@pytest.mark.parametrize("ev", usage.EVENTS)
def test_every_event_type_is_written_with_origin_and_session_id(ev: str) -> None:
    row = usage.log_event(ev, session_id="s1")
    (written,) = _lines(usage.usage_path())
    assert written == row
    assert (written["ev"], written["session_id"], written["origin"]) == (ev, "s1", "organic")
    assert written["ts"].endswith("Z")


def test_unknown_event_is_refused_and_the_query_text_is_truncated() -> None:
    with pytest.raises(ValueError, match="unknown usage event"):
        usage.log_event("nope")
    row = usage.log_event("query", session_id="s", q="x" * 500)
    assert len(row["q"]) == 200


def test_origin_rules(monkeypatch: pytest.MonkeyPatch) -> None:
    assert usage.detect_origin({}) == "organic"
    assert usage.detect_origin({}, agent_type="borg-collective:borg-nanoprobe") == "subagent"
    assert usage.detect_origin({"CLAUDE_CODE_ENTRYPOINT": "sdk-cli"}) == "eval"
    assert usage.detect_origin({usage.ENV_ORIGIN: "cron", "CLAUDE_CODE_ENTRYPOINT": "sdk-cli"}) == "cron"
    assert usage.detect_origin({usage.ENV_ORIGIN: "bogus"}) == "organic"
    monkeypatch.setenv(usage.ENV_ORIGIN, "eval")
    assert usage.log_event("show", session_id="s")["origin"] == "eval"
    assert usage.log_event("show", session_id="s", agent_type="x")["origin"] == "eval"


def test_session_id_falls_back_to_the_environment(monkeypatch: pytest.MonkeyPatch) -> None:
    assert usage.log_event("show")["session_id"] == "unknown"
    monkeypatch.setenv("CLAUDE_SESSION_ID", "from-env")
    assert usage.log_event("show")["session_id"] == "from-env"


def test_claude_code_session_id_wins_over_the_fallbacks(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("CLAUDE_SESSION_ID", "old")
    monkeypatch.setenv("BORG_SESSION_ID", "borg")
    monkeypatch.setenv("CLAUDE_CODE_SESSION_ID", "real")
    assert usage.resolve_session() == "real"
    assert usage.resolve_session("given") == "given"


def test_agent_detection() -> None:
    assert usage.detect_agent({}) == "shell"
    assert usage.detect_agent({"CLAUDECODE": "1"}) == "claude"
    assert usage.detect_agent({}, "/t/a.jsonl") == "claude"
    assert usage.detect_agent({}, "/t/a.json") == "cortex"
    assert usage.detect_agent({usage.ENV_AGENT: "cortex"}, "/t/a.jsonl") == "cortex"


def test_a_missing_state_dir_is_created_and_an_unwritable_one_is_swallowed(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    usage.log_event("show", session_id="s")
    assert usage.usage_path().exists()
    blocker = tmp_path / "blocker"
    blocker.write_text("x", encoding="utf-8")
    monkeypatch.setenv("XDG_STATE_HOME", str(blocker))
    assert usage.log_event("show", session_id="s")["ev"] == "show"


def test_misses_rows_carry_every_field_for_each_kind() -> None:
    usage.log_zero_hit("Cairn  retire", session_id="s1", transcript_path="/t/s1.jsonl", cwd="/w")
    usage.log_reworded("cairn retirement", session_id="s1", transcript_path="/t/s1.jsonl", cwd="/w")
    usage.log_deny(tool="Bash", target="grep x a.jsonl", session_id="s1", transcript_path="/t/s1.jsonl", cwd="/w")
    usage.log_deny(
        tool="Bash", target="grep x a.jsonl", session_id="s1", transcript_path="/t/s1.jsonl", cwd="/w", override=True
    )
    rows = _lines(usage.misses_path())
    assert [r["kind"] for r in rows] == ["zero_hit", "reworded", "deny", "override"]
    for row in rows:
        assert {"ts", "kind", "session_id", "transcript_path", "cwd", "origin", "signature"} <= set(row)
        assert row["session_id"] == "s1" and row["cwd"] == "/w" and row["origin"] == "organic"
    assert rows[0]["terms"] == "Cairn  retire"
    assert rows[2]["target"] == "grep x a.jsonl"


def test_signature_is_stable_across_case_order_and_whitespace_and_differs_by_kind() -> None:
    a = usage.log_zero_hit("Cairn retire", session_id="s")
    b = usage.log_zero_hit("  retire   cairn ", session_id="other")
    c = usage.log_reworded("cairn retire", session_id="s")
    d = usage.log_zero_hit("cairn keep", session_id="s")
    assert a["signature"] == b["signature"]
    assert len({a["signature"], c["signature"], d["signature"]}) == 3


def test_misses_writer_rejects_an_unknown_kind() -> None:
    with pytest.raises(ValueError, match="unknown miss kind"):
        usage.log_miss("zzz", subject="x")


def test_deny_event_never_holds_the_command_but_the_miss_row_does() -> None:
    usage.log_deny(tool="Read", target="/x/SECRET.jsonl", session_id="s")
    assert "SECRET" not in usage.usage_path().read_text(encoding="utf-8")
    assert "SECRET" in usage.misses_path().read_text(encoding="utf-8")


def _ev(ev: str, offset: float, session: str = "a", **fields: Any) -> dict[str, Any]:
    return {"ev": ev, "ts": _ts(offset), "session_id": session, "origin": "organic", "agent": "claude", **fields}


def test_stats_metrics_from_a_hand_built_log() -> None:
    events = [
        # session a: query with a hit opened at rank 2, then a reformulation, then a zero-hit, then a deny
        _ev(
            "query",
            -1000,
            hits=["p1", "p2"],
            matches=2,
            ms={"total": 100},
            deadline=False,
            window=False,
            index={"stale_files": 3},
        ),
        _ev("show", -990, pointer="p2", rank=2),
        _ev("query", -900, hits=["p3"], matches=1, ms={"total": 300}),
        _ev("query", -850, hits=[], matches=0, ms={"total": 500}, deadline=True),
        _ev("deny", -800),
        # session b: deny then a recall within 5 minutes
        _ev("deny", -700, session="b"),
        _ev("query", -650, session="b", hits=["q1"], matches=1, ms={"total": 200}, window=True),
        # noise: an eval query, an override, an old row
        {**_ev("query", -600, session="c", hits=["z"], matches=1), "origin": "eval"},
        _ev("deny", -500, session="d", override=True),
        _ev("query", -40 * 86400),
        _ev("rewrite", -10),
        _ev("refused", -9),
        _ev("rebuild", -8),
    ]
    stats = usage.compute_stats(events, weeks=4, now=NOW)
    assert stats["origins"] == {"organic": 11, "eval": 1}
    assert stats["organic_queries_per_week"] == 4 / 4
    assert stats["organic_queries_by_agent"] == {"claude": 4}
    assert stats["denies_per_week"] == 2.0  # 2 denies over the one-week floor, not diluted by the 4-week window
    assert stats["overrides"] == 1
    assert stats["recall_after_deny"] == 0.5
    assert stats["zero_hit_rate"] == 0.25
    assert stats["follow_through"] == 0.25
    assert stats["opened_rank_mrr"] == 0.5
    assert stats["reformulation"] == 0.25
    assert stats["deny_after_recall"] == 0.75
    health = stats["health"]
    assert health["p50_ms"] == 300 and health["p95_ms"] == 500
    assert health["deadline_rate"] == pytest.approx(1 / 5) and health["window_rate"] == pytest.approx(1 / 5)
    assert health["stale_files_max"] == 3
    assert (health["rewrites"], health["refused"], health["rebuilds"]) == (1, 1, 1)


def test_stats_on_an_empty_log_prints_n_a_not_a_crash() -> None:
    text = usage.stats_text(4)
    assert "n/a" in text and "denies per week" in text


def test_stats_prints_every_listed_metric(capsys: pytest.CaptureFixture[str]) -> None:
    usage.log_event("query", session_id="s", q="x", matches=1, hits=["p"], ms={"total": 5})
    assert usage.main(["stats", "--weeks", "2"]) == 0
    out = capsys.readouterr().out
    for label in (
        "queries per week",
        "denies per week",
        "recall after deny",
        "zero-hit rate",
        "follow-through",
        "opened rank",
        "reformulation",
        "deny after recall",
        "query ms",
        "deadline rate",
        "stale files",
        "rewrites",
    ):
        assert label in out
    assert usage.main(["stats", "--weeks", "0"]) == 2


def test_stats_skips_torn_lines() -> None:
    usage.log_event("show", session_id="s")
    with open(usage.usage_path(), "a", encoding="utf-8") as fh:
        fh.write('{"ev": "que\n')
    assert len(usage.read_events()) == 1


def test_purge_all_removes_both_logs_and_dry_run_keeps_them(capsys: pytest.CaptureFixture[str]) -> None:
    usage.log_event("show", session_id="s")
    usage.log_zero_hit("x", session_id="s")
    assert purge.main(["--all", "--dry-run"]) == 0
    assert usage.usage_path().exists() and usage.misses_path().exists()
    assert "usage.jsonl" in capsys.readouterr().out
    assert purge.main(["--all", "--yes"]) == 0
    assert not usage.usage_path().exists() and not usage.misses_path().exists()
    assert "2 recall usage logs" in capsys.readouterr().out


def test_session_and_project_purge_leave_the_logs() -> None:
    usage.log_event("show", session_id="s")
    assert purge.main(["--session", "abc"]) == 0
    assert usage.usage_path().exists()


def test_review_numbers_count_organic_only_from_mixed_origins() -> None:
    def tag(origin: str, ev: dict[str, Any]) -> dict[str, Any]:
        return {**ev, "origin": origin}

    events = [
        # organic session a: a deny, a recall 60 s later, a show of its pointer, then a deny after the recall
        _ev("deny", -8 * 86400, session="a"),
        _ev("query", -8 * 86400 + 60, session="a", hits=["p1"], matches=1),
        _ev("show", -8 * 86400 + 90, session="a", pointer="p1", rank=1),
        _ev("deny", -8 * 86400 + 120, session="a"),
        # organic session b: a query with no show
        _ev("query", -2 * 86400, session="b", hits=["p2"], matches=1),
        # noise the numbers must not count
        tag("eval", _ev("deny", -3 * 86400, session="e")),
        tag("eval", _ev("deny", -3 * 86400 + 5, session="e")),
        tag("subagent", _ev("query", -3 * 86400, session="s", hits=["x"], matches=1)),
        tag("cron", _ev("query", -3 * 86400, session="c", hits=["x"], matches=1)),
        tag("cron", _ev("show", -3 * 86400 + 1, session="c", pointer="x", rank=1)),
    ]
    stats = usage.compute_stats(events, weeks=4, now=NOW)
    review = stats["review"]
    assert review["organic_calls"] == 5
    assert review["first_organic"] == NOW - 8 * 86400
    assert review["denies_per_week"] == pytest.approx(2 / (8 / 7))
    assert review["recall_after_deny"] == 0.5
    assert review["show_after_recall"] == 0.5
    assert review["deny_after_recall"] == 0.5
    assert stats["denies_per_week"] == review["denies_per_week"]
    assert set(review) == {
        "organic_calls",
        "first_organic",
        "denies_per_week",
        "recall_after_deny",
        "show_after_recall",
        "deny_after_recall",
    }


def test_the_review_numbers_have_no_verdict_and_stats_and_the_log_line_agree(
    capsys: pytest.CaptureFixture[str],
) -> None:
    usage.log_event("deny", session_id="s", tool="Bash")
    usage.log_event("query", session_id="s", q="x", matches=1, hits=["p"])
    text = usage.stats_text(4)
    assert "Data review (organic only; diagnostics, no verdict)" in text
    assert usage.main(["review-line"]) == 0
    line = capsys.readouterr().out.strip()
    assert "denies_per_week=1.0" in line and "recall_after_deny=100%" in line
    assert "show_after_recall=0%" in line and "deny_after_recall=0%" in line
    for word in ("PASS", "WARN", "FAIL"):
        assert word not in line and word not in text
