"""Tier 1 tests for the recall briefing lines (R2d, AC 9 and the briefing half of AC 10): temp roots, no model."""

from __future__ import annotations

import itertools
import json
import os
import time
from pathlib import Path

import pytest

from borg_core.recall import archive, catalog, health, sync, usage

_INODES = itertools.count(100)
NOW = time.time()
DAY = 86400


@pytest.fixture(autouse=True)
def _env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path / "cache"))
    monkeypatch.delenv("CLAUDE_CONFIG_DIR", raising=False)
    monkeypatch.delenv(archive.ENV_SWITCH, raising=False)


def _msg(uuid: str, text: str) -> str:
    body = {"type": "user", "uuid": uuid, "timestamp": "2026-12-01T00:00:00.000Z", "message": {"content": text}}
    return json.dumps(body) + "\n"


def _transcript(name: str, text: str = "alpha", age_s: float = 0.0) -> Path:
    path = archive.archive_dir() / "-dev-a" / f"{name}.jsonl@{next(_INODES)}"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(_msg(name, text), encoding="utf-8")
    when = time.time() - age_s
    os.utime(path, (when, when))
    return path


def _meta(**values: str) -> None:
    conn = catalog.connect(catalog.db_path())
    for key, value in values.items():
        catalog.set_meta(conn, key, value)
    conn.close()


def _healthy_catalog() -> None:
    _transcript("s1")
    sync.rebuild()


def test_a_healthy_catalog_shows_nothing() -> None:
    _healthy_catalog()
    assert health.catalog_lines() == []


def test_an_empty_or_absent_archive_is_silent_with_or_without_a_catalog() -> None:
    assert health.catalog_lines() == []
    sync.rebuild()
    assert health.catalog_lines() == []


def test_a_missing_catalog_over_a_non_empty_archive_shows_and_names_the_repair() -> None:
    _transcript("s1")
    (line,) = health.catalog_lines()
    assert "missing or unreadable" in line and "borg recall rebuild" in line


def test_a_file_count_gap_over_twenty_shows_but_a_small_fresh_gap_does_not() -> None:
    _healthy_catalog()
    for i in range(5):
        _transcript(f"fresh{i}")
    assert health.catalog_lines() == []
    for i in range(20):
        _transcript(f"more{i}")
    (line,) = health.catalog_lines()
    assert "25 of 26 archive files not indexed" in line and "borg recall rebuild" in line


def test_one_unindexed_file_older_than_a_day_shows() -> None:
    _healthy_catalog()
    _transcript("old", age_s=2 * DAY + 60)
    (line,) = health.catalog_lines()
    assert "1 of 2 archive files not indexed (oldest 2d)" in line and "borg recall rebuild" in line


def test_a_sync_older_than_24_hours_shows_and_a_missing_stamp_shows() -> None:
    _healthy_catalog()
    _meta(last_sync_ok_epoch=str(NOW - 25 * 3600))
    (line,) = health.catalog_lines()
    assert "last successful sync 25h ago" in line and "borg recall rebuild" in line
    _meta(last_sync_ok_epoch="")
    (line,) = health.catalog_lines()
    assert "no successful sync on record" in line


def test_a_zero_row_extraction_from_a_non_empty_archive_shows_even_after_a_no_op_sync() -> None:
    _transcript("s1")
    res = sync.rebuild(extract_fn=lambda raw: [])
    assert res.zero_yield
    _meta(last_sync_ok_epoch=str(NOW))
    lines = health.catalog_lines()
    assert any("extracted zero rows" in line and "borg recall rebuild" in line for line in lines)
    sync.sync(detached=True)
    assert any("extracted zero rows" in line for line in health.catalog_lines())


def test_a_later_sync_that_extracts_rows_clears_the_zero_yield_alarm() -> None:
    path = _transcript("s1")
    sync.rebuild(extract_fn=lambda raw: [])
    with open(path, "ab") as f:
        f.write(_msg("u2", "beta").encode())
    sync.sync(detached=True)
    assert not any("zero rows" in line for line in health.catalog_lines())


# ── the day-7 review line ────────────────────────────────────────────────────────────────────────


def _event(ev: str, age_days: float, origin: str = "organic") -> dict:
    ts = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - age_days * DAY))
    return {"ev": ev, "ts": ts, "origin": origin, "session_id": "s"}


def test_no_review_line_before_day_7_or_without_organic_calls() -> None:
    assert health.review_lines(events=[], now=NOW) == []
    assert health.review_lines(events=[_event("deny", 6.9)], now=NOW) == []
    assert health.review_lines(events=[_event("deny", 30, origin="eval"), _event("query", 30, "cron")], now=NOW) == []


def test_the_review_line_counts_from_the_first_organic_call_only() -> None:
    events = [_event("query", 20, "eval"), _event("query", 7.5, "subagent"), _event("deny", 3), _event("query", 1)]
    assert health.review_lines(events=events, now=NOW) == []
    events.append(_event("deny", 7.2))
    (line,) = health.review_lines(events=events, now=NOW)
    assert "7 days" in line and "borg recall stats" in line and "borg recall reviewed" in line


def test_the_review_line_persists_until_marked_done_and_a_purge_re_arms_it(tmp_path: Path) -> None:
    marker = tmp_path / "marker.json"
    events = [_event("deny", 9), _event("query", 2)]
    assert len(health.review_lines(events=events, marker=marker, now=NOW)) == 1
    assert len(health.review_lines(events=events, marker=marker, now=NOW + 30 * DAY)) == 1
    assert "marked done" in health.mark_reviewed(events=events, marker=marker, now=NOW)
    assert health.review_lines(events=events, marker=marker, now=NOW + 30 * DAY) == []
    fresh = [_event("deny", 8)]
    assert len(health.review_lines(events=fresh, marker=marker, now=NOW)) == 1


def test_marking_with_no_organic_calls_writes_nothing(tmp_path: Path) -> None:
    marker = tmp_path / "marker.json"
    assert "nothing to mark" in health.mark_reviewed(events=[], marker=marker)
    assert not marker.exists()


def test_main_reads_the_real_log_and_marker_and_always_exits_zero(capsys: pytest.CaptureFixture[str]) -> None:
    usage.log_event("deny", session_id="s", tool="Bash")
    assert health.main([]) == 0
    assert capsys.readouterr().out == ""
    path = usage.usage_path()
    old = path.read_text(encoding="utf-8").replace(
        usage.now_iso()[:10], time.strftime("%Y-%m-%d", time.gmtime(NOW - 9 * DAY))
    )
    path.write_text(old, encoding="utf-8")
    assert health.main([]) == 0
    assert "recall data review due" in capsys.readouterr().out
    assert health.main(["reviewed"]) == 0
    assert "marked done" in capsys.readouterr().out
    assert health.main([]) == 0
    assert capsys.readouterr().out == ""
