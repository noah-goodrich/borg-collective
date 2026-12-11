"""The one price table: per-MTok prices, every row with its source and the date it was checked.

The rows are STAND-INS copied from the token-cost skill table (#563), not the 5.x list prices: checked against
PRICING_SOURCE on PRICING_READ_ON and found stale (Opus 5.5 lists an $8 1-hour write, not $10). A follow-up PR
replaces them. A price literal anywhere else in `borg_core/` is a defect: read `rate_for`.
`CACHE_TTL_S` is the 1-hour cache the cold-return guard's idle line is tied to.
"""

from __future__ import annotations

from dataclasses import dataclass

COLD_WRITE_TOKENS = 40_000
CACHE_TTL_S = 3600
PRICING_SOURCE = "https://platform.claude.com/docs/en/about-claude/pricing"
PRICING_READ_ON = "2026-12-11"


@dataclass(frozen=True)
class Rate:
    """USD per million tokens."""

    fresh: float
    out: float
    write_5m: float
    write_1h: float
    read: float
    source: str = PRICING_SOURCE
    read_on: str = PRICING_READ_ON


RATES = (
    ("opus", Rate(5, 25, 6.25, 10, 0.50)),
    ("sonnet", Rate(3, 15, 3.75, 6, 0.30)),
    ("haiku", Rate(1, 5, 1.25, 2, 0.10)),
    ("fable", Rate(10, 50, 12.5, 20, 1)),
)


def rate_for(model: str) -> Rate | None:
    """The rate for a model id by family substring, or None when the model is unknown (never priced as zero)."""
    lowered = model.lower()
    for family, rate in RATES:
        if family in lowered:
            return rate
    return None
