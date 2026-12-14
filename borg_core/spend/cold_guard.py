"""The cold-return guard's decision, pure: transcript tail lines and a clock in, a verdict or None out.

A session is COLD when its last API call is older than the 1-hour cache and the context that call carried is large:
the next prompt then rewrites the whole context at the 1-hour cache-write price. Idle time and context size are DERIVED
here from the transcript's own lines (never passed in), so a test that wants a cold session writes timestamps and usage
lines. Directive: docs/plans/directives/2026-12-11-session-spend-cold-return-guard.md.
"""

from __future__ import annotations

import json
import re
from collections.abc import Iterable
from dataclasses import dataclass
from datetime import datetime

from borg_core.spend.parse import SYNTHETIC, parse_ts
from borg_core.spend.pricing import CACHE_TTL_S, PRICING_READ_ON, rate_for

IDLE_LIMIT_S = CACHE_TTL_S
CONTEXT_LIMIT_TOKENS = 120_000
RESEND_WINDOW_S = 600
_CHECKPOINT_STAMP = re.compile(r"^(\d{4}-\d{2}-\d{2})-(\d{2})(\d{2})(\d{2})")


@dataclass(frozen=True)
class Verdict:
    """One cold, large, priced session: what the hold message and the log row say."""

    idle_s: int
    context: int
    model: str
    cost_usd: float
    price_per_mtok: float


def last_call(lines: Iterable[str]) -> tuple[datetime, int, str] | None:
    """`(timestamp, context tokens, model)` of the last main-thread assistant line with usage, or None.

    Context is input plus cache read plus cache write. A cut or garbled line, a sidechain line, a synthetic message and
    a usage block with a non-integer count are skipped, so a bad tail yields None (fail open) and never a wrong number.
    """
    for line in reversed(list(lines)):
        try:
            entry = json.loads(line)
            message = entry["message"]
            usage = message["usage"]
            counts = [usage[k] for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens")]
            model = message["model"]
            stamp = parse_ts(entry["timestamp"])
        except (ValueError, KeyError, TypeError):
            continue
        if entry.get("type") != "assistant" or entry.get("isSidechain") or model == SYNTHETIC:
            continue
        if not all(isinstance(n, int) and not isinstance(n, bool) and n >= 0 for n in counts) or not isinstance(
            model, str
        ):
            continue
        return stamp, sum(counts), model
    return None


def verdict(lines: Iterable[str], now: datetime) -> Verdict | None:
    """The verdict when the session is cold, large and priced; None otherwise (every None is a pass)."""
    call = last_call(lines)
    if call is None:
        return None
    stamp, context, model = call
    idle_s = int((now - stamp).total_seconds())
    rate = rate_for(model)
    if idle_s <= IDLE_LIMIT_S or context <= CONTEXT_LIMIT_TOKENS or rate is None:
        return None
    return Verdict(idle_s, context, model, context * rate.write_1h / 1_000_000, rate.write_1h)


def checkpoint_age_s(name: str, now: datetime) -> int | None:
    """Seconds since the checkpoint's filename stamp (`YYYY-MM-DD-HHMMSS-<id>.md`, local), or None."""
    match = _CHECKPOINT_STAMP.match(name)
    if not match:
        return None
    try:
        written = datetime.fromisoformat(f"{match[1]}T{match[2]}:{match[3]}:{match[4]}").astimezone()
    except ValueError:
        return None
    return max(0, int((now - written).total_seconds()))


def _span(seconds: int) -> str:
    """`45 min`, `3 h` or `2 d`: coarse, because the message only needs the order of magnitude."""
    if seconds < 3600:
        return f"{max(1, seconds // 60)} min"
    if seconds < 86400:
        return f"{seconds // 3600} h"
    return f"{seconds // 86400} d"


def hold_message(found: Verdict, checkpoint_age: int | None, fresh: bool = False) -> str:
    """The four lines the user reads when the prompt is held (stderr of the exit-2 hook).

    `fresh` means the hold just wrote a checkpoint, so /clear restores that one and no age is quoted."""
    if fresh:
        where = "the checkpoint just written"
    elif checkpoint_age is not None:
        where = f"the newest checkpoint ({_span(checkpoint_age)} old)"
    else:
        where = "the newest checkpoint"
    return (
        f"borg cold-return guard: this session sat idle {found.idle_s // 60} min, past the 1-hour cache, and carries "
        f"{found.context // 1000}K tokens of context.\n"
        f"Sending now rewrites that context: about ${found.cost_usd:.2f} at list price "
        f"(${found.price_per_mtok:g} per MTok 1-hour cache write, read {PRICING_READ_ON}).\n"
        f"Cheap path: /clear restores {where}, then /borg-link.\n"
        f"To continue anyway, send any prompt within {RESEND_WINDOW_S // 60} minutes.\n"
    )
