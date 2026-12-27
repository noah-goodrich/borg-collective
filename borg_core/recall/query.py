"""The recall query (past-session recall, R2b): ranked search over ``recall.db`` with deadlines and a df refusal.

The design is docs/plans/directives/2026-12-10-past-session-recall-catalog.md, "Query". In order:

    terms     each term double-quoted and ANDed; fewer than five hits tops up with OR hits after them (``relaxed``); ``raw`` passes FTS5 syntax
              through
    refusal   a single term whose cached document frequency (``term_df``) is over 5% of rows is never ranked: it returns
              the match count and the newest 5 by rowid
    deadline  the ranked candidate step runs under QUERY_DEADLINE_S (a progress handler interrupts the statement); on
              interrupt the same query reruns on the newest WINDOW_ROWS rows under WINDOW_DEADLINE_S; if that trips too,
              the newest 5 matches come back unranked. ``QueryResult.path`` says which answered
    rerank    tool rows count half, the caller's own session is excluded, date, repo and role filters apply, at most 2
              hits per session, 5 cards in all

Ranking is FTS5 ``rank`` (bm25); the matched-set ranking of step (b) is R2e, so there is no second ranker here. This
module only reads the catalog and logs nothing: ``borg_core.recall.cli`` owns the usage log.
"""

from __future__ import annotations

import functools
import sqlite3
import time
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass, field
from typing import NamedTuple

from borg_core.recall import catalog

# JUSTIFICATION: sqlite3 connections and cursors are stdlib handles opened by the caller, not cross-layer reach
# pylint: disable=clean-arch-demeter
# JUSTIFICATION: QueryResult is a flat result record and search() takes the directive's filters as keyword arguments
# pylint: disable=too-many-instance-attributes,too-many-arguments,too-many-positional-arguments,too-many-locals

QUERY_DEADLINE_S = 0.25
WINDOW_DEADLINE_S = 0.15
WINDOW_ROWS = 150_000
BROAD_FRACTION = 0.05
CANDIDATES = 200
CANDIDATES_FILTERED = 2000
CARDS = 5
PER_SESSION = 2
OUTPUT_MAX = 2048
SNIPPET_MAX = 300
SHOW_MAX = 4096
POINTER_LEN = 12
PROGRESS_EVERY = 1000
ROLE_FILTER = {"user": "user", "assistant": "assistant", "tool": "tool_use"}


@dataclass
class Hit:
    """One result card."""

    id: int
    uuid: str
    ts: str
    role: str
    project: str
    session: str
    score: float
    snippet: str = ""

    @property
    def pointer(self) -> str:
        """The first 12 hex digits of the record uuid: stable across a rebuild, unlike the rowid."""
        return self.uuid.replace("-", "")[:POINTER_LEN]


@dataclass
class QueryResult:
    """Hits plus how they were found. ``path``: ranked, window, newest or refused."""

    hits: list[Hit] = field(default_factory=list)
    matches: int = 0
    path: str = "ranked"
    relaxed: bool = False
    refused_term: str | None = None
    stale_files: int = 0
    files_pending: int = 0
    rows: int = 0
    candidates_capped: bool = False

    @property
    def deadline(self) -> bool:
        """True when the query deadline tripped (the answer came from the window retry or the newest-five fallback)."""
        return self.path in ("window", "newest")


# ── terms ────────────────────────────────────────────────────────────────────────────────────────


@functools.lru_cache(maxsize=256)
def stem(term: str) -> tuple[str, ...]:
    """The tokens FTS5 would store for ``term``: index it into a one-row in-memory table with the same tokenizer."""
    conn = sqlite3.connect(":memory:")
    try:
        conn.execute("CREATE VIRTUAL TABLE t USING fts5(body, tokenize='porter unicode61')")
        conn.execute("INSERT INTO t(body) VALUES (?)", (term,))
        conn.execute("CREATE VIRTUAL TABLE temp.v USING fts5vocab(main, t, 'row')")
        return tuple(sorted(r[0] for r in conn.execute("SELECT term FROM temp.v")))
    finally:
        conn.close()


def _quote(term: str) -> str:
    return '"' + term.replace('"', '""') + '"'


def match_expr(terms: str, *, raw: bool = False, any_term: bool = False) -> str:
    """The FTS5 MATCH string: raw passthrough, or each whitespace term quoted and joined by AND (OR when relaxed)."""
    if raw:
        return terms
    return (" OR " if any_term else " AND ").join(_quote(t) for t in terms.split())


# ── deadlines ────────────────────────────────────────────────────────────────────────────────────


# JUSTIFICATION: a progress handler is a callable; its one public method is __call__
# pylint: disable=too-few-public-methods
class _Clock:
    """A deadline for one statement. ``tripped`` is set by the progress handler, because SQLite reports an interrupt
    during virtual-table setup as "vtable constructor failed", not "interrupted"."""

    def __init__(self, seconds: float) -> None:
        self.stop_at = time.monotonic() + seconds
        self.tripped = False

    def __call__(self) -> bool:
        self.tripped = self.tripped or time.monotonic() >= self.stop_at
        return self.tripped


@contextmanager
def _deadline(conn: sqlite3.Connection, seconds: float, every: int) -> Iterator[_Clock]:
    """Interrupt any statement still running after ``seconds``; the caller checks ``clock.tripped`` on an error."""
    clock = _Clock(seconds)
    conn.set_progress_handler(clock, every)
    try:
        yield clock
    finally:
        conn.set_progress_handler(None, 0)


# ── the query ────────────────────────────────────────────────────────────────────────────────────

_RANKED_SQL = """
WITH c AS (
  SELECT rowid AS id, rank AS bm FROM records_fts
  WHERE records_fts MATCH :q AND rowid > :floor
  ORDER BY rank LIMIT :cap
), s AS (
  SELECT r.id, r.uuid, r.ts, r.role, f.project, f.session,
         c.bm * CASE r.role WHEN 'tool_use' THEN 0.5 ELSE 1.0 END AS score
  FROM c JOIN records r ON r.id = c.id JOIN files f ON f.id = r.file_id
  WHERE f.session != :self AND COALESCE(f.parent_session, '') != :self
    AND COALESCE(r.ts, '') >= :since AND COALESCE(r.ts, '') < :until
    AND (:role = '' OR r.role = :role)
    AND (:repo = '' OR f.project = :repo OR f.project LIKE '%-' || :repo)
), k AS (
  SELECT *, ROW_NUMBER() OVER (PARTITION BY session ORDER BY score) AS n, COUNT(*) OVER () AS total, (SELECT count(*) FROM c) AS cand FROM s
)
SELECT id, uuid, ts, role, project, session, score, total, cand FROM k WHERE n <= :per ORDER BY score LIMIT :cards
"""

_NEWEST_SQL = """
SELECT r.id, r.uuid, r.ts, r.role, f.project, f.session, 0.0
FROM records r JOIN files f ON f.id = r.file_id
WHERE r.id IN (SELECT rowid FROM records_fts WHERE records_fts MATCH :q ORDER BY rowid DESC LIMIT 200)
  AND f.session != :self AND COALESCE(f.parent_session, '') != :self
  AND COALESCE(r.ts, '') >= :since AND COALESCE(r.ts, '') < :until
  AND (:role = '' OR r.role = :role)
  AND (:repo = '' OR f.project = :repo OR f.project LIKE '%-' || :repo)
ORDER BY r.id DESC LIMIT :cards
"""


@dataclass
class _Filters:
    session: str
    since: str
    until: str
    repo: str
    role: str

    def params(self) -> dict[str, str]:
        """The named parameters the SQL above shares."""
        # an empty caller id must match no file, and COALESCE(parent_session, '') is '' for a top-level file
        return {
            "self": self.session or "\x00",
            "since": self.since,
            "until": self.until,
            "repo": self.repo,
            "role": self.role,
        }


def _hit(row: tuple) -> Hit:
    return Hit(row[0], row[1] or "", row[2] or "", row[3], row[4], row[5], row[6])


class _Ranked(NamedTuple):
    hits: list[Hit]
    total: int
    capped: bool


def _ranked(conn: sqlite3.Connection, match: str, flt: _Filters, floor: int, cap: int) -> _Ranked:
    rows = conn.execute(
        _RANKED_SQL, {**flt.params(), "q": match, "floor": floor, "cap": cap, "per": PER_SESSION, "cards": CARDS}
    ).fetchall()
    return _Ranked([_hit(r) for r in rows], rows[0][7] if rows else 0, bool(rows) and rows[0][8] >= cap)


def _newest(conn: sqlite3.Connection, match: str, flt: _Filters) -> list[Hit]:
    return [_hit(r) for r in conn.execute(_NEWEST_SQL, {**flt.params(), "q": match, "cards": CARDS}).fetchall()]


def _attempt(
    conn: sqlite3.Connection, match: str, flt: _Filters, floor: int, cap: int, seconds: float, every: int
) -> _Ranked | None:
    """One ranked attempt under a deadline; None when the deadline interrupted it."""
    with _deadline(conn, seconds, every) as clock:
        try:
            return _ranked(conn, match, flt, floor, cap)
        except sqlite3.OperationalError:
            if not clock.tripped:
                raise
            return None


def _answer(
    conn: sqlite3.Connection, match: str, flt: _Filters, cap: int, query_s: float, window_s: float, every: int
) -> tuple[_Ranked, str]:
    """(answer, path): ranked under the query deadline, else the window retry, else the newest five."""
    done = _attempt(conn, match, flt, 0, cap, query_s, every)
    if done is not None:
        return done, "ranked"
    top = conn.execute("SELECT COALESCE(max(id), 0) FROM records").fetchone()[0]
    done = _attempt(conn, match, flt, top - WINDOW_ROWS, cap, window_s, every)
    if done is not None:
        return done, "window"
    hits = _newest(conn, match, flt)
    return _Ranked(hits, len(hits), False), "newest"


def _row_count(conn: sqlite3.Connection) -> int:
    cached = catalog.get_meta(conn, "term_df_rows")
    if cached is not None and int(cached) > 0:
        return int(cached)
    return int(conn.execute("SELECT count(*) FROM records").fetchone()[0])


def _broad_df(conn: sqlite3.Connection, term: str) -> int | None:
    """The cached df of ``term`` when it is one stemmed token over 5% of rows, else None. One primary-key read."""
    tokens = stem(term)
    if len(tokens) != 1:
        return None
    row = conn.execute("SELECT df FROM term_df WHERE term = ?", (tokens[0],)).fetchone()
    return int(row[0]) if row is not None and row[0] > BROAD_FRACTION * _row_count(conn) else None


def _snippets(conn: sqlite3.Connection, hits: list[Hit], match: str, *, ranked: bool) -> None:
    """Fill each final hit's snippet: FTS5 ``snippet()`` when the match can be replayed, else the start of the body."""
    for hit in hits:
        text = ""
        if ranked:
            try:
                row = conn.execute(
                    "SELECT snippet(records_fts, 0, '[', ']', '...', 32) FROM records_fts"
                    " WHERE records_fts MATCH ? AND rowid = ?",
                    (match, hit.id),
                ).fetchone()
                text = row[0] if row else ""
            except sqlite3.OperationalError:
                text = ""
        if not text:
            body = conn.execute("SELECT body FROM records WHERE id = ?", (hit.id,)).fetchone()
            text = body[0] if body else ""
        hit.snippet = " ".join(text.split())[:SNIPPET_MAX]


def search(
    conn: sqlite3.Connection,
    terms: str,
    *,
    session: str = "",
    since: str = "",
    until: str = "",
    repo: str = "",
    role: str = "",
    raw: bool = False,
    stale_paths: list[str] | None = None,
    files_pending: int = 0,
    query_deadline_s: float = QUERY_DEADLINE_S,
    window_deadline_s: float = WINDOW_DEADLINE_S,
    progress_every: int = PROGRESS_EVERY,
) -> QueryResult:
    """Run one query against an open catalog. ``stale_paths`` and ``files_pending`` describe the sync before it."""
    flt = _Filters(session, since, until or "9999", repo, ROLE_FILTER.get(role, role))
    result = QueryResult(stale_files=len(stale_paths or []), files_pending=files_pending, rows=_row_count(conn))
    words = terms.split()
    if not words:
        return result
    filtered = bool(since or until or repo or role)
    broad = None if raw or filtered or len(words) != 1 else _broad_df(conn, words[0])
    if broad is not None:
        match = match_expr(terms)
        # the match count is the cached df: a live count(*) over the posting list is linear in the corpus
        result.path, result.refused_term, result.matches = "refused", words[0], broad
        result.hits = _newest(conn, match, flt)
        _snippets(conn, result.hits, match, ranked=False)
        return result
    cap = CANDIDATES_FILTERED if filtered else CANDIDATES
    match = match_expr(terms, raw=raw)
    answer, path = _answer(conn, match, flt, cap, query_deadline_s, window_deadline_s, progress_every)
    if len(answer.hits) < CARDS and len(words) > 1 and not raw:
        # few AND hits would hide an answer worded differently: keep them first, then top up with any-term hits
        match = match_expr(terms, any_term=True)
        wider, wider_path = _answer(conn, match, flt, cap, query_deadline_s, window_deadline_s, progress_every)
        seen = {h.id for h in answer.hits}
        extra = [h for h in wider.hits if h.id not in seen]
        answer = _Ranked((answer.hits + extra)[:CARDS], wider.total, wider.capped)
        result.relaxed = bool(extra)
        path = wider_path if extra else path
    result.hits, result.matches, result.path = answer.hits, answer.total, path
    result.candidates_capped = answer.capped
    _snippets(conn, answer.hits, match, ranked=path != "newest")
    return result


# ── rendering ────────────────────────────────────────────────────────────────────────────────────


def _header(result: QueryResult, terms: str, seconds: float) -> str:
    if result.path == "refused":
        head = f'recall: "{terms}" is too broad: {result.matches} matches'
    else:
        plus = "+" if result.candidates_capped else ""
        head = f'recall: {len(result.hits)} of {result.matches}{plus} hits for "{terms}"'
    notes = [f"{seconds:.2f} s"]
    if result.stale_files or result.files_pending:
        notes.insert(0, "stale")
    else:
        notes.insert(0, "fresh")
    if result.relaxed:
        notes.append("matched any term")
    if result.path == "window":
        notes.append("query deadline: answered from the newest rows only (window)")
    if result.path == "newest":
        notes.append("query deadline: newest matches only, unranked")
    if result.path == "refused":
        notes.append("unranked, newest first")
    return f"{head} ({', '.join(notes)})"


def _footers(result: QueryResult) -> list[str]:
    broad = result.path == "refused"
    cut = result.path in ("window", "newest")
    notes = (
        (
            result.stale_files,
            f"{result.stale_files} file(s) changed in place; answering from the snapshot until the next sync",
        ),
        (result.files_pending, f"{result.files_pending} files not yet indexed"),
        (broad, "add a term or --since to rank the matches"),
        (cut, "add a term or --since for a ranked answer"),
        (result.hits, "open one: borg recall show <pointer>"),
    )
    return [text for cond, text in notes if cond]


def _cards(result: QueryResult, snippet_max: int) -> list[str]:
    cards: list[str] = []
    for i, hit in enumerate(result.hits, 1):
        role = "tool" if hit.role == "tool_use" else hit.role
        cards.append(f"{i} {hit.ts[:10] or '----------'} {role} {hit.project} {hit.pointer}")
        cards.append(f"  {hit.snippet[:snippet_max]}")
    return cards


def render(result: QueryResult, terms: str, seconds: float) -> str:
    """The card text: at most 5 cards and 2 KB. Snippets shrink until it fits; a hard cut is the last resort."""
    text = ""
    for snippet_max in (SNIPPET_MAX, 200, 120, 60, 0):
        lines = [_header(result, terms, seconds), *_cards(result, snippet_max), *_footers(result)]
        text = "\n".join(lines)
        if len(text.encode()) <= OUTPUT_MAX:
            return text
    return text.encode()[:OUTPUT_MAX].decode(errors="ignore")


# ── show ─────────────────────────────────────────────────────────────────────────────────────────


def _uuid_range(pointer: str) -> list[tuple[str, str]]:
    """Index ranges a 12-digit pointer can fall in: a dashed uuid prefix (8-4) and a plain one."""
    ranges = [(pointer, pointer + "\U0010ffff")]
    if len(pointer) == POINTER_LEN:
        dashed = f"{pointer[:8]}-{pointer[8:]}"
        ranges.insert(0, (dashed, dashed + "\U0010ffff"))
    return ranges


def _resolve(conn: sqlite3.Connection, pointer: str) -> tuple | None:
    for lo, hi in _uuid_range(pointer.lower()):
        row = conn.execute(
            "SELECT r.id, r.file_id, r.line, r.role, r.ts, r.body, f.path"
            " FROM records r JOIN files f ON f.id = r.file_id"
            " WHERE r.uuid >= ? AND r.uuid < ? ORDER BY r.uuid, r.part LIMIT 1",
            (lo, hi),
        ).fetchone()
        if row:
            return tuple(row)
    return None


def _neighbour(conn: sqlite3.Connection, rec: tuple, role: str, *, before: bool) -> tuple | None:
    op, order = ("<", "DESC") if before else (">", "ASC")
    row = conn.execute(
        f"SELECT role, body FROM records WHERE file_id = ? AND id {op} ? AND role = ? ORDER BY id {order} LIMIT 1",
        (rec[1], rec[0], role),
    ).fetchone()
    return tuple(row) if row else None


def show(conn: sqlite3.Connection, pointer: str, context: int | None = None) -> str:
    """One record's text with the user prompt before it and the assistant reply after it, capped at 4 KB.

    ``context=N`` shows the N records on each side instead (any role). Headed by the archive path and line, so
    ``sed -n '<line>p'`` can check it.
    """
    rec = _resolve(conn, pointer.strip())
    if rec is None:
        return f"recall: no record matches pointer {pointer!r}"
    parts = [f"{rec[6]}:{rec[2]}  {rec[4] or ''} {rec[3]}"]
    if context and context > 0:
        around = conn.execute(
            "SELECT role, body FROM records WHERE file_id = ? AND id BETWEEN ? AND ? ORDER BY id",
            (rec[1], rec[0] - context, rec[0] + context),
        ).fetchall()
        parts += [f"[{role}] {body}" for role, body in around]
    else:
        prompt = None if rec[3] == "user" else _neighbour(conn, rec, "user", before=True)
        reply = None if rec[3] == "assistant" else _neighbour(conn, rec, "assistant", before=False)
        if prompt:
            parts.append(f"[user, before] {prompt[1]}")
        parts.append(f"[{rec[3]}] {rec[5]}")
        if reply:
            parts.append(f"[assistant, after] {reply[1]}")
    return "\n\n".join(parts).encode()[:SHOW_MAX].decode(errors="ignore")
