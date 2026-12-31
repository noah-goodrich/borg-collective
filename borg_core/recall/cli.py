"""``borg recall`` (past-session recall, R2b): the query CLI and its usage logging.

    borg recall <terms> [--since D] [--until D] [--repo R] [--role user|assistant|tool] [--raw]
    borg recall show <pointer> [--context N]
    borg recall rebuild [--quiet]
    borg recall stats [--weeks N]
    borg recall reviewed
    borg recall bench [--scale N]

A call is: sync (bounded top-up, ``sync.sync``), query (``query.search``), then log. The sync and query modules write no
usage log; this module does, through ``usage``: ``query``, ``show`` and ``refused`` events, ``zero_hit`` and
``reworded`` misses, and every entry of ``SyncResult.events`` (``rewrite``, ``rebuild``). A missing or outdated catalog
is never built on the query path: the call prints the ``rg`` recipe, says the catalog is building and spawns
``rebuild`` detached. The design is docs/plans/directives/2026-12-10-past-session-recall-catalog.md.
"""

from __future__ import annotations

import argparse
import os
import sqlite3
import shlex
import statistics
import subprocess
import sys
import time
import uuid
from pathlib import Path
from typing import Any

from borg_core.recall import archive, catalog, extract, health, query, sync, usage

# JUSTIFICATION: sqlite3 connections and subprocess handles are stdlib objects this module opened itself
# pylint: disable=clean-arch-demeter
# JUSTIFICATION: run_query takes the CLI's filter flags as keyword arguments; bench rows are flat records
# pylint: disable=too-many-arguments,too-many-positional-arguments,too-many-locals

USAGE = "usage: borg recall <terms> | show <pointer> | rebuild | stats | reviewed | bench"
SUBCOMMANDS = ("show", "rebuild", "stats", "reviewed", "bench")
BENCH_NAME = "recall-bench.db"
BENCH_RUNS = 5
QUERY_BOUND_MS = 250.0
WINDOW_BOUND_MS = 150.0
REFUSAL_BOUND_MS = 5.0
STATIC_BENCH_QUERIES = ("cleanupPeriodDays", "cairn decommission", "borg retire", "pr merge", "california collect")


class _Fail(Exception):
    """A user-facing failure: the message goes to stderr and the exit code is 1."""


# ── helpers ──────────────────────────────────────────────────────────────────────────────────────


def _caller() -> str:
    """The calling session id, or an empty string when the environment does not name one."""
    session = usage.resolve_session()
    return "" if session == "unknown" else session


def spawn_rebuild() -> None:
    """Start ``borg recall rebuild`` detached; the call that found no usable catalog does not wait for it."""
    root = Path(__file__).resolve().parents[2]
    path = f"{root}{os.pathsep}{os.environ.get('PYTHONPATH', '')}"
    env = {**os.environ, "PYTHONSAFEPATH": "1", "PYTHONPATH": path}
    try:
        # JUSTIFICATION: the child is detached on purpose (start_new_session); nothing waits on it
        subprocess.Popen(  # pylint: disable=consider-using-with
            [sys.executable, "-m", "borg_core.recall.cli", "rebuild", "--quiet"],
            cwd=root,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        pass


def _log_sync_events(res: sync.SyncResult, session: str) -> None:
    for event in res.events:
        fields: dict[str, Any] = {k: v for k, v in event.items() if k != "event"}
        usage.log_event(event["event"], session_id=session or None, **fields)


def _building_text(terms: str) -> str:
    recipe = f"rg -l -F {shlex.quote(terms)} {shlex.quote(str(archive.archive_dir()))}"
    return (
        "recall: the catalog is building (missing or built by older code); try again in a minute.\n"
        f"meanwhile, the manual route: {recipe}"
    )


def _previous_query(session: str, now: float) -> dict | None:
    """The session's last event when it was a query within the reformulation window (no ``show`` since), else None."""
    if not session:
        return None
    mine = [e for e in usage.read_events() if e.get("session_id") == session]
    if not mine or mine[-1]["ev"] not in ("query", "refused"):
        return None
    when = usage.epoch(mine[-1].get("ts"))
    return mine[-1] if when is not None and now - when <= usage.REFORMULATION_SECONDS else None


def _is_rewording(previous: dict, terms: str) -> bool:
    """A different query after one that listed hits counts only when it shares a term with it.

    Two unrelated questions asked back to back (one call, two ``borg recall`` runs) are not a rewording; the
    earlier one answered, or was never about this. A previous query with no hits is a rewording whatever follows.
    """
    before = str(previous.get("q", ""))
    if usage.normalize_terms(before) == usage.normalize_terms(terms):
        return False
    if previous.get("ev") == "query" and previous.get("hits"):
        return bool(set(before.lower().split()) & set(terms.lower().split()))
    return True


def _source_of(pointer: str, session: str) -> dict[str, Any]:
    """``from_call`` and ``rank`` when this session's latest listing of ``pointer`` was a query card."""
    if not session:
        return {}
    for event in reversed([e for e in usage.read_events() if e.get("session_id") == session and e["ev"] == "query"]):
        hits = event.get("hits") or []
        if pointer in hits:
            return {"from_call": event.get("call"), "rank": hits.index(pointer) + 1}
    return {}


def _open_catalog(db: Path) -> sqlite3.Connection:
    return catalog.connect(db, busy_timeout_ms=sync.QUERY_BUSY_MS)


# ── query ────────────────────────────────────────────────────────────────────────────────────────


def run_query(
    terms: str,
    *,
    since: str = "",
    until: str = "",
    repo: str = "",
    role: str = "",
    raw: bool = False,
    sync_deadline_s: float = sync.SYNC_DEADLINE_S,
) -> str:
    """One ``borg recall <terms>`` call: top up the catalog, search, log, return the cards."""
    started = time.perf_counter()
    session = _caller()
    res = sync.sync(exclude_session=session or None, deadline_s=sync_deadline_s)
    _log_sync_events(res, session)
    if res.needs_rebuild:
        spawn_rebuild()
        return _building_text(terms)
    synced = time.perf_counter()
    previous = _previous_query(session, time.time())
    conn = _open_catalog(catalog.db_path())
    try:
        result = query.search(
            conn,
            terms,
            session=session,
            since=since,
            until=until,
            repo=repo,
            role=role,
            raw=raw,
            stale_paths=res.stale_paths,
            files_pending=res.files_pending,
        )
    finally:
        conn.close()
    done = time.perf_counter()
    ms = {"sync": round((synced - started) * 1000), "query": round((done - synced) * 1000)}
    ms["total"] = ms["sync"] + ms["query"]
    _log_query(terms, result, ms, previous, session, {"since": since, "until": until, "repo": repo, "role": role})
    if result.path != "refused" and not result.hits and not result.matches:
        return f'recall: no matches for "{terms}"; try other words, or --since to widen the date range'
    return query.render(result, terms, done - started)


def _log_query(
    terms: str,
    result: query.QueryResult,
    ms: dict[str, int],
    previous: dict | None,
    session: str,
    filters: dict[str, str],
) -> None:
    ident = {"session_id": session or None, "cwd": os.getcwd()}
    if result.path == "refused":
        usage.log_event(
            "refused", session_id=session or None, q=terms, matches=result.matches, term=result.refused_term
        )
    else:
        usage.log_event(
            "query",
            session_id=session or None,
            call="q" + uuid.uuid4().hex[:5],
            q=terms,
            repo=filters["repo"],
            filters={k: v for k, v in filters.items() if v},
            matches=result.matches,
            relaxed=result.relaxed,
            deadline=result.deadline,
            window=result.path == "window",
            hits=[h.pointer for h in result.hits],
            ms=ms,
            index={
                "rows": result.rows,
                "stale_files": result.stale_files,
                "pending_files": result.files_pending,
                "xv": extract.EXTRACTOR_VERSION,
            },
        )
        if not result.matches and not result.hits:
            usage.log_zero_hit(terms, **ident)
    if previous is not None and _is_rewording(previous, terms):
        usage.log_reworded(terms, **ident)


# ── show, rebuild ────────────────────────────────────────────────────────────────────────────────


def run_show(pointer: str, context: int | None = None) -> str:
    """One ``borg recall show <pointer>`` call, logged as a ``show`` event."""
    session = _caller()
    db = catalog.db_path()
    if catalog.stale_reason(db):
        spawn_rebuild()
        return _building_text(pointer)
    conn = _open_catalog(db)
    try:
        text = query.show(conn, pointer, context)
    finally:
        conn.close()
    usage.log_event("show", session_id=session or None, pointer=pointer, **_source_of(pointer, session))
    return text


def run_rebuild() -> str:
    """``borg recall rebuild``: a full rebuild now, with its ``rebuild`` and ``rewrite`` events logged."""
    res = sync.rebuild()
    _log_sync_events(res, _caller())
    if res.skipped_locked:
        return "recall: another rebuild holds the lock; nothing done"
    return f"recall: rebuilt the catalog: {res.rows_added} rows from {res.files_changed} files"


# ── bench ────────────────────────────────────────────────────────────────────────────────────────


def _scaled_copy(db: Path, scale: int) -> Path:
    """Copy the real catalog and repeat its records ``scale`` times in all (the directive's copy-the-rows method)."""
    dest = db.with_name(BENCH_NAME)
    for stale in db.parent.glob(f"{BENCH_NAME}*"):
        stale.unlink(missing_ok=True)
    src = catalog.connect(db)
    dst = sqlite3.connect(dest, isolation_level=None)
    try:
        src.backup(dst)
        dst.execute("PRAGMA journal_mode=WAL")
        top = dst.execute("SELECT COALESCE(max(id), 0) FROM records").fetchone()[0]
        dst.execute("BEGIN")
        for _ in range(scale - 1):
            dst.execute(
                "INSERT INTO records(file_id, line, part, ts, role, uuid, body)"
                " SELECT file_id, line, part, ts, role, NULL, body FROM records WHERE id <= ?",
                (top,),
            )
        sync.rebuild_term_df(dst)
        count = dst.execute("SELECT count(*) FROM records").fetchone()[0]
        catalog.set_meta(dst, "term_df_rows", str(count))
        dst.execute("COMMIT")
    finally:
        src.close()
        dst.close()
    return dest


def _bench_queries(conn: sqlite3.Connection) -> list[str]:
    """Queries that exist in any corpus (the most common terms, a rare one) plus the directive's own examples."""
    top = [r[0] for r in conn.execute("SELECT term FROM term_df ORDER BY df DESC, term LIMIT 2")]
    rare = conn.execute("SELECT term FROM term_df WHERE df BETWEEN 5 AND 50 ORDER BY df DESC, term LIMIT 1").fetchone()
    queries = list(STATIC_BENCH_QUERIES)
    if top:
        queries.append(top[0])
    if len(top) == 2:
        queries.append(" ".join(sorted(top)))
    if rare and top:
        queries += [rare[0], f"{rare[0]} {top[0]}"]
    return list(dict.fromkeys(queries))


def _timed(db: Path, terms: str, **kwargs: float) -> tuple[query.QueryResult, float]:
    """One search on a fresh connection, in milliseconds."""
    conn = catalog.connect(db)
    try:
        start = time.perf_counter()
        result = query.search(conn, terms, **kwargs)  # type: ignore[arg-type]
        return result, (time.perf_counter() - start) * 1000
    finally:
        conn.close()


def _bench_row(db: Path, terms: str) -> tuple[str, bool]:
    result, first = _timed(db, terms)
    warm = [_timed(db, terms)[1] for _ in range(BENCH_RUNS)]
    median = statistics.median(warm)
    if result.path == "refused":
        bound, ok = f"{REFUSAL_BOUND_MS:.0f} ms", first <= REFUSAL_BOUND_MS
    elif result.deadline:
        bound, ok = f"{QUERY_BOUND_MS:.0f}+{WINDOW_BOUND_MS:.0f} ms", first <= QUERY_BOUND_MS + WINDOW_BOUND_MS * 1.2
    else:
        bound, ok = f"{QUERY_BOUND_MS:.0f} ms", first <= QUERY_BOUND_MS
    flag = "ok" if ok else "OVER"
    return f"{terms[:26]:<26} {result.path:<8} {result.matches:>8} {first:>9.2f} {median:>9.2f}  {bound:>10} {flag}", ok


def _window_row(db: Path, terms: str) -> tuple[str, bool]:
    result, ms = _timed(db, terms, query_deadline_s=0.0, progress_every=1)
    ok = result.path in ("window", "newest") and ms <= WINDOW_BOUND_MS * 1.5
    label = f"window retry ({terms[:12]})"
    return (
        f"{label:<26} {result.path:<8} {result.matches:>8} {ms:>9.2f} {'':>9}  {f'{WINDOW_BOUND_MS:.0f} ms':>10}"
        f" {'ok' if ok else 'OVER'}",
        ok,
    )


def run_bench(scale: int) -> str:
    """``borg recall bench --scale N``: the directive's performance table, on a scaled copy of the real catalog."""
    db = catalog.db_path()
    if not db.exists():
        raise _Fail("no catalog to bench: run `borg recall rebuild` first")
    bench = _scaled_copy(db, scale)
    try:
        conn = catalog.connect(bench)
        try:
            rows = conn.execute("SELECT count(*) FROM records").fetchone()[0]
            queries = _bench_queries(conn)
        finally:
            conn.close()
        size_mb = bench.stat().st_size / 1e6
        lines = [
            f"recall bench: scale {scale} ({rows} rows, {size_mb:.1f} MB; first query on a fresh connection)",
            f"{'query':<26} {'path':<8} {'matches':>8} {'first ms':>9} {'median ms':>9}  {'bound':>10}",
        ]
        flags: list[bool] = []
        for terms in queries:
            line, ok = _bench_row(bench, terms)
            lines.append(line)
            flags.append(ok)
        multi = [q for q in queries if " " in q]
        if multi:
            line, ok = _window_row(bench, multi[-1])
            lines.append(line)
            flags.append(ok)
        lines.append(f"all within bound: {'yes' if all(flags) else 'NO'}")
        return "\n".join(lines)
    finally:
        for leftover in bench.parent.glob(f"{BENCH_NAME}*"):
            leftover.unlink(missing_ok=True)


# ── argv ─────────────────────────────────────────────────────────────────────────────────────────


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="borg recall", add_help=True)
    sub = parser.add_subparsers(dest="cmd")
    show = sub.add_parser("show", help="print one record by pointer")
    show.add_argument("pointer")
    show.add_argument("--context", type=int, default=None)
    rebuild = sub.add_parser("rebuild", help="rebuild the catalog from the archive")
    rebuild.add_argument("--quiet", action="store_true")
    stats = sub.add_parser("stats", help="usage metrics")
    stats.add_argument("--weeks", type=int, default=4)
    sub.add_parser("reviewed", help="mark the day-7 data review done (clears the briefing line)")
    bench = sub.add_parser("bench", help="time the query paths on a scaled copy of the catalog")
    bench.add_argument("--scale", type=int, default=1)
    return parser


def _query_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="borg recall", description="search past sessions")
    parser.add_argument("terms", nargs="*")
    parser.add_argument("--since", default="")
    parser.add_argument("--until", default="")
    parser.add_argument("--repo", default="")
    parser.add_argument("--role", choices=["user", "assistant", "tool"], default="")
    parser.add_argument("--raw", action="store_true")
    return parser


def _dispatch(args: argparse.Namespace) -> str:
    if args.cmd == "show":
        return run_show(args.pointer, args.context)
    if args.cmd == "rebuild":
        text = run_rebuild()
        return "" if args.quiet else text
    if args.cmd == "stats":
        if args.weeks < 1:
            raise _Fail("--weeks must be at least 1")
        return usage.stats_text(args.weeks)
    if args.cmd == "reviewed":
        return health.mark_reviewed()
    if args.scale < 1:
        raise _Fail("--scale must be at least 1")
    return run_bench(args.scale)


def main(argv: list[str] | None = None) -> int:
    """Entry point for ``python3 -m borg_core.recall.cli``; 0 ok, 1 failure, 2 usage."""
    args = list(sys.argv[1:] if argv is None else argv)
    try:
        if args and args[0] in SUBCOMMANDS:
            text = _dispatch(_parser().parse_args(args))
        else:
            ns = _query_parser().parse_args(args)
            terms = " ".join(ns.terms).strip()
            if not terms:
                print(USAGE, file=sys.stderr)
                return 2
            text = run_query(terms, since=ns.since, until=ns.until, repo=ns.repo, role=ns.role, raw=ns.raw)
    except _Fail as exc:
        print(f"borg recall: {exc}", file=sys.stderr)
        return 1
    except (OSError, sqlite3.Error) as exc:
        print(f"borg recall: {exc}", file=sys.stderr)
        return 1
    if text:
        print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
