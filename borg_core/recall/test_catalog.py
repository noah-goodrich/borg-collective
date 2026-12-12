"""Tier 1 tests for the catalog schema and the extractor (AC 1): a temp cache dir, no model, no network."""

from __future__ import annotations

import json
import sqlite3
from collections.abc import Iterator
from pathlib import Path

import pytest

from borg_core.recall import catalog, extract


@pytest.fixture(name="db")
def _db(tmp_path: Path) -> Iterator[sqlite3.Connection]:
    conn = catalog.create(tmp_path / "recall.db")
    yield conn
    conn.close()


def _columns(conn: sqlite3.Connection, table: str) -> list[str]:
    return [row[1] for row in conn.execute(f"PRAGMA table_info({table})")]


def test_schema_has_exactly_the_documented_objects(db):
    names = {
        (kind, name)
        for kind, name in db.execute("SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'")
        if not name.startswith("records_fts_")
    }
    assert names == {
        ("table", "meta"),
        ("table", "files"),
        ("table", "records"),
        ("table", "term_df"),
        ("table", "records_fts"),
        ("index", "records_file"),
        ("index", "records_uuid"),
        ("trigger", "records_ai"),
        ("trigger", "records_ad"),
    }


def test_schema_columns_match_the_design(db):
    assert _columns(db, "meta") == ["key", "value"]
    assert _columns(db, "files") == [
        "id", "path", "project", "session", "parent_session", "inode", "size", "mtime_ns", "indexed_bytes", "tail_hash",
    ]  # fmt: skip
    assert _columns(db, "records") == ["id", "file_id", "line", "part", "ts", "role", "uuid", "body"]
    assert _columns(db, "term_df") == ["term", "df"]


def test_schema_and_extractor_versions_are_set(db):
    assert catalog.get_meta(db, "schema_version") == str(catalog.SCHEMA_VERSION)
    assert catalog.get_meta(db, "extractor_version") == str(extract.EXTRACTOR_VERSION)
    assert catalog.get_meta(db, "built_at")
    assert catalog.version_problem(db) is None


def test_connect_uses_wal(tmp_path):
    conn = catalog.create(tmp_path / "recall.db")
    try:
        assert conn.execute("PRAGMA journal_mode").fetchone()[0] == "wal"
    finally:
        conn.close()


def _add_record(conn: sqlite3.Connection, body: str, uuid: str, part: int = 0) -> None:
    conn.execute("INSERT OR IGNORE INTO files(id, path, project, session) VALUES (1, 'p/s.jsonl@1', 'p', 's')")
    conn.execute(
        "INSERT OR IGNORE INTO records(file_id, line, part, role, uuid, body) VALUES (1, 1, ?, 'user', ?, ?)",
        (part, uuid, body),
    )


def test_triggers_keep_the_porter_index_in_step(db):
    _add_record(db, "borg runs on a schedule", "u1")
    assert db.execute("SELECT rowid FROM records_fts WHERE records_fts MATCH 'run'").fetchall() == [(1,)]
    db.execute("DELETE FROM records WHERE id = 1")
    assert db.execute("SELECT rowid FROM records_fts WHERE records_fts MATCH 'run'").fetchall() == []


def test_uuid_part_is_unique_so_a_copied_line_adds_no_row(db):
    _add_record(db, "same line", "u1")
    _add_record(db, "same line", "u1")
    _add_record(db, "second block", "u1", part=1)
    assert db.execute("SELECT count(*) FROM records").fetchone()[0] == 2


def test_stale_reason(tmp_path, monkeypatch):
    path = tmp_path / "recall.db"
    assert catalog.stale_reason(path) == "missing"
    path.write_bytes(b"this is not a database" * 100)
    assert catalog.stale_reason(path) == "unreadable"
    path.unlink()
    catalog.create(path).close()
    assert catalog.stale_reason(path) is None
    monkeypatch.setattr(extract, "EXTRACTOR_VERSION", extract.EXTRACTOR_VERSION + 1)
    assert catalog.stale_reason(path) == "extractor"
    monkeypatch.setattr(catalog, "SCHEMA_VERSION", catalog.SCHEMA_VERSION + 1)
    assert catalog.stale_reason(path) == "schema"


# ── extractor whitelist ──────────────────────────────────────────────────────────────────────────


def _line(obj: dict) -> bytes:
    return (json.dumps(obj) + "\n").encode()


def test_extract_keeps_text_and_tool_use_and_skips_the_rest():
    rows = extract.extract_line(
        _line(
            {
                "type": "assistant",
                "uuid": "a1",
                "timestamp": "2026-12-01T00:00:00.000Z",
                "message": {
                    "content": [
                        {"type": "thinking", "thinking": "hidden"},
                        {"type": "text", "text": "hello there"},
                        {"type": "tool_use", "name": "Bash", "input": {"command": "ls -la", "timeout": 5}},
                    ]
                },
            }
        )
    )
    assert [(r.part, r.role, r.uuid, r.body) for r in rows] == [
        (1, "assistant", "a1", "hello there"),
        (2, "tool_use", "a1", "Bash ls -la"),
    ]
    assert rows[0].ts == "2026-12-01T00:00:00.000Z"


@pytest.mark.parametrize(
    "obj",
    [
        {"type": "user", "isMeta": True, "message": {"content": "caveat"}},
        {"type": "user", "uuid": "u", "message": {"content": [{"type": "tool_result", "content": "output"}]}},
        {"type": "attachment", "uuid": "u", "attachment": {"text": "x"}},
        {"type": "custom-title", "customTitle": "t"},
        {"type": "user", "uuid": "u", "message": {"content": "   "}},
    ],
)
def test_extract_skips_non_whitelisted_lines(obj):
    assert extract.extract_line(_line(obj)) == []


def test_extract_survives_a_tool_use_with_a_non_dict_input():
    block = {"type": "tool_use", "name": "X", "input": 5}
    line = _line({"type": "assistant", "uuid": "a", "message": {"content": [block]}})
    assert [r.body for r in extract.extract_line(line)] == ["X"]


def test_extract_survives_garbage():
    assert extract.extract_line(b"not json\n") == []
    assert extract.extract_line(b"[1, 2]\n") == []
    assert extract.extract_line(b'{"type": "user", "message": 5}\n') == []


def test_extract_plain_string_content_is_part_zero():
    rows = extract.extract_line(_line({"type": "user", "uuid": "u", "message": {"content": "borg retire"}}))
    assert [(r.part, r.role, r.body) for r in rows] == [(0, "user", "borg retire")]
