"""The one price table: per-MTok list prices, every row with its source and the date it was read.

Rows are the 5.x list prices (Opus 5.5, Sonnet 5.5, Haiku 5.5, Fable 5.2) read from PRICING_SOURCE on PRICING_READ_ON.
Keys match by family, so an older generation is priced at its 5.x successor's rate.
Not modelled: Haiku 5.5's over-100K tier, and Fable 5.2's cache writes, which the page did not list and are taken
at the standard 1.25x (5-minute) and 2x (1-hour) multipliers of its input price.
A price literal anywhere else in `borg_core/` is a defect: read `rate_for`.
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
    ("opus", Rate(4, 20, 5, 8, 0.20)),
    ("sonnet", Rate(2, 10, 2.5, 4, 0.10)),
    ("haiku", Rate(0.10, 0.50, 0.125, 0.20, 0.01)),
    ("fable", Rate(8, 40, 10, 16, 0.20)),
)


def rate_for(model: str) -> Rate | None:
    """The rate for a model id by family substring, or None when the model is unknown (never priced as zero)."""
    lowered = model.lower()
    for family, rate in RATES:
        if family in lowered:
            return rate
    return None
