"""The recall catalog database (past-session recall, R2a): schema, connection and meta helpers.

``<cache root>/recall.db`` is DISPOSABLE: deleting it loses nothing, the next sync rebuilds it from the archive in
``<state root>/transcripts/``. The schema is the one in docs/plans/directives/2026-12-10-past-session-recall-catalog.md
("Database"): text is stored once in ``records``; ``records_fts`` is an external-content FTS5 index kept in step by two
triggers; ``term_df`` caches document frequencies for the query path.

``meta`` keys: ``schema_version``, ``extractor_version`` and ``built_at`` (set at creation); ``last_sync_ok`` and
``rows_extracted`` (written by sync, see sync.py), ``last_sync_ok_epoch`` (the same instant as a float, for the refresh
throttle); ``term_df_rows`` (record count at the last term_df build); ``dir_mtimes`` (JSON, directory discovery state);
``lines:<file id>`` (JSONL lines consumed for a file, so an append numbers its lines without re-reading the prefix).
Bumping SCHEMA_VERSION or ``extract.EXTRACTOR_VERSION`` makes the catalog stale: ``stale_reason`` reports it and
``sync.rebuild`` replaces the file.
"""

from __future__ import annotations

import sqlite3
import time
from pathlib import Path

from borg_core import paths
from borg_core.recall import extract

# JUSTIFICATION: the sqlite3 connection is a stdlib handle this module opened itself, not cross-layer reach
# pylint: disable=clean-arch-demeter

SCHEMA_VERSION = 1
DB_NAME = "recall.db"

SCHEMA = """
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE files(
  id             INTEGER PRIMARY KEY,
  path           TEXT UNIQUE NOT NULL,
  project        TEXT NOT NULL,
  session        TEXT NOT NULL,
  parent_session TEXT,
  inode          INTEGER,
  size           INTEGER,
  mtime_ns       INTEGER,
  indexed_bytes  INTEGER,
  tail_hash      TEXT
);
CREATE TABLE records(
  id      INTEGER PRIMARY KEY,
  file_id INTEGER NOT NULL REFERENCES files(id),
  line    INTEGER NOT NULL,
  part    INTEGER NOT NULL,
  ts      TEXT,
  role    TEXT NOT NULL,
  uuid    TEXT,
  body    TEXT NOT NULL
);
CREATE TABLE term_df(
  term TEXT PRIMARY KEY,
  df   INTEGER NOT NULL
) WITHOUT ROWID;
CREATE INDEX records_file ON records(file_id);
CREATE UNIQUE INDEX records_uuid ON records(uuid, part);
CREATE VIRTUAL TABLE records_fts USING fts5(
  body, content='records', content_rowid='id',
  tokenize='porter unicode61'
);
CREATE TRIGGER records_ai AFTER INSERT ON records BEGIN
  INSERT INTO records_fts(rowid, body)
  VALUES (new.id, new.body);
END;
CREATE TRIGGER records_ad AFTER DELETE ON records BEGIN
  INSERT INTO records_fts(records_fts, rowid, body)
  VALUES ('delete', old.id, old.body);
END;
"""


def db_path() -> Path:
    """<cache root>/recall.db."""
    return paths.cache_root() / DB_NAME


def connect(path: Path, *, busy_timeout_ms: int = 100, wal: bool = True) -> sqlite3.Connection:
    """Open ``path`` in autocommit mode (callers issue BEGIN IMMEDIATE themselves) with a busy timeout.

    ``wal=False`` skips the WAL switch: rebuild() builds its temp file in rollback-journal mode so the finished file has
    no -wal sidecar to carry across the rename.
    """
    conn = sqlite3.connect(path, timeout=busy_timeout_ms / 1000, isolation_level=None)
    try:
        conn.execute("PRAGMA foreign_keys=ON")
        if wal:
            conn.execute("PRAGMA journal_mode=WAL")
    except sqlite3.Error:
        conn.close()
        raise
    return conn


def create(path: Path, *, busy_timeout_ms: int = 100, wal: bool = True) -> sqlite3.Connection:
    """Create a fresh catalog at ``path`` (which must not exist) and stamp the three build-time meta keys."""
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = connect(path, busy_timeout_ms=busy_timeout_ms, wal=wal)
    conn.executescript(SCHEMA)
    set_meta(conn, "schema_version", str(SCHEMA_VERSION))
    set_meta(conn, "extractor_version", str(extract.EXTRACTOR_VERSION))
    set_meta(conn, "built_at", iso_now())
    return conn


def iso_now() -> str:
    """Now as ISO-8601 UTC, second resolution."""
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def get_meta(conn: sqlite3.Connection, key: str) -> str | None:
    """One meta value, None when absent."""
    row = conn.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
    return None if row is None else row[0]


def set_meta(conn: sqlite3.Connection, key: str, value: str) -> None:
    """Upsert one meta value."""
    conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", (key, value))


def version_problem(conn: sqlite3.Connection) -> str | None:
    """``schema`` or ``extractor`` when the open catalog was built by other code than this one; else None."""
    if get_meta(conn, "schema_version") != str(SCHEMA_VERSION):
        return "schema"
    if get_meta(conn, "extractor_version") != str(extract.EXTRACTOR_VERSION):
        return "extractor"
    return None


def stale_reason(path: Path) -> str | None:
    """Why the catalog at ``path`` must be rebuilt (missing, unreadable, schema, extractor); None when current."""
    if not path.exists():
        return "missing"
    try:
        conn = connect(path, wal=False)
        try:
            return version_problem(conn)
        finally:
            conn.close()
    except sqlite3.DatabaseError:
        return "unreadable"
