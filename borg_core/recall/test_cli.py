"""Tier 1 tests for the ``borg recall`` CLI (AC 4 to 6): logging, the stale-snapshot answer, the rebuild spawn, bench."""

from __future__ import annotations

import json
import os
import time
from pathlib import Path

import pytest

from borg_core.recall import archive, catalog, cli, sync, usage
from borg_core.recall.test_query import _line, _session, _uuid


@pytest.fixture(autouse=True)
def _env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path / "cache"))
    monkeypatch.delenv("CLAUDE_CODE_SESSION_ID", raising=False)
    monkeypatch.setenv("CLAUDE_SESSION_ID", "caller")
    monkeypatch.delenv("CLAUDE_CONFIG_DIR", raising=False)
    monkeypatch.delenv(archive.ENV_SWITCH, raising=False)
    monkeypatch.delenv(usage.ENV_ORIGIN, raising=False)


@pytest.fixture
def spawned(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    calls: list[str] = []
    monkeypatch.setattr(cli, "spawn_rebuild", lambda: calls.append("rebuild"))
    return calls


def _events(ev: str | None = None) -> list[dict]:
    rows = usage.read_events()
    return [r for r in rows if ev is None or r["ev"] == ev]


def _misses() -> list[dict]:
    try:
        return [json.loads(x) for x in usage.misses_path().read_text().splitlines()]
    except FileNotFoundError:
        return []


def _catalog_with(*texts: str) -> None:
    """A catalog of ``texts`` plus padding rows, so no single test word is over the 5% refusal threshold."""
    _session("-proj-a", "s1", list(texts) + ["padding"] * 60)
    sync.rebuild()


def test_query_prints_cards_and_logs_a_query_event() -> None:
    _catalog_with("we retire cairn", "cairn retired", "unrelated")
    out = cli.run_query("cairn retire")
    assert "hits for" in out
    (event,) = _events("query")
    assert event["q"] == "cairn retire"
    assert event["matches"] >= 1
    assert event["hits"] and len(event["hits"][0]) == 12
    assert event["relaxed"] is False and event["deadline"] is False
    assert {"query", "total"} <= set(event["ms"])
    assert event["call"] and event["origin"] == "organic"


def test_zero_hits_log_a_zero_hit_miss() -> None:
    _catalog_with("alpha", "beta")
    out = cli.run_query("zzzunknown")
    assert "no matches" in out.lower()
    assert [m["kind"] for m in _misses()] == ["zero_hit"]
    assert _events("query")[0]["matches"] == 0


def test_reworded_second_query_logs_a_reworded_miss() -> None:
    _catalog_with("alpha beta", "gamma")
    cli.run_query("zzzfirst")
    cli.run_query("alpha")
    assert [m["kind"] for m in _misses()] == ["zero_hit", "reworded"]
    assert _misses()[1]["terms"] == "alpha"


def test_unrelated_query_after_a_hit_listing_is_not_a_rewording() -> None:
    _catalog_with("alpha beta", "gamma delta")
    cli.run_query("alpha")
    cli.run_query("gamma")
    assert not [m for m in _misses() if m["kind"] == "reworded"]


def test_a_refinement_after_a_query_with_hits_logs_no_miss() -> None:
    _catalog_with("alpha beta", "gamma")
    cli.run_query("alpha")
    assert _events("query")[0]["hits"]
    cli.run_query("alpha beta")
    assert _misses() == []


def test_a_second_query_after_a_zero_hit_query_logs_exactly_one_miss_that_names_the_first() -> None:
    _catalog_with("alpha beta", "gamma")
    cli.run_query("zzzfirst")
    before = len(_misses())
    cli.run_query("alpha")
    added = _misses()[before:]
    assert [m["kind"] for m in added] == ["reworded"]
    assert added[0]["prior"] == "zzzfirst"


def test_a_zero_hit_requery_after_a_zero_hit_query_is_one_reworded_miss_not_two() -> None:
    _catalog_with("alpha beta", "gamma")
    cli.run_query("zzzfirst")
    cli.run_query("zzzsecond")
    assert [m["kind"] for m in _misses()] == ["zero_hit", "reworded"]


def test_a_query_after_a_refused_one_is_no_rewording() -> None:
    _session("-proj-a", "s1", ["common word here"] * 30 + ["rare zebra"])
    sync.rebuild()
    cli.run_query("common")
    cli.run_query("zebra")
    assert [m["kind"] for m in _misses()] == []


def test_a_show_between_queries_is_not_a_rewording() -> None:
    _catalog_with("alpha beta", "gamma")
    cli.run_query("alpha")
    pointer = _events("query")[0]["hits"][0]
    cli.run_show(pointer)
    cli.run_query("beta")
    assert not [m for m in _misses() if m["kind"] == "reworded"]


def test_broad_single_term_logs_refused() -> None:
    _session("-proj-a", "s1", ["common word here"] * 30 + ["rare zebra"])
    sync.rebuild()
    out = cli.run_query("common")
    assert "too broad" in out
    (event,) = _events("refused")
    assert event["q"] == "common" and event["matches"] == 30
    assert not _events("query")


def test_show_logs_the_pointer_with_the_rank_it_came_from() -> None:
    _catalog_with("we retire cairn", "cairn retired")
    cli.run_query("cairn")
    queried = _events("query")[0]
    cli.run_show(queried["hits"][0])
    (event,) = _events("show")
    assert event["pointer"] == queried["hits"][0]
    assert event["from_call"] == queried["call"] and event["rank"] == 1


def test_show_of_an_unknown_pointer_is_logged_without_a_source() -> None:
    _catalog_with("alpha")
    assert "no record" in cli.run_show("deadbeef0000").lower()
    (event,) = _events("show")
    assert "from_call" not in event


def test_missing_catalog_prints_the_rg_recipe_and_spawns_a_rebuild(spawned: list[str]) -> None:
    archive.archive_dir().mkdir(parents=True)
    out = cli.run_query("cairn")
    assert "building" in out and "rg " in out
    assert spawned == ["rebuild"]
    assert not _events("query")


def test_stale_extractor_spawns_a_rebuild(spawned: list[str], monkeypatch: pytest.MonkeyPatch) -> None:
    _catalog_with("alpha")
    monkeypatch.setattr(catalog, "SCHEMA_VERSION", 99)
    assert "building" in cli.run_query("alpha")
    assert spawned == ["rebuild"]


def test_changed_in_place_file_answers_from_the_snapshot_and_says_so() -> None:
    path = _session("-proj-a", "s1", ["alpha beta one", "alpha beta two", "alpha beta three"])
    sync.rebuild()
    path.write_text(_line(_uuid("x", 1), "totally different"), encoding="utf-8")
    when = time.time_ns() + 5 * 10**9
    os.utime(path, ns=(when, when))
    out = cli.run_query("alpha beta")
    assert "changed in place" in out and "snapshot" in out
    assert "stale" in out.splitlines()[0]
    assert _events("query")[0]["index"]["stale_files"] == 1
    assert not _events("rewrite")


def test_sync_deadline_reports_files_not_yet_indexed() -> None:
    _catalog_with("alpha beta")
    _session("-proj-b", "s2", ["alpha beta again"])
    out = cli.run_query("alpha beta", sync_deadline_s=0.0)
    assert "1 files not yet indexed" in out
    assert "alpha beta" in out
    assert _events("query")[0]["index"]["pending_files"] == 1


def test_sync_events_are_logged(monkeypatch: pytest.MonkeyPatch) -> None:
    _catalog_with("alpha")
    events = [
        {"event": "rewrite", "path": "p/s.jsonl@1", "reason": "shrank"},
        {"event": "rebuild", "reason": "extractor"},
    ]
    monkeypatch.setattr(sync, "sync", lambda **_kw: sync.SyncResult(events=events))
    cli.run_query("alpha")
    (rewrite,) = _events("rewrite")
    assert rewrite["path"] == "p/s.jsonl@1" and rewrite["reason"] == "shrank"
    assert _events("rebuild")[0]["reason"] == "extractor"


def test_rebuild_command_rebuilds_and_logs_the_rebuild_event() -> None:
    _catalog_with("alpha")
    out = cli.run_rebuild()
    assert "rebuilt" in out
    (event,) = _events("rebuild")
    assert event["reason"] == "forced"


def test_stats_is_wired_to_usage_stats_text(capsys: pytest.CaptureFixture[str]) -> None:
    _catalog_with("alpha")
    cli.run_query("alpha")
    capsys.readouterr()
    assert cli.main(["stats", "--weeks", "2"]) == 0
    assert capsys.readouterr().out.strip() == usage.stats_text(2).strip()


def test_main_routes_terms_and_prints(capsys: pytest.CaptureFixture[str]) -> None:
    _catalog_with("alpha beta")
    assert cli.main(["alpha", "beta", "--role", "user"]) == 0
    assert "hits for" in capsys.readouterr().out


def test_main_rejects_an_empty_query(capsys: pytest.CaptureFixture[str]) -> None:
    assert cli.main([]) == 2
    assert "usage" in capsys.readouterr().err


def test_bench_scales_a_copy_and_leaves_the_catalog_alone(capsys: pytest.CaptureFixture[str]) -> None:
    _catalog_with(*[f"borg note {i}" for i in range(20)])
    before = catalog.db_path().stat().st_size
    assert cli.main(["bench", "--scale", "3"]) == 0
    out = capsys.readouterr().out
    assert "scale 3" in out and "rows" in out
    assert "window retry" in out and "all within bound" in out
    assert catalog.db_path().stat().st_size == before
    assert not list(catalog.db_path().parent.glob("*bench*"))


def test_bench_without_a_catalog_fails_cleanly(capsys: pytest.CaptureFixture[str]) -> None:
    assert cli.main(["bench", "--scale", "1"]) == 1
    assert "rebuild" in capsys.readouterr().err


@pytest.fixture
def _only_claude_code_id(monkeypatch: pytest.MonkeyPatch) -> None:
    """What Claude Code really exports: CLAUDE_CODE_SESSION_ID and nothing else."""
    monkeypatch.delenv("CLAUDE_SESSION_ID", raising=False)
    monkeypatch.delenv("BORG_SESSION_ID", raising=False)
    monkeypatch.setenv("CLAUDE_CODE_SESSION_ID", "real-session")


@pytest.mark.usefixtures("_only_claude_code_id")
def test_claude_code_session_id_is_logged_on_the_event_and_a_zero_hit_miss() -> None:
    _catalog_with("alpha", "beta")
    cli.run_query("zzzunknown")
    assert _events("query")[0]["session_id"] == "real-session"
    (miss,) = _misses()
    assert miss["kind"] == "zero_hit" and miss["session_id"] == "real-session"


@pytest.mark.usefixtures("_only_claude_code_id")
def test_reworded_requery_is_detected_under_claude_code_session_id() -> None:
    _catalog_with("alpha beta", "gamma")
    cli.run_query("zzzfirst")
    cli.run_query("alpha")
    assert [m["kind"] for m in _misses()] == ["zero_hit", "reworded"]
    assert {m["session_id"] for m in _misses()} == {"real-session"}
