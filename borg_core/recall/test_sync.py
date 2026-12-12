"""Tier 1 tests for catalog sync (AC 2 and 3): a temp state and cache root, hand-built transcripts, no model."""

from __future__ import annotations

import fcntl
import json
import os
import sqlite3
import time
from pathlib import Path

import pytest

from borg_core.recall import archive, catalog, extract, sync

ROOT_NS = 10**9


class CountingExtractor:
    """Wraps the real extractor and counts the lines it is asked to parse."""

    def __init__(self) -> None:
        self.calls = 0

    def __call__(self, raw: bytes) -> list[extract.Row]:
        self.calls += 1
        return extract.extract_line(raw)


@pytest.fixture(autouse=True)
def _env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path / "cache"))
    monkeypatch.delenv("CLAUDE_CONFIG_DIR", raising=False)
    monkeypatch.delenv(archive.ENV_SWITCH, raising=False)


def _msg(uuid: str, text: str, role: str = "user") -> str:
    content = text if role == "user" else [{"type": "text", "text": text}]
    body = {"type": role, "uuid": uuid, "timestamp": "2026-12-01T00:00:00.000Z", "message": {"content": content}}
    return json.dumps(body) + "\n"


def _transcript(project: str, name: str, lines: list[str], *, age_s: float = 0.0) -> Path:
    path = archive.archive_dir() / project / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(lines), encoding="utf-8")
    _touch(path, -age_s)
    return path


def _touch(path: Path, delta_s: float = 0.0) -> None:
    when = time.time_ns() + int(delta_s * ROOT_NS)
    os.utime(path, ns=(when, when))


def _append(path: Path, text: str) -> None:
    with open(path, "ab") as f:
        f.write(text.encode())
    _touch(path, 1)


def _bodies() -> list[str]:
    conn = sqlite3.connect(catalog.db_path())
    try:
        return [r[0] for r in conn.execute("SELECT body FROM records ORDER BY id")]
    finally:
        conn.close()


def _query(sql: str, *args: object) -> list[tuple]:
    conn = sqlite3.connect(catalog.db_path())
    try:
        return conn.execute(sql, args).fetchall()
    finally:
        conn.close()


def _built(*, extract_fn=extract.extract_line) -> sync.SyncResult:
    return sync.rebuild(extract_fn=extract_fn)


# ── rebuild and the first index ──────────────────────────────────────────────────────────────────


def test_rebuild_indexes_the_archive_and_stamps_meta():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha question"), _msg("u2", "beta answer", "assistant")])
    _transcript("-dev-a/s1/subagents", "agent-1.jsonl@12", [_msg("u3", "gamma helper")])
    res = _built()
    assert res.events == [{"event": "rebuild", "reason": "missing"}]
    assert _bodies() == ["alpha question", "beta answer", "gamma helper"]
    files = {r[0]: r[1:] for r in _query("SELECT path, project, session, parent_session FROM files")}
    assert files["-dev-a/s1.jsonl@11"] == ("-dev-a", "s1", None)
    assert files["-dev-a/s1/subagents/agent-1.jsonl@12"] == ("-dev-a", "agent-1", "s1")
    meta = dict(_query("SELECT key, value FROM meta"))
    assert meta["schema_version"] == str(catalog.SCHEMA_VERSION)
    assert meta["extractor_version"] == str(extract.EXTRACTOR_VERSION)
    assert meta["rows_extracted"] == "3"
    assert meta["last_sync_ok"].endswith("Z")
    assert _query("SELECT line, part FROM records WHERE body = 'beta answer'") == [(2, 0)]


def test_rebuild_inserts_files_in_mtime_order():
    _transcript("-dev-a", "zz-oldest.jsonl@1", [_msg("u1", "first in time")], age_s=3000)
    _transcript("-dev-a", "aa-newest.jsonl@2", [_msg("u2", "last in time")], age_s=10)
    _transcript("-dev-b", "mm-middle.jsonl@3", [_msg("u3", "middle in time")], age_s=1000)
    _built()
    assert _bodies() == ["first in time", "middle in time", "last in time"]


def test_sync_without_a_catalog_asks_for_a_rebuild_and_creates_nothing():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")])
    res = sync.sync()
    assert res.needs_rebuild == "missing"
    assert not catalog.db_path().exists()


def test_a_new_extractor_version_is_stale_until_rebuilt(monkeypatch):
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")])
    _built()
    monkeypatch.setattr(extract, "EXTRACTOR_VERSION", extract.EXTRACTOR_VERSION + 1)
    assert sync.sync().needs_rebuild == "extractor"
    res = _built()
    assert res.events == [{"event": "rebuild", "reason": "extractor"}]
    assert sync.sync().needs_rebuild is None


def test_rebuild_replaces_the_file_and_leaves_no_temp_or_sidecar():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")])
    _built()
    _built()
    leftovers = sorted(p.name for p in catalog.db_path().parent.iterdir())
    assert leftovers == ["recall.db", "recall.db.lock"]


# ── AC 2: append parses only the new bytes, a tail mismatch re-extracts ─────────────────────────


def test_append_parses_only_the_appended_lines():
    path = _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "one"), _msg("u2", "two"), _msg("u3", "three")])
    _built()
    counter = CountingExtractor()
    _append(path, _msg("u4", "four") + _msg("u5", "five"))
    res = sync.sync(extract_fn=counter)
    assert counter.calls == 2
    assert res.rows_added == 2
    assert res.events == []
    assert _bodies() == ["one", "two", "three", "four", "five"]
    assert _query("SELECT line FROM records WHERE body = 'five'") == [(5,)]


def test_an_idle_sync_parses_nothing():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "one")])
    _built()
    counter = CountingExtractor()
    res = sync.sync(detached=True, extract_fn=counter)
    assert (counter.calls, res.rows_added, res.files_changed) == (0, 0, 0)


def test_a_trailing_line_without_a_newline_waits_for_its_newline():
    path = _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "one")])
    _built()
    half = _msg("u2", "two")
    _append(path, half[:-1])
    counter = CountingExtractor()
    sync.sync(extract_fn=counter)
    assert counter.calls == 0
    assert _bodies() == ["one"]
    _append(path, "\n")
    sync.sync(extract_fn=counter)
    assert counter.calls == 1
    assert _bodies() == ["one", "two"]


def test_a_tail_mismatch_rewrites_the_file_and_reports_a_rewrite():
    path = _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha"), _msg("u2", "bravo"), _msg("u3", "charlie")])
    _built()
    original = path.read_bytes()
    with open(path, "r+b") as f:
        f.write(original.replace(b"charlie", b"CHARLIE"))
    _touch(path, 1)
    counter = CountingExtractor()
    res = sync.sync(detached=True, extract_fn=counter)
    assert counter.calls == 3
    assert res.events == [{"event": "rewrite", "path": "-dev-a/s1.jsonl@11", "reason": "tail_mismatch"}]
    assert _bodies() == ["alpha", "bravo", "CHARLIE"]
    assert _query("SELECT records_fts.rowid FROM records_fts WHERE records_fts MATCH 'charlie'") != []
    assert sync.sync(detached=True).events == []


def test_a_shrunk_file_is_rewritten():
    path = _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha"), _msg("u2", "bravo")])
    _built()
    path.write_text(_msg("u1", "alpha"), encoding="utf-8")
    _touch(path, 1)
    res = sync.sync(detached=True)
    assert [e["reason"] for e in res.events] == ["shrank"]
    assert _bodies() == ["alpha"]


def test_the_query_path_marks_a_rewrite_stale_and_leaves_the_rows():
    path = _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha"), _msg("u2", "bravo")])
    _built()
    path.write_text(_msg("u1", "ALPHA"), encoding="utf-8")
    _touch(path, 1)
    counter = CountingExtractor()
    res = sync.sync(extract_fn=counter)
    assert counter.calls == 0
    assert res.stale_paths == ["-dev-a/s1.jsonl@11"]
    assert res.events == []
    assert _bodies() == ["alpha", "bravo"]


def test_a_resumed_session_copying_earlier_lines_adds_no_duplicate_rows():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha"), _msg("u2", "bravo")], age_s=100)
    _transcript("-dev-a", "s2.jsonl@12", [_msg("u1", "alpha"), _msg("u2", "bravo"), _msg("u3", "new")], age_s=10)
    res = _built()
    assert _bodies() == ["alpha", "bravo", "new"]
    assert res.rows_extracted == 5
    assert res.rows_added == 3


# ── AC 3: directory-mtime discovery ──────────────────────────────────────────────────────────────


def _spy_scandir(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    seen: list[str] = []
    real = os.scandir

    def spy(path):
        seen.append(str(path))
        return real(path)

    monkeypatch.setattr(os, "scandir", spy)
    return seen


def test_discovery_lists_only_directories_whose_mtime_moved(monkeypatch):
    for project in ("-dev-a", "-dev-b", "-dev-c"):
        _transcript(project, "s1.jsonl@11", [_msg(f"u-{project}", f"text {project}")])
    _built()
    seen = _spy_scandir(monkeypatch)
    sync.sync()
    assert not seen
    new = archive.archive_dir() / "-dev-b" / "s2.jsonl@12"
    new.write_text(_msg("u9", "fresh session"), encoding="utf-8")
    sync.sync()
    assert seen == [str(archive.archive_dir() / "-dev-b")]
    assert "fresh session" in _bodies()
    seen.clear()
    sync.sync()
    assert not seen


def test_discovery_finds_a_new_project_and_a_new_subagent_directory(monkeypatch):
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")])
    _built()
    _transcript("-dev-new", "s1.jsonl@21", [_msg("u2", "from a new project")])
    _transcript("-dev-a/s1/subagents", "agent-1.jsonl@22", [_msg("u3", "from a subagent")])
    sync.sync()
    assert set(_bodies()) == {"alpha", "from a new project", "from a subagent"}
    seen = _spy_scandir(monkeypatch)
    sync.sync()
    assert not seen


def test_the_query_path_skips_a_cold_file_that_grows_and_the_detached_sync_catches_it():
    path = _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")], age_s=30 * 86400)
    _built()
    _append(path, _msg("u2", "woke up again"))
    sync.sync()
    assert _bodies() == ["alpha"]
    sync.sync(detached=True)
    assert _bodies() == ["alpha", "woke up again"]


def test_a_purged_archive_name_leaves_the_catalog():
    gone = _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "to be purged")])
    _transcript("-dev-a", "s2.jsonl@12", [_msg("u2", "kept")])
    _built()
    gone.unlink()
    sync.sync(detached=True)
    assert _bodies() == ["kept"]
    assert _query("SELECT count(*) FROM files") == [(1,)]
    assert _query("SELECT count(*) FROM meta WHERE key LIKE 'lines:%'") == [(1,)]


def test_a_tombstoned_session_is_dropped_even_while_its_archive_name_exists():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "to be purged")])
    _transcript("-dev-a", "s2.jsonl@12", [_msg("u2", "kept")])
    _built()
    archive.write_tombstones(archive.archive_dir(), archive.Tombstones({"s1": "2026-12-12T00:00:00Z"}, {}))
    sync.sync(detached=True)
    assert _bodies() == ["kept"]


def test_rebuild_clears_a_temp_file_an_earlier_killed_rebuild_left_behind():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")])
    leftover = catalog.db_path().parent / "recall.db.building-99999"
    leftover.parent.mkdir(parents=True)
    leftover.write_bytes(b"half a database")
    _built()
    assert not leftover.exists()


def test_a_second_rebuild_while_one_runs_is_skipped():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")])
    catalog.db_path().parent.mkdir(parents=True, exist_ok=True)
    with open(catalog.db_path().with_name("recall.db.lock"), "w", encoding="utf-8") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        res = sync.rebuild()
    assert res.skipped_locked
    assert not catalog.db_path().exists()


def test_the_callers_own_session_is_not_indexed_until_a_later_call():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "other session")])
    _transcript("-dev-a", "mine.jsonl@12", [_msg("u2", "my own words")])
    _built()
    path = archive.archive_dir() / "-dev-a" / "mine.jsonl@12"
    _append(path, _msg("u3", "more of my words"))
    sync.sync(exclude_session="mine")
    assert "more of my words" not in _bodies()
    sync.sync()
    assert "more of my words" in _bodies()


# ── deadline, lock, term_df, meta ────────────────────────────────────────────────────────────────


def test_a_tripped_deadline_stops_cleanly_and_the_next_sync_finishes():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")])
    _built()
    for n in range(3):
        _transcript("-dev-b", f"n{n}.jsonl@{30 + n}", [_msg(f"n{n}", f"new file {n}")])
    res = sync.sync(deadline_s=0)
    assert res.deadline_hit
    assert res.files_pending == 3
    assert _bodies() == ["alpha"]
    res = sync.sync()
    assert not res.deadline_hit
    assert sorted(_bodies()) == ["alpha", "new file 0", "new file 1", "new file 2"]


def test_a_deadline_inside_a_big_file_stops_at_a_chunk_boundary_and_resumes(monkeypatch):
    monkeypatch.setattr(sync, "CHUNK_ROWS", 5)
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u0", "seed")])
    _built()
    _transcript("-dev-a", "big.jsonl@12", [_msg(f"b{n}", f"line {n}") for n in range(12)])
    real_expired = sync._Ctx.expired
    ticks = iter([False])
    monkeypatch.setattr(sync._Ctx, "expired", lambda self: next(ticks, True))
    res = sync.sync()
    assert res.deadline_hit
    assert res.files_pending == 1
    assert _bodies() == ["seed", "line 0", "line 1", "line 2", "line 3", "line 4"]
    monkeypatch.setattr(sync._Ctx, "expired", real_expired)
    res = sync.sync()
    assert not res.deadline_hit
    assert len(_bodies()) == 13
    assert _query("SELECT line FROM records WHERE body = 'line 11'") == [(12,)]


def test_a_held_write_lock_skips_the_sync_and_answers_from_the_snapshot():
    path = _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")])
    _built()
    _append(path, _msg("u2", "beta"))
    holder = sqlite3.connect(catalog.db_path(), isolation_level=None)
    holder.execute("BEGIN IMMEDIATE")
    try:
        started = time.monotonic()
        res = sync.sync()
        assert res.skipped_locked
        assert time.monotonic() - started < 2
    finally:
        holder.execute("ROLLBACK")
        holder.close()
    assert _bodies() == ["alpha"]
    sync.sync()
    assert _bodies() == ["alpha", "beta"]


def test_term_df_is_built_by_the_rebuild():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "borg alpha borg"), _msg("u2", "alpha beta")])
    _built()
    df = dict(_query("SELECT term, df FROM term_df"))
    assert (df["borg"], df["alpha"], df["beta"]) == (1, 2, 1)


def test_term_df_is_rewritten_only_when_the_row_count_moved_over_five_percent():
    path = _transcript("-dev-a", "s1.jsonl@11", [_msg(f"u{n}", "common") for n in range(40)])
    _built()
    assert dict(_query("SELECT term, df FROM term_df"))["common"] == 40
    _append(path, _msg("u40", "common newword"))
    res = sync.sync()
    assert not res.term_df_rebuilt
    assert dict(_query("SELECT term, df FROM term_df"))["common"] == 40
    _append(path, "".join(_msg(f"x{n}", "common newword") for n in range(5)))
    res = sync.sync()
    assert res.term_df_rebuilt
    df = dict(_query("SELECT term, df FROM term_df"))
    assert (df["common"], df["newword"]) == (46, 6)


def test_last_sync_ok_and_rows_extracted_are_written_by_sync():
    path = _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")])
    _built()
    conn = sqlite3.connect(catalog.db_path(), isolation_level=None)
    conn.execute("UPDATE meta SET value = '2000-01-01T00:00:00Z' WHERE key = 'last_sync_ok'")
    conn.close()
    _append(path, _msg("u2", "beta") + _msg("u3", "gamma"))
    sync.sync()
    meta = dict(_query("SELECT key, value FROM meta"))
    assert meta["rows_extracted"] == "2"
    assert meta["last_sync_ok"] > "2000-01-01T00:00:00Z"


def test_zero_rows_from_new_bytes_is_a_failure_and_does_not_stamp_last_sync_ok():
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha"), _msg("u2", "beta")])
    res = sync.rebuild(extract_fn=lambda raw: [])
    assert res.zero_yield
    assert res.bytes_parsed > 0
    meta = dict(_query("SELECT key, value FROM meta"))
    assert "last_sync_ok" not in meta
    assert meta["rows_extracted"] == "0"


# ── the command the hook runs ────────────────────────────────────────────────────────────────────


def test_main_rebuilds_a_missing_catalog_then_tops_it_up(capsys):
    path = _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")])
    assert sync.main([]) == 0
    assert "rebuilt (missing)" in capsys.readouterr().out
    _append(path, _msg("u2", "beta"))
    assert sync.main(["--quiet"]) == 0
    assert capsys.readouterr().out == ""
    assert _bodies() == ["alpha", "beta"]


def test_main_exits_one_on_a_zero_yield_and_is_a_no_op_when_disabled(capsys, monkeypatch):
    _transcript("-dev-a", "s1.jsonl@11", [_msg("u1", "alpha")])
    monkeypatch.setattr(sync, "rebuild", lambda **kw: sync.SyncResult(zero_yield=True, bytes_parsed=9))
    assert sync.main(["--quiet"]) == 1
    assert "extracted no rows" in capsys.readouterr().err
    monkeypatch.setenv(archive.ENV_SWITCH, "0")
    assert sync.main([]) == 0
    assert sync.main(["--bogus"]) == 2
