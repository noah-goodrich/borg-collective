"""Catalog sync (past-session recall, R2a): keep ``recall.db`` current with the transcript archive.

Entry points: ``sync()`` (a bounded top-up, what a ``borg recall`` call runs before it queries), ``rebuild()`` (a full
rebuild into a temp file, renamed into place) and ``python3 -m borg_core.recall.sync`` (what the R1 archive hook runs,
detached, after the sweep). The design is docs/plans/directives/2026-12-10-past-session-recall-catalog.md, "Sync".

    discover  stat every known directory, list only those whose mtime moved since the last sync (``meta.dir_mtimes``)
    check     stat files marked hot (mtime within 48 h, or never finished) plus new ones; ``detached`` stats every file
    per file  same inode, size, mtime -> skip; grew with a matching tail fingerprint -> APPEND from ``indexed_bytes``;
              shrank or tail mismatch -> REWRITE (delete the file's rows, re-extract), detached only: the query path
              names the file in ``SyncResult.stale_paths`` and leaves it
    stop      at the deadline, between 200-row chunks, at a line boundary; ``files_pending`` counts what is left

A trailing line without a newline is never indexed; ``indexed_bytes`` stops before it. KNOWN LIMITS: a row is stored
once per ``(uuid, part)``, so when a resumed session's copy of a line was skipped as a duplicate and the original file
is later purged or rewritten, that line leaves the catalog until its copy is rewritten; and an append made only of
skipped line types (tool results) trips ``zero_yield`` once, which the next sync that extracts a row clears. The result
record is
``SyncResult``: ``events`` carries one ``{"event": "rewrite", ...}`` per rewrite and one ``{"event": "rebuild", ...}``
per rebuild, so the CALLER logs them (R2b); this module writes no usage log.
"""

from __future__ import annotations

import fcntl
import hashlib
import json
import os
import sqlite3
import sys
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import NamedTuple

from borg_core.recall import archive, catalog, extract

# JUSTIFICATION: sqlite3 connections, files and Paths are stdlib handles opened here, not cross-layer reach
# pylint: disable=clean-arch-demeter
# JUSTIFICATION: SyncResult is a flat result record; chunk helpers pass state explicitly, a bundle would rename it
# pylint: disable=too-many-instance-attributes,too-many-arguments,too-many-positional-arguments

SYNC_DEADLINE_S = 0.5
QUERY_BUSY_MS = 100
DETACHED_BUSY_MS = 5000
HOT_WINDOW_NS = 48 * 3600 * 10**9
CHUNK_ROWS = 200
TAIL_BYTES = 256
DF_REBUILD_FRACTION = 0.05
META_REFRESH_S = 300
_EMPTY_TAIL = hashlib.sha1(b"", usedforsecurity=False).hexdigest()

Extractor = Callable[[bytes], list[extract.Row]]


@dataclass
class SyncResult:
    """What one sync or rebuild did. ``needs_rebuild`` is a reason (missing, unreadable, schema, extractor) or None."""

    needs_rebuild: str | None = None
    skipped_locked: bool = False
    deadline_hit: bool = False
    files_changed: int = 0
    files_pending: int = 0
    stale_paths: list[str] = field(default_factory=list)
    rows_added: int = 0
    rows_extracted: int = 0
    bytes_parsed: int = 0
    zero_yield: bool = False
    term_df_rebuilt: bool = False
    events: list[dict[str, str]] = field(default_factory=list)


class _Locked(Exception):
    """Another process holds the write lock past the busy timeout."""


class _FileRow(NamedTuple):
    id: int
    inode: int | None
    indexed_bytes: int
    tail_hash: str


@dataclass
class _Ctx:
    """Everything one run shares: the connection, the archive root, the knobs and the result being filled."""

    conn: sqlite3.Connection
    root: Path
    res: SyncResult
    detached: bool
    deadline_at: float | None
    exclude: str | None
    extract_fn: Extractor

    def expired(self) -> bool:
        """True once the sync deadline has passed (never, when there is none)."""
        return self.deadline_at is not None and time.monotonic() > self.deadline_at


# ── directory discovery ──────────────────────────────────────────────────────────────────────────


def _load_dirs(conn: sqlite3.Connection) -> dict[str, int]:
    try:
        raw = json.loads(catalog.get_meta(conn, "dir_mtimes") or "{}")
    except ValueError:
        return {}
    return {k: v for k, v in raw.items() if isinstance(k, str) and isinstance(v, int)} if isinstance(raw, dict) else {}


def is_archive_name(name: str) -> bool:
    """``<source name>@<inode>``: an archive link, not a temp name or a sidecar like ``.last-sweep.json``."""
    source, sep, inode = name.rpartition("@")
    return bool(sep) and inode.isdigit() and archive.is_transcript(source)


def _list_dir(root: Path, rel: str, state: dict[str, int], found: list[str]) -> list[str]:
    """List one directory: record its mtime (taken before the listing), collect transcripts, return new subdirs."""
    full = root / rel if rel else root
    state[rel] = os.stat(full).st_mtime_ns
    new_dirs: list[str] = []
    with os.scandir(full) as entries:
        for entry in entries:
            child = f"{rel}/{entry.name}" if rel else entry.name
            if entry.is_dir(follow_symlinks=False):
                if child not in state:
                    new_dirs.append(child)
            elif is_archive_name(entry.name):
                found.append(child)
    return new_dirs


def discover(root: Path, dirs: dict[str, int]) -> tuple[dict[str, int], list[str]]:
    """Stat every known directory (and the root), list only those whose mtime moved.

    Returns (the new directory state, the transcripts found in the directories that were listed). A directory seen for
    the first time is listed in the same pass. A vanished directory leaves the state.
    """
    state = dict(dirs)
    found: list[str] = []
    todo: list[str] = []
    for rel in sorted({"", *dirs}):
        try:
            mtime = os.stat(root / rel if rel else root).st_mtime_ns
        except OSError:
            state.pop(rel, None)
            continue
        if mtime != dirs.get(rel):
            todo.append(rel)
    while todo:
        rel = todo.pop()
        try:
            todo.extend(_list_dir(root, rel, state, found))
        except OSError:
            state.pop(rel, None)
    return state, found


# ── per-file indexing ────────────────────────────────────────────────────────────────────────────


def _tail_hash(fd: int, end: int) -> str:
    start = max(0, end - TAIL_BYTES)
    return hashlib.sha1(os.pread(fd, end - start, start) if end > start else b"", usedforsecurity=False).hexdigest()


def _begin(conn: sqlite3.Connection) -> None:
    try:
        conn.execute("BEGIN IMMEDIATE")
    except sqlite3.OperationalError as exc:
        raise _Locked from exc


def _rollback_quietly(conn: sqlite3.Connection) -> None:
    if conn.in_transaction:
        conn.execute("ROLLBACK")


def _file_identity(rel: str) -> tuple[str, str, str | None]:
    """(project, session, parent_session) from an archive name: <project>/<session>.jsonl@<inode> or a subagent file."""
    parts = Path(rel).parts
    parent = parts[1] if len(parts) > 2 else None
    return parts[0], parts[-1].split(".jsonl", 1)[0], parent


def _remove_files(conn: sqlite3.Connection, rels: list[str]) -> None:
    for rel in rels:
        row = conn.execute("SELECT id FROM files WHERE path = ?", (rel,)).fetchone()
        if row:
            conn.execute("DELETE FROM records WHERE file_id = ?", (row[0],))
            conn.execute("DELETE FROM meta WHERE key = ?", (f"lines:{row[0]}",))
            conn.execute("DELETE FROM files WHERE id = ?", (row[0],))


def _add_files(conn: sqlite3.Connection, rels: list[str]) -> None:
    """Register new files unprocessed (stat columns NULL), so a deadline stop cannot lose a discovered file."""
    for rel in rels:
        project, session, parent = _file_identity(rel)
        conn.execute(
            "INSERT OR IGNORE INTO files(path, project, session, parent_session, indexed_bytes, tail_hash)"
            " VALUES (?, ?, ?, ?, 0, ?)",
            (rel, project, session, parent, _EMPTY_TAIL),
        )


def _flush(ctx: _Ctx, fid: int, batch: list[tuple], fd: int, offset: int, lineno: int, final: os.stat_result | None):
    """Commit one chunk. A non-final chunk clears ``mtime_ns`` so an interrupted file is rechecked next sync."""
    _begin(ctx.conn)
    try:
        cur = ctx.conn.executemany(
            "INSERT OR IGNORE INTO records(file_id, line, part, ts, role, uuid, body) VALUES (?, ?, ?, ?, ?, ?, ?)",
            batch,
        )
        ctx.res.rows_added += max(cur.rowcount, 0)
        tail = _tail_hash(fd, offset)
        if final is None:
            ctx.conn.execute(
                "UPDATE files SET indexed_bytes = ?, tail_hash = ?, mtime_ns = NULL WHERE id = ?", (offset, tail, fid)
            )
        else:
            ctx.conn.execute(
                "UPDATE files SET inode = ?, size = ?, mtime_ns = ?, indexed_bytes = ?, tail_hash = ? WHERE id = ?",
                (final.st_ino, final.st_size, final.st_mtime_ns, offset, tail, fid),
            )
        catalog.set_meta(ctx.conn, f"lines:{fid}", str(lineno))
        ctx.conn.execute("COMMIT")
    except BaseException:
        _rollback_quietly(ctx.conn)
        raise


def _rewrite_reason(row: _FileRow, st: os.stat_result, fd: int) -> str | None:
    if row.inode is not None and row.inode != st.st_ino:
        return "inode"
    if st.st_size < row.indexed_bytes:
        return "shrank"
    if _tail_hash(fd, row.indexed_bytes) != row.tail_hash:
        return "tail_mismatch"
    return None


def _reset_file(ctx: _Ctx, rel: str, fid: int, reason: str) -> None:
    _begin(ctx.conn)
    try:
        ctx.conn.execute("DELETE FROM records WHERE file_id = ?", (fid,))
        ctx.conn.execute(
            "UPDATE files SET indexed_bytes = 0, tail_hash = ?, mtime_ns = NULL WHERE id = ?", (_EMPTY_TAIL, fid)
        )
        catalog.set_meta(ctx.conn, f"lines:{fid}", "0")
        ctx.conn.execute("COMMIT")
    except BaseException:
        _rollback_quietly(ctx.conn)
        raise
    ctx.res.events.append({"event": "rewrite", "path": rel, "reason": reason})


def _parse_from(ctx: _Ctx, f, fid: int, start: int, lineno: int, st: os.stat_result) -> bool:
    """Parse complete lines from ``start``, flushing every CHUNK_ROWS rows. False when the deadline stopped it."""
    f.seek(start)
    offset = start
    batch: list[tuple] = []
    while True:
        line = f.readline()
        if not line.endswith(b"\n"):
            break
        offset += len(line)
        lineno += 1
        ctx.res.bytes_parsed += len(line)
        rows = ctx.extract_fn(line) if line.strip() else []
        ctx.res.rows_extracted += len(rows)
        batch.extend((fid, lineno, r.part, r.ts, r.role, r.uuid, r.body) for r in rows)
        if len(batch) >= CHUNK_ROWS:
            _flush(ctx, fid, batch, f.fileno(), offset, lineno, None)
            batch = []
            if ctx.expired():
                return False
    _flush(ctx, fid, batch, f.fileno(), offset, lineno, st)
    return True


def _index_file(ctx: _Ctx, rel: str) -> bool:
    """Bring one file up to date. False when the deadline stopped it (or the query path left it stale)."""
    row = ctx.conn.execute("SELECT id, inode, indexed_bytes, tail_hash FROM files WHERE path = ?", (rel,)).fetchone()
    if row is None:
        return True
    row = _FileRow(*row)
    try:
        # JUSTIFICATION: the handle is closed by the with block below; the open sits in a try to catch a vanished file
        f = open(ctx.root / rel, "rb")  # pylint: disable=consider-using-with
    except OSError:
        return True
    with f:
        st = os.fstat(f.fileno())
        reason = _rewrite_reason(row, st, f.fileno())
        start = row.indexed_bytes
        if reason is not None:
            if not ctx.detached:
                ctx.res.stale_paths.append(rel)
                return True
            _reset_file(ctx, rel, row.id, reason)
            start = 0
        lineno = int(catalog.get_meta(ctx.conn, f"lines:{row.id}") or 0) if start else 0
        ctx.res.files_changed += 1
        return _parse_from(ctx, f, row.id, start, lineno, st)


# ── the run ──────────────────────────────────────────────────────────────────────────────────────


def _known_files(conn: sqlite3.Connection) -> dict[str, tuple[int | None, int | None, int | None]]:
    rows = conn.execute("SELECT path, inode, size, mtime_ns FROM files").fetchall()
    return {path: (inode, size, mtime) for path, inode, size, mtime in rows}


def _plan(ctx: _Ctx, known: dict, found: list[str], now_ns: int) -> tuple[list[str], list[str], list[str]]:
    """(files to remove, files to register, files to index in mtime order) from the known set and the discovery."""
    tombstones = archive.read_tombstones(ctx.root)
    cutoff = now_ns - HOT_WINDOW_NS
    hot = set(known) if ctx.detached else {p for p, (_i, _s, m) in known.items() if m is None or m >= cutoff}
    gone: list[str] = []
    work: list[tuple[int, str]] = []
    for rel in sorted(hot | set(found)):
        try:
            st = None if archive.is_purged(Path(rel), tombstones) else os.stat(ctx.root / rel)
        except OSError:
            st = None
        if st is None:
            if rel in known:
                gone.append(rel)
        elif known.get(rel) != (st.st_ino, st.st_size, st.st_mtime_ns):
            work.append((st.st_mtime_ns, rel))
    work.sort()
    return gone, [rel for _m, rel in work if rel not in known], [rel for _m, rel in work]


def rebuild_term_df(conn: sqlite3.Connection) -> None:
    """Rewrite term_df from the FTS5 vocabulary (one scan, 0.05 s at today's volume)."""
    conn.execute("DROP TABLE IF EXISTS temp.records_vocab")
    conn.execute("CREATE VIRTUAL TABLE temp.records_vocab USING fts5vocab(main, records_fts, 'row')")
    conn.execute("DELETE FROM term_df")
    conn.execute("INSERT INTO term_df(term, df) SELECT term, doc FROM temp.records_vocab")
    conn.execute("DROP TABLE temp.records_vocab")


def _maintain_term_df(conn: sqlite3.Connection, res: SyncResult) -> None:
    """Rebuild term_df when it was never built or the record count moved more than 5% since the last build."""
    count = conn.execute("SELECT count(*) FROM records").fetchone()[0]
    last = int(catalog.get_meta(conn, "term_df_rows") or -1)
    if not (last < 0 or abs(count - last) > DF_REBUILD_FRACTION * max(last, 1)):
        return
    rebuild_term_df(conn)
    catalog.set_meta(conn, "term_df_rows", str(count))
    res.term_df_rebuilt = True


def _write_meta(ctx: _Ctx, changed: bool) -> None:
    """Final write: term_df, ``rows_extracted``, ``zero_yield`` and (unless zero-yield) ``last_sync_ok``."""
    res, conn = ctx.res, ctx.conn
    res.zero_yield = res.bytes_parsed > 0 and res.rows_extracted == 0
    last_ok = float(catalog.get_meta(conn, "last_sync_ok_epoch") or 0)
    if not (changed or time.time() - last_ok > META_REFRESH_S):
        return
    _begin(conn)
    try:
        if changed:
            _maintain_term_df(conn, res)
        catalog.set_meta(conn, "rows_extracted", str(res.rows_extracted))
        if res.bytes_parsed > 0:
            # Only a sync that read bytes can set or clear the alarm; a no-op sync leaves it as it was.
            catalog.set_meta(conn, "zero_yield", "1" if res.zero_yield else "0")
        if not res.zero_yield:
            catalog.set_meta(conn, "last_sync_ok", catalog.iso_now())
            catalog.set_meta(conn, "last_sync_ok_epoch", str(time.time()))
        conn.execute("COMMIT")
    except BaseException:
        _rollback_quietly(conn)
        raise


def _apply_plan(ctx: _Ctx, gone: list[str], new: list[str], dirs: dict[str, int], dirs_moved: bool) -> None:
    """Phase 1, one transaction: drop vanished files, register new ones, save the directory state with them."""
    if not (gone or new or dirs_moved):
        return
    _begin(ctx.conn)
    try:
        _remove_files(ctx.conn, gone)
        _add_files(ctx.conn, new)
        if dirs_moved:
            catalog.set_meta(ctx.conn, "dir_mtimes", json.dumps(dirs))
        ctx.conn.execute("COMMIT")
    except BaseException:
        _rollback_quietly(ctx.conn)
        raise


def _run(ctx: _Ctx, now_ns: int) -> None:
    conn = ctx.conn
    old_dirs = _load_dirs(conn)
    dirs, found = discover(ctx.root, old_dirs)
    known = _known_files(conn)
    gone, new, work = _plan(ctx, known, found, now_ns)
    _apply_plan(ctx, gone, new, dirs, dirs != old_dirs)
    work = [rel for rel in work if ctx.exclude is None or ctx.exclude not in _file_identity(rel)[1:]]
    for i, rel in enumerate(work):
        if ctx.expired() or not _index_file(ctx, rel):
            ctx.res.deadline_hit = ctx.res.deadline_hit or ctx.expired()
            ctx.res.files_pending = len(work) - i
            break
    _write_meta(ctx, bool(gone or ctx.res.rows_added or ctx.res.events or ctx.res.files_changed))
    ctx.res.files_changed += len(gone)


def sync(
    *,
    archive_root: Path | None = None,
    db: Path | None = None,
    detached: bool = False,
    deadline_s: float | None = SYNC_DEADLINE_S,
    exclude_session: str | None = None,
    extract_fn: Extractor = extract.extract_line,
    now_ns: int | None = None,
) -> SyncResult:
    """Top up the catalog from the archive and return what happened.

    ``detached`` is the hook's mode: it stats every known file and is the only mode that rewrites a changed file; the
    query path (``detached=False``) checks only hot files and lists a file that needs a rewrite in ``stale_paths``.
    ``deadline_s=None`` removes the deadline. A catalog that is missing or built by other code is not touched:
    ``needs_rebuild`` carries the reason and the caller starts ``rebuild()`` detached. A write lock held by another
    process past the busy timeout gives ``skipped_locked`` (the caller answers from the current snapshot).
    """
    db = db if db is not None else catalog.db_path()
    res = SyncResult()
    if not db.exists():
        res.needs_rebuild = "missing"
        return res
    conn = None
    try:
        conn = catalog.connect(db, busy_timeout_ms=DETACHED_BUSY_MS if detached else QUERY_BUSY_MS)
        res.needs_rebuild = catalog.version_problem(conn)
    except sqlite3.OperationalError as exc:
        busy = "locked" in str(exc) or "busy" in str(exc)
        res.skipped_locked, res.needs_rebuild = busy, None if busy else "unreadable"
    except sqlite3.DatabaseError:
        res.needs_rebuild = "unreadable"
    if conn is None or res.needs_rebuild or res.skipped_locked:
        if conn is not None:
            conn.close()
        return res
    root = archive_root if archive_root is not None else archive.archive_dir()
    deadline_at = None if deadline_s is None else time.monotonic() + deadline_s
    try:
        _run(_Ctx(conn, root, res, detached, deadline_at, exclude_session, extract_fn), now_ns or time.time_ns())
    except _Locked:
        res.skipped_locked = True
    finally:
        conn.close()
    return res


def rebuild(
    *,
    archive_root: Path | None = None,
    db: Path | None = None,
    reason: str | None = None,
    extract_fn: Extractor = extract.extract_line,
) -> SyncResult:
    """Build the catalog from scratch into a temp file under a lock, then rename it over ``db``.

    Files are indexed in mtime order, so rowid order is time order. Until the rename, readers keep the old file (or find
    none). ``skipped_locked`` means another rebuild holds the lock. The result's ``events`` carries one ``rebuild``
    event naming the reason (the stale reason when ``reason`` is None, else ``forced``).
    """
    db = db if db is not None else catalog.db_path()
    root = archive_root if archive_root is not None else archive.archive_dir()
    reason = reason or catalog.stale_reason(db) or "forced"
    db.parent.mkdir(parents=True, exist_ok=True)
    with open(db.with_name(db.name + ".lock"), "w", encoding="utf-8") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return SyncResult(skipped_locked=True)
        for stale in db.parent.glob(f"{db.name}.building-*"):
            stale.unlink(missing_ok=True)
        tmp = db.with_name(f"{db.name}.building-{os.getpid()}")
        res = SyncResult()
        try:
            conn = catalog.create(tmp, busy_timeout_ms=DETACHED_BUSY_MS, wal=False)
            try:
                ctx = _Ctx(conn, root, res, True, None, None, extract_fn)
                _run(ctx, time.time_ns())
                conn.execute("PRAGMA journal_mode=WAL")
            finally:
                conn.close()
            for suffix in ("-wal", "-shm"):
                Path(str(db) + suffix).unlink(missing_ok=True)
            os.replace(tmp, db)
        finally:
            for leftover in db.parent.glob(f"{db.name}.building-*"):
                leftover.unlink(missing_ok=True)
    res.events.append({"event": "rebuild", "reason": reason})
    return res


def _summary(res: SyncResult) -> str:
    if res.skipped_locked:
        return "skipped: another rebuild or writer holds the lock"
    head = f"rebuilt ({res.events[-1]['reason']}); " if any(e["event"] == "rebuild" for e in res.events) else ""
    rewrites = sum(1 for e in res.events if e["event"] == "rewrite")
    return f"{head}{res.rows_added} rows added from {res.files_changed} files, {rewrites} rewrites"


def main(argv: list[str] | None = None) -> int:
    """CLI, run detached by the archive hook. Rebuilds when the catalog is missing or stale, else a full detached sync.

    ``--rebuild`` forces a rebuild; ``--quiet`` drops the success line, so a hook log only ever holds errors. A
    zero-row extraction from new bytes is a failure (exit 1, message on stderr): the signature of format drift.
    """
    args = list(sys.argv[1:] if argv is None else argv)
    quiet = "--quiet" in args
    if [a for a in args if a not in ("--quiet", "--rebuild")]:
        print("usage: python3 -m borg_core.recall.sync [--quiet] [--rebuild]", file=sys.stderr)
        return 2
    if not archive.enabled():
        return 0
    try:
        stale = catalog.stale_reason(catalog.db_path())
        if stale or "--rebuild" in args:
            res = rebuild(reason=stale or "forced")
        else:
            res = sync(detached=True, deadline_s=None)
    except (OSError, sqlite3.Error) as exc:
        print(f"borg recall sync: {exc}", file=sys.stderr)
        return 1
    if res.zero_yield:
        print(f"borg recall sync: read {res.bytes_parsed} bytes and extracted no rows", file=sys.stderr)
        return 1
    if not quiet:
        print(_summary(res))
    return 0


if __name__ == "__main__":
    sys.exit(main())
