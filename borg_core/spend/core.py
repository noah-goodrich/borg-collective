"""Requests, prices, cold rewrites, causes and PRs from parsed transcripts, then the report dict. Pure."""

from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime, timedelta

from borg_core.spend.parse import CI_WAIT_KIND, HUMAN_TOOLS, PR_URL, Assist, Transcript
from borg_core.spend.pricing import COLD_WRITE_TOKENS, Rate, rate_for

LONG_TOOL_S = 300
IDLE_S = 300
HOURS_S = 120 * 60
PARTS = ("fresh", "output", "write_5m", "write_1h", "read")

FIRST = "first request"
COMPACTION = "compaction"
HOURS = "woken after hours or days"
CI = "waiting on CI"
LONG_TOOL = "long tool call"
IDLE = "idle outside tool calls"
UNDER = "under 5 min"


@dataclass(frozen=True)
# JUSTIFICATION: a flat record of one request; the token counts are the facts the report sums
class Request:  # pylint: disable=too-many-instance-attributes
    """One deduplicated API request (all entries sharing a message id merged)."""

    transcript: str
    agent: bool
    agent_type: str
    model: str
    start: datetime
    end: datetime
    fresh: int
    out: int
    write_5m: int
    write_1h: int
    read: int
    calls: tuple[tuple[str, float | None], ...]
    prs: tuple[str, ...]

    @property
    def last_return(self) -> datetime:
        """When the last tool call of this request returned (the request's end when none was measured)."""
        return max([self.end, *(self.end + timedelta(seconds=dur) for _, dur in self.calls if dur is not None)])

    @property
    def utc_hour(self) -> int:
        """Whole hours since the epoch at the request's start: one number per UTC clock hour."""
        return int(self.start.timestamp() // 3600)

    @property
    def write(self) -> int:
        """Total cache-write tokens."""
        return self.write_5m + self.write_1h

    @property
    def context(self) -> int:
        """Prompt size: fresh input plus cache writes plus cache reads."""
        return self.fresh + self.write + self.read

    @property
    def rate(self) -> Rate | None:
        """The model's rate, None when unknown."""
        return rate_for(self.model)

    @property
    def priced(self) -> bool:
        """False when the model has no rate."""
        return self.rate is not None

    def parts(self) -> dict[str, float]:
        """USD per cost part; all zero for an unpriced model."""
        rate = self.rate
        if rate is None:
            return dict.fromkeys(PARTS, 0.0)
        return {
            "fresh": self.fresh * rate.fresh / 1e6,
            "output": self.out * rate.out / 1e6,
            "write_5m": self.write_5m * rate.write_5m / 1e6,
            "write_1h": self.write_1h * rate.write_1h / 1e6,
            "read": self.read * rate.read / 1e6,
        }

    @property
    def cost(self) -> float:
        """Total USD."""
        return sum(self.parts().values())

    @property
    def write_cost(self) -> float:
        """USD of the cache write alone."""
        parts = self.parts()
        return parts["write_5m"] + parts["write_1h"]

    @property
    def cold(self) -> bool:
        """A cold rewrite: a cache write over the threshold."""
        return self.write > COLD_WRITE_TOKENS


def _merge(group: list[Assist]) -> Assist:
    first = min(group, key=lambda a: a.ts)
    tools = {t.id: t for a in group for t in a.tools}
    split = [a.write_5m for a in group if a.write_5m is not None]
    return Assist(
        first.msg_id, first.model, first.ts,
        max(a.fresh for a in group), max(a.out for a in group),
        max(a.write_total for a in group), max(split) if split else None,
        max(a.write_1h for a in group), max(a.read for a in group), tuple(tools.values()),
    )  # fmt: skip


def _request(tr: Transcript, group: list[Assist]) -> Request:
    merged = _merge(group)
    end = max(a.ts for a in group)
    write_1h = merged.write_1h
    # No split reported: every cache-write token is a 5m write.
    write_5m = merged.write_5m if merged.write_5m is not None else max(merged.write_total - write_1h, 0)
    calls: list[tuple[str, float | None]] = []
    prs: list[str] = []
    for tool in merged.tools:
        done = tr.results.get(tool.id)
        calls.append((tool.kind, (done[0] - end).total_seconds() if done else None))
        prs.extend(done[1][: tool.pr] if done else ())
    return Request(
        tr.key, tr.agent, tr.agent_type, merged.model, merged.ts, end,
        merged.fresh, merged.out, write_5m, write_1h, merged.read, tuple(calls), tuple(prs),
    )  # fmt: skip


def build_requests(tr: Transcript) -> list[Request]:
    """Deduplicate a transcript's assistant entries by message id; ordered by start time."""
    groups: dict[str, list[Assist]] = defaultdict(list)
    for assist in tr.assists:
        groups[assist.msg_id].append(assist)
    return sorted((_request(tr, g) for g in groups.values()), key=lambda r: r.start)


def classify_cold(prev: Request | None, req: Request, boundaries: list[datetime]) -> str:
    """Why the cache was cold for `req`, from the measured duration of the previous request's tool calls.

    A tool that waits on a person (`HUMAN_TOOLS`) is left out: its duration is the person's, not work. So is every call
    that returned before the person answered (it ended inside their wait, which set the gap), and the person's time
    inside a call that returned after the answer: such a call keeps only the time after the answer. The exception is a
    Bash call (not a read-only one) listed before the question: borg relies on such a call having run before the
    question was shown, so its whole duration is work, not the person's wait. That is borg's own classification ("not
    Bash:read"), not a Claude Code concurrency rule: a call Claude Code runs concurrently with the question is a known
    misattribution (its time past the answer is read as work). Every call is timed
    from the message end, so the question's own duration includes that run. A Bash call held at a permission prompt
    cannot be told apart from a long command, so it still counts as a long tool call.
    """
    if prev is None:
        return FIRST
    if any(prev.end <= b <= req.start for b in boundaries):
        return COMPACTION
    gap = (req.start - prev.end).total_seconds()
    # Every call's duration is measured from the request end, so a call that returned after a person answered also
    # holds the time the person took: that part is theirs, not the tool's.
    waits = [dur for kind, dur in prev.calls if dur is not None and kind in HUMAN_TOOLS]
    human = max(waits, default=0.0)
    # A call that returned before the person answered ended inside their wait: the wait set the gap, so it is no cause.
    timed = [
        (dur - human, kind) for kind, dur in prev.calls if dur is not None and kind not in HUMAN_TOOLS and dur > human
    ]
    # A non-read-only Bash call listed before the question ran before it was shown: all of its time is its own.
    asked = next((i for i, (kind, _) in enumerate(prev.calls) if kind in HUMAN_TOOLS), len(prev.calls))
    timed += [
        (dur, kind)
        for kind, dur in prev.calls[:asked]
        if dur is not None and kind.startswith("Bash:") and kind != "Bash:read"
    ]
    dur, kind = max(timed, default=(0.0, ""))
    # A tool call that ran for most of the gap explains it; only the time after the tools returned can be a wake-up.
    if gap - dur >= HOURS_S:
        return HOURS
    if dur >= LONG_TOOL_S:
        return CI if kind == CI_WAIT_KIND else f"{LONG_TOOL} ({kind})"
    return IDLE if gap >= IDLE_S else UNDER


def cold_causes(transcripts: list[Transcript], keep) -> dict[str, dict]:
    """Cold rewrites in the window grouped by cause: count, tokens and write cost."""
    causes: dict[str, dict] = {}
    for tr in transcripts:
        reqs = build_requests(tr)
        for idx, req in enumerate(reqs):
            if not (req.cold and keep(req)):
                continue
            row = causes.setdefault(classify_cold(reqs[idx - 1] if idx else None, req, tr.boundaries), _blank())
            row["count"] += 1
            row["tokens"] += req.write
            row["cost"] += req.write_cost
    return causes


def _blank() -> dict:
    return {"count": 0, "tokens": 0, "cost": 0.0}


def _side(reqs: list[Request]) -> dict:
    models: dict[str, int] = defaultdict(int)
    for req in reqs:
        models[req.model] += 1
    return {"requests": len(reqs), "cost": sum(r.cost for r in reqs), "models": dict(sorted(models.items()))}


def _agent_types(reqs: list[Request]) -> list[dict]:
    rows: dict[str, dict] = {}
    for req in reqs:
        label = req.agent_type or "unknown"
        # `tokens` is deprecated: always 0, kept so a reader of --json keeps working until the contract step drops it.
        row = rows.setdefault(label, {"type": label, **_blank()})
        row["count"] += 1
        row["cost"] += req.cost
    return sorted(rows.values(), key=lambda r: -r["cost"])


def _prs(reqs: list[Request]) -> list[str]:
    """The PRs the session opened: each PR URL a `gh pr create` result printed, once, in request order."""
    return list(dict.fromkeys(url for req in sorted(reqs, key=lambda r: r.start) for url in req.prs))


def active_hours(reqs: list[Request]) -> int:
    """The distinct clock hours (UTC, truncated to the hour) holding at least one main-transcript request."""
    return len({r.utc_hour for r in reqs if not r.agent})


def _per(total: float, count: int) -> float | None:
    return total / count if count else None


def build_report(transcripts: list[Transcript], since: datetime | None = None, until: datetime | None = None) -> dict:
    """The report document for a session's transcripts, bounded on request start time."""

    def keep(req: Request) -> bool:
        return (since is None or req.start >= since) and (until is None or req.start <= until)

    reqs = [r for tr in transcripts for r in build_requests(tr) if keep(r)]
    main, agents = [r for r in reqs if not r.agent], [r for r in reqs if r.agent]
    total = sum(r.cost for r in reqs)
    main_cost, agent_cost = sum(r.cost for r in main), sum(r.cost for r in agents)
    parts = {p: sum(r.parts()[p] for r in reqs) for p in PARTS}
    prs = _prs(reqs)
    causes = cold_causes(transcripts, keep)
    cold_cost = sum(r.write_cost for r in reqs if r.cold)
    unpriced = [r for r in reqs if not r.priced]
    return {
        "window": {
            "start": min((r.start for r in reqs), default=None),
            "end": max((r.end for r in reqs), default=None),
            "last_return": max((r.last_return for r in reqs), default=None),
        },
        "total_usd": total,
        "main": {**_side(main), "share": main_cost / total if total else 0.0},
        "agents": {
            **_side(agents),
            "share": agent_cost / total if total else 0.0,
            "by_type": _agent_types(agents),
        },
        "parts": parts,
        "active_hours": active_hours(main),
        "requests": {"main": len(main), "agents": len(agents), "total": len(reqs)},
        "prs": prs,
        "per_pr": {
            "cost": _per(total, len(prs)),
            "requests": _per(len(reqs), len(prs)),
            "agent_requests": _per(len(agents), len(prs)),
        },
        "agent_avg_context": _per(sum(r.context for r in agents), len(agents)),
        "cold": {
            "count": sum(c["count"] for c in causes.values()),
            "tokens": sum(c["tokens"] for c in causes.values()),
            "cost": cold_cost,
            "share": cold_cost / total if total else 0.0,
            "by_cause": dict(sorted(causes.items(), key=lambda kv: -kv[1]["cost"])),
        },
        "unpriced": {"requests": len(unpriced), "models": sorted({r.model for r in unpriced})},
    }


def pr_repositories(prs: list[str]) -> list[str]:
    """The distinct owner/repo of each PR URL, in order of first appearance."""
    matches = (PR_URL.match(url) for url in prs)
    return list(dict.fromkeys(match.group(1) for match in matches if match))


def cross_check(found: list[str], listed: list[str]) -> dict[str, list[str]]:
    """Compare PR URLs the transcripts say were opened with those `gh pr list` returned."""
    return {
        "only_transcripts": sorted(set(found) - set(listed)),
        "only_gh": sorted(set(listed) - set(found)),
        "both": sorted(set(found) & set(listed)),
    }
