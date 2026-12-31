"""Recall usage logs: ``usage.jsonl`` (every call), ``misses.jsonl`` (the retro queue) and ``stats`` over the first.

    <state>/recall/usage.jsonl          one line per call, durable, local only (``paths.state_root()``)
    <state>/recall-eval/misses.jsonl    one line per miss, private, never committed

Writers (R2b's ``borg recall`` calls these, the PreToolUse hook in ``deny.py`` calls ``log_deny``):

    log_event(ev, session_id=..., **fields)         any of EVENTS; stamps ts, origin, agent and session_id
    log_deny(tool=..., ...)                          a ``deny`` event plus its ``deny`` or ``override`` miss row
    log_zero_hit(terms, ...)                         a ``zero_hit`` miss row (a query with no result after relaxation)
    log_reworded(terms, ...)                         a ``reworded`` miss row (a second query within 2 minutes after an empty one, no show)

Every writer is best effort: it returns the row it built and swallows ``OSError``, so a full disk never breaks a call.

ORIGIN is ``organic`` (a main session) unless something else is declared: ``BORG_RECALL_ORIGIN`` in
{eval, subagent, cron} wins; an ``agent_type`` (a subagent or nanoprobe payload) means ``subagent``; the headless SDK
entrypoint (``CLAUDE_CODE_ENTRYPOINT=sdk-cli``, which every ``claude -p`` eval run uses) means ``eval``. Launchd jobs
that call recall set ``BORG_RECALL_ORIGIN=cron``. Only ``organic`` counts toward the four review numbers.

``python3 -m borg_core.recall.usage stats [--weeks N]`` prints the metrics (R2b wires it as ``borg recall stats``);
``review-line`` prints the four review numbers as one log line, for ``bin/borg-memory-gate``.
"""

from __future__ import annotations

import argparse
import calendar
import hashlib
import json
import os
import sys
import time
from collections import defaultdict
from collections.abc import Iterable, Mapping
from pathlib import Path
from typing import Any

from borg_core import paths

EVENTS = ("query", "show", "deny", "refused", "rewrite", "rebuild")
ORIGINS = ("organic", "eval", "subagent", "cron")
MISS_KINDS = ("deny", "override", "zero_hit", "reworded")
ENV_ORIGIN = "BORG_RECALL_ORIGIN"
ENV_AGENT = "BORG_RECALL_AGENT"
QUERY_MAX = 200
SUBJECT_MAX = 500
REFORMULATION_SECONDS = 120
RECALL_AFTER_DENY_SECONDS = 300


def usage_path() -> Path:
    """``<state>/recall/usage.jsonl``."""
    return paths.state_root() / "recall" / "usage.jsonl"


def misses_path() -> Path:
    """``<state>/recall-eval/misses.jsonl``."""
    return paths.state_root() / "recall-eval" / "misses.jsonl"


def now_iso() -> str:
    """UTC now as ``YYYY-MM-DDTHH:MM:SSZ``."""
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def detect_origin(env: Mapping[str, str] | None = None, agent_type: str | None = None) -> str:
    """organic / eval / subagent / cron, by the rules in the module docstring."""
    env = os.environ if env is None else env
    declared = env.get(ENV_ORIGIN, "")
    if declared in ORIGINS:
        return declared
    if agent_type:
        return "subagent"
    if env.get("CLAUDE_CODE_ENTRYPOINT") == "sdk-cli":
        return "eval"
    return "organic"


def detect_agent(env: Mapping[str, str] | None = None, transcript_path: str | None = None) -> str:
    """claude / cortex / shell. Cortex transcripts end ``.json``; a bare shell has no Claude Code marker."""
    env = os.environ if env is None else env
    declared = env.get(ENV_AGENT, "")
    if declared in ("claude", "cortex", "shell"):
        return declared
    if transcript_path:
        return "cortex" if transcript_path.endswith(".json") else "claude"
    return "claude" if env.get("CLAUDECODE") or env.get("CLAUDE_CODE_ENTRYPOINT") else "shell"


def resolve_session(session_id: str | None = None, env: Mapping[str, str] | None = None) -> str:
    """The given id, else the session id from the environment, else ``unknown``.

    Claude Code exports ``CLAUDE_CODE_SESSION_ID`` into every Bash shell; ``CLAUDE_SESSION_ID`` and ``BORG_SESSION_ID``
    stay as fallbacks.
    """
    env = os.environ if env is None else env
    return (
        session_id
        or env.get("CLAUDE_CODE_SESSION_ID")
        or env.get("CLAUDE_SESSION_ID")
        or env.get("BORG_SESSION_ID")
        or "unknown"
    )


def normalize_terms(terms: str) -> str:
    """Lowercase, whitespace split, deduplicated and sorted, so a reordered query shares a signature."""
    return " ".join(sorted(set(terms.lower().split())))


def signature(kind: str, subject: str) -> str:
    """Stable dedupe key: a hash of the kind plus the normalized terms (or the normalized path or command)."""
    return hashlib.sha1(f"{kind}\0{subject}".encode(), usedforsecurity=False).hexdigest()[:16]


def _append(path: Path, row: dict[str, Any]) -> None:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(row, ensure_ascii=False, separators=(",", ":")) + "\n")
    except OSError:
        pass


# JUSTIFICATION: keyword-only fields of one log row; a wrapper type per event kind would add nothing.
def log_event(  # pylint: disable=too-many-arguments
    ev: str,
    *,
    session_id: str | None = None,
    agent_type: str | None = None,
    origin: str | None = None,
    agent: str | None = None,
    env: Mapping[str, str] | None = None,
    **fields: Any,
) -> dict[str, Any]:
    """Append one ``usage.jsonl`` line. ``ev`` must be one of EVENTS. ``q`` is truncated to 200 characters."""
    if ev not in EVENTS:
        raise ValueError(f"unknown usage event {ev!r}; expected one of {EVENTS}")
    if isinstance(fields.get("q"), str):
        fields["q"] = fields["q"][:QUERY_MAX]
    row: dict[str, Any] = {
        "ev": ev,
        "ts": now_iso(),
        "session_id": resolve_session(session_id, env),
        "agent": agent or detect_agent(env),
        "origin": origin or detect_origin(env, agent_type),
        **fields,
    }
    _append(usage_path(), row)
    return row


# JUSTIFICATION: keyword-only fields of one log row; a wrapper type per event kind would add nothing.
def log_miss(  # pylint: disable=too-many-arguments
    kind: str,
    *,
    subject: str,
    session_id: str | None = None,
    transcript_path: str = "",
    cwd: str = "",
    agent_type: str | None = None,
    origin: str | None = None,
    env: Mapping[str, str] | None = None,
    prior: str = "",
) -> dict[str, Any]:
    """Append one ``misses.jsonl`` row. ``subject`` is the terms (zero_hit, reworded) or the denied command or path
    (deny, override). The signature hashes the kind plus the sorted lowercase terms, or the whitespace-collapsed
    command or path. ``prior`` is the query this one reworded (reworded only); it is not part of the signature."""
    if kind not in MISS_KINDS:
        raise ValueError(f"unknown miss kind {kind!r}; expected one of {MISS_KINDS}")
    is_query = kind in ("zero_hit", "reworded")
    limit = QUERY_MAX if is_query else SUBJECT_MAX
    row = {
        "ts": now_iso(),
        "kind": kind,
        "session_id": resolve_session(session_id, env),
        "transcript_path": transcript_path,
        "cwd": cwd,
        "terms" if is_query else "target": subject[:limit],
        "origin": origin or detect_origin(env, agent_type),
        "signature": signature(kind, normalize_terms(subject) if is_query else " ".join(subject.split())),
    }
    if prior:
        row["prior"] = prior[:QUERY_MAX]
    _append(misses_path(), row)
    return row


def log_zero_hit(terms: str, **kwargs: Any) -> dict[str, Any]:
    """R2b: a query returned nothing even after OR relaxation."""
    return log_miss("zero_hit", subject=terms, **kwargs)


def log_reworded(terms: str, **kwargs: Any) -> dict[str, Any]:
    """R2b: a query that found nothing was followed within 2 minutes, with no ``show`` between, by a second one
    (``terms`` is the second query, ``prior`` the first). One row for the whole episode: the second query's own zero_hit
    is not logged beside it."""
    return log_miss("reworded", subject=terms, **kwargs)


# JUSTIFICATION: keyword-only fields of one log row; a wrapper type per event kind would add nothing.
def log_deny(  # pylint: disable=too-many-arguments
    *,
    tool: str,
    target: str,
    session_id: str | None = None,
    transcript_path: str = "",
    cwd: str = "",
    override: bool = False,
    env: Mapping[str, str] | None = None,
) -> None:
    """The hook's one call: a ``deny`` event (never the command's text) and a misses row (the text, for the retro)."""
    fields: dict[str, Any] = {"tool": tool}
    if override:
        fields["override"] = True
    log_event(
        "deny",
        session_id=session_id,
        agent=detect_agent(env, transcript_path),
        env=env,
        **fields,
    )
    log_miss(
        "override" if override else "deny",
        subject=target,
        session_id=session_id,
        transcript_path=transcript_path,
        cwd=cwd,
        env=env,
    )


def purge_logs() -> list[Path]:
    """Remove both logs (``borg recall purge --all``); returns the files that existed."""
    removed: list[Path] = []
    for path in (usage_path(), misses_path()):
        try:
            path.unlink()
            removed.append(path)
        except FileNotFoundError:
            pass
    return removed


# --- stats ---------------------------------------------------------------------------------------------------------


def read_events(path: Path | None = None) -> list[dict[str, Any]]:
    """Every parseable line of ``usage.jsonl``; a missing file or a torn line is skipped."""
    path = path or usage_path()
    rows: list[dict[str, Any]] = []
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                try:
                    row = json.loads(line)
                except ValueError:
                    continue
                if isinstance(row, dict) and isinstance(row.get("ev"), str):
                    rows.append(row)
    except OSError:
        pass
    return rows


def epoch(ts: Any) -> float | None:
    """A ``YYYY-MM-DDTHH:MM:SSZ`` log timestamp as epoch seconds; None when absent or malformed."""
    if not isinstance(ts, str):
        return None
    try:
        return calendar.timegm(time.strptime(ts, "%Y-%m-%dT%H:%M:%SZ"))
    except ValueError:
        return None


def _pct(values: list[float], q: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(q * len(ordered)))]


def _share(num: int, den: int) -> float | None:
    return None if den == 0 else num / den


Pair = tuple[dict[str, Any], float]


def _is_real_deny(event: dict[str, Any]) -> bool:
    return event["ev"] == "deny" and not event.get("override")


def _query_outcomes(event: Pair, later: list[Pair]) -> dict[str, bool]:
    """What happened after one query, from the same session's later events."""
    row, t = event
    hits = [h for h in row.get("hits", []) if isinstance(h, str)]
    nxt = next(((e, t2) for e, t2 in later if e["ev"] in ("query", "show")), None)
    return {
        "zero_hit": row.get("matches") == 0,
        "followed": any(e["ev"] == "show" and e.get("pointer") in hits for e, _t2 in later),
        "deny_after_recall": any(_is_real_deny(e) for e, _t2 in later),
        "reformulated": bool(nxt and nxt[0]["ev"] == "query" and nxt[1] - t <= REFORMULATION_SECONDS),
    }


def _session_metrics(by_session: dict[str, list[Pair]]) -> tuple[dict[str, int], list[float]]:
    counts = {"recall_after_deny": 0, "zero_hit": 0, "followed": 0, "reformulated": 0, "deny_after_recall": 0}
    reciprocal: list[float] = []
    for session_events in by_session.values():
        for index, (event, t) in enumerate(session_events):
            later = session_events[index + 1 :]
            recalled = any(e["ev"] == "query" and t2 - t <= RECALL_AFTER_DENY_SECONDS for e, t2 in later)
            if _is_real_deny(event) and recalled:
                counts["recall_after_deny"] += 1
            if event["ev"] == "query":
                for key, hit in _query_outcomes((event, t), later).items():
                    counts[key] += hit
            rank = event.get("rank")
            if event["ev"] == "show" and isinstance(rank, int) and rank >= 1:
                reciprocal.append(1 / rank)
    return counts, reciprocal


def _health(windowed: list[Pair]) -> dict[str, Any]:
    """Timings and index health over every origin."""
    all_queries = [e for e, _t in windowed if e["ev"] == "query"]
    totals = [
        float(e["ms"]["total"])
        for e in all_queries
        if isinstance(e.get("ms"), dict) and isinstance(e["ms"].get("total"), (int, float))
    ]
    stale = [
        int(e["index"]["stale_files"])
        for e in all_queries
        if isinstance(e.get("index"), dict) and isinstance(e["index"].get("stale_files"), int)
    ]
    return {
        "p50_ms": _pct(totals, 0.5),
        "p95_ms": _pct(totals, 0.95),
        "deadline_rate": _share(sum(1 for e in all_queries if e.get("deadline")), len(all_queries)),
        "window_rate": _share(sum(1 for e in all_queries if e.get("window")), len(all_queries)),
        "stale_files_max": max(stale) if stale else 0,
        "rewrites": sum(1 for e, _t in windowed if e["ev"] == "rewrite"),
        "refused": sum(1 for e, _t in windowed if e["ev"] == "refused"),
        "rebuilds": sum(1 for e, _t in windowed if e["ev"] == "rebuild"),
    }


def _review_numbers(
    organic: list[Pair], queries: list[Pair], denies: list[Pair], counts: dict[str, int], span_weeks: float
) -> dict[str, Any]:
    """The four data-review numbers (directive R2, "Data review"), organic calls only, with no verdict attached.

    ``denies_per_week`` divides by ``span_weeks``, the observed span floored at one week and capped at the window, so a
    first week of data is not diluted by a four-week window that mostly predates the hook.
    """
    return {
        "organic_calls": len(organic),
        "first_organic": min((t for _e, t in organic), default=None),
        "denies_per_week": len(denies) / span_weeks,
        "recall_after_deny": _share(counts["recall_after_deny"], len(denies)),
        "show_after_recall": _share(counts["followed"], len(queries)),
        "deny_after_recall": _share(counts["deny_after_recall"], len(queries)),
    }


# JUSTIFICATION: one pass over the log; each local is one metric the spec lists.
def compute_stats(  # pylint: disable=too-many-locals
    events: Iterable[dict[str, Any]], *, weeks: int = 4, now: float | None = None
) -> dict[str, Any]:
    """The spec's metrics over the last ``weeks`` weeks. Adoption and quality count ``organic`` rows only; ``origins``
    shows every origin so a flood of eval calls is visible."""
    now = time.time() if now is None else now
    cutoff = now - weeks * 7 * 86400
    windowed = [(e, t) for e in events if (t := epoch(e.get("ts"))) is not None and t >= cutoff]
    windowed.sort(key=lambda pair: pair[1])
    origins: dict[str, int] = defaultdict(int)
    for event, _t in windowed:
        origins[str(event.get("origin", "organic"))] += 1
    organic = [(e, t) for e, t in windowed if e.get("origin", "organic") == "organic"]

    by_session: dict[str, list[Pair]] = defaultdict(list)
    for pair in organic:
        by_session[str(pair[0].get("session_id", "unknown"))].append(pair)

    queries = [(e, t) for e, t in organic if e["ev"] == "query"]
    denies = [(e, t) for e, t in organic if _is_real_deny(e)]
    by_agent: dict[str, int] = defaultdict(int)
    for event, _t in queries:
        by_agent[str(event.get("agent", "claude"))] += 1

    counts, reciprocal = _session_metrics(by_session)
    health = _health(windowed)
    first = min((t for _e, t in organic), default=None)
    span_weeks = 1.0 if first is None else max(1.0, min(float(weeks), (now - first) / (7 * 86400)))
    review = _review_numbers(organic, queries, denies, counts, span_weeks)
    return {
        "review": review,
        "weeks": weeks,
        "origins": dict(origins),
        "organic_queries_per_week": len(queries) / weeks,
        "organic_queries_by_agent": dict(by_agent),
        "denies_per_week": review["denies_per_week"],
        "overrides": sum(1 for e, _t in organic if e["ev"] == "deny" and e.get("override")),
        "recall_after_deny": _share(counts["recall_after_deny"], len(denies)),
        "zero_hit_rate": _share(counts["zero_hit"], len(queries)),
        "follow_through": _share(counts["followed"], len(queries)),
        "opened_rank_mrr": (sum(reciprocal) / len(reciprocal)) if reciprocal else None,
        "reformulation": _share(counts["reformulated"], len(queries)),
        "deny_after_recall": _share(counts["deny_after_recall"], len(queries)),
        "health": health,
    }


def _fmt(value: float | None, pct: bool = True) -> str:
    if value is None:
        return "n/a"
    return f"{value * 100:.0f}%" if pct else f"{value:.2f}"


def render_stats(stats: dict[str, Any]) -> str:
    """The ``borg recall stats`` text for the dict ``compute_stats`` returns."""
    health, review = stats["health"], stats["review"]
    agents = ", ".join(f"{a} {n}" for a, n in sorted(stats["organic_queries_by_agent"].items())) or "none"
    origins = ", ".join(f"{o} {n}" for o, n in sorted(stats["origins"].items())) or "none"
    lines = [
        f"borg recall stats (last {stats['weeks']} weeks, organic calls only unless noted)",
        f"origins (all):         {origins}",
        "Adoption",
        f"  queries per week:    {stats['organic_queries_per_week']:.1f} ({agents})",
        f"  denies per week:     {stats['denies_per_week']:.1f} (overrides: {stats['overrides']})",
        f"  recall after deny:   {_fmt(stats['recall_after_deny'])} of denies, within 5 minutes",
        "Quality",
        f"  zero-hit rate:       {_fmt(stats['zero_hit_rate'])}",
        f"  follow-through:      {_fmt(stats['follow_through'])} of queries, a show of their own pointer",
        f"  opened rank (MRR):   {_fmt(stats['opened_rank_mrr'], pct=False)}",
        f"  reformulation:       {_fmt(stats['reformulation'])} of queries, re-queried within 2 minutes, no show",
        f"  deny after recall:   {_fmt(stats['deny_after_recall'])} of queries (undercounts hand-run rg)",
        "Data review (organic only; diagnostics, no verdict)",
        f"  denies per week:     {review['denies_per_week']:.1f}",
        f"  recall after deny:   {_fmt(review['recall_after_deny'])}",
        f"  show after recall:   {_fmt(review['show_after_recall'])}",
        f"  deny after recall:   {_fmt(review['deny_after_recall'])}",
        "Health (all origins)",
        f"  query ms:            p50 {health['p50_ms']:.0f}, p95 {health['p95_ms']:.0f}",
        f"  deadline rate:       {_fmt(health['deadline_rate'])}, window retry rate: {_fmt(health['window_rate'])}",
        f"  stale files (max):   {health['stale_files_max']}",
        f"  rewrites {health['rewrites']}, refused {health['refused']}, rebuilds {health['rebuilds']}",
    ]
    return "\n".join(lines)


def review_line(stats: dict[str, Any]) -> str:
    """One log line with the four review numbers, as ``bin/borg-memory-gate`` writes it: values, never a verdict."""
    review = stats["review"]
    return (
        f"recall review numbers (organic only, last {stats['weeks']} weeks): organic_calls={review['organic_calls']} "
        f"denies_per_week={review['denies_per_week']:.1f} recall_after_deny={_fmt(review['recall_after_deny'])} "
        f"show_after_recall={_fmt(review['show_after_recall'])} deny_after_recall={_fmt(review['deny_after_recall'])}"
    )


def stats_text(weeks: int = 4, *, path: Path | None = None, now: float | None = None) -> str:
    """What ``borg recall stats`` prints."""
    return render_stats(compute_stats(read_events(path), weeks=weeks, now=now))


def main(argv: list[str] | None = None) -> int:
    """``python3 -m borg_core.recall.usage stats|review-line [--weeks N]``; 2 on bad usage."""
    parser = argparse.ArgumentParser(prog="python3 -m borg_core.recall.usage")
    parser.add_argument("cmd", choices=["stats", "review-line"], help="print the usage metrics, or the review log line")
    parser.add_argument("--weeks", type=int, default=4)
    args = parser.parse_args(sys.argv[1:] if argv is None else argv)
    if args.weeks < 1:
        print("borg recall: --weeks must be at least 1", file=sys.stderr)
        return 2
    if args.cmd == "review-line":
        print(review_line(compute_stats(read_events(), weeks=args.weeks)))
    else:
        print(stats_text(args.weeks))
    return 0


if __name__ == "__main__":
    sys.exit(main())
