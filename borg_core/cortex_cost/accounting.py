"""Pure request-level accounting; credits are authoritative and prices never guessed."""

from __future__ import annotations

import json
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation
from typing import Any

COMPONENTS = ("input", "output", "cache_read_input", "cache_write_input")


def credit(value: Any) -> Decimal:
    """Require finite, nonnegative credits without leaking raw values in errors."""
    try:
        number = Decimal(str(value))
    except (InvalidOperation, ValueError) as exc:
        raise ValueError("invalid credit amount") from exc
    if not Decimal.is_finite(number) or number < 0:
        raise ValueError("credit amount must be finite and nonnegative")
    return number


def summarize(rows: list[dict]) -> dict:
    """Deduplicate requests BEFORE aggregating; conflicting duplicates fail loudly."""
    requests: dict[str, dict] = {}
    daily: dict[str, Decimal] = {}
    models: dict[str, Decimal] = {}
    for row in rows:
        request = row.get("request_id")
        if not isinstance(request, str) or not request:
            raise ValueError("request identity is missing")
        normalized = _normalize(row)
        if request in requests:
            if requests[request] != normalized:
                raise ValueError("conflicting duplicate request")
            continue
        requests[request] = normalized
        day = normalized["usage_date"]
        daily[day] = daily.get(day, Decimal(0)) + credit(normalized["credits"])
        for model, amount in normalized["models"].items():
            models[model] = models.get(model, Decimal(0)) + credit(amount)
    total = sum(daily.values(), Decimal(0))
    model_total = sum(models.values(), Decimal(0))
    return {
        "total_credits": str(total),
        "request_count": len(requests),
        "daily": {key: str(value) for key, value in sorted(daily.items())},
        "models": {key: str(value) for key, value in sorted(models.items())},
        "model_reconciliation_credits": str(total - model_total),
        "unattributed_credits": str(total),
        "session_attribution": "unavailable; no verified session mapping collected",
    }


def _normalize(row: dict) -> dict:
    day = date.fromisoformat(str(row.get("usage_date", ""))).isoformat()
    granular = row.get("credits_granular") or {}
    if isinstance(granular, str):
        granular = json.loads(granular)
    if not isinstance(granular, dict):
        raise ValueError("invalid model-credit breakdown")
    models = {}
    for model, components in granular.items():
        if not isinstance(components, dict):
            raise ValueError("invalid model-credit components")
        models[model] = str(sum((credit(components.get(key, 0)) for key in COMPONENTS), Decimal(0)))
    return {"usage_date": day, "credits": str(credit(row.get("token_credits"))), "models": models}


def _stale(timestamp: str, now: datetime) -> bool:
    try:
        instant = datetime.fromisoformat(timestamp)
        if instant.tzinfo is None:
            return True
        age = (now - instant).total_seconds()
        return age < 0 or age > 48 * 3600
    except (TypeError, ValueError):
        return True


def _currency(accounts: list[dict], rates: list[dict]) -> dict:
    converted: dict[str, Decimal] = {}
    unknown = []
    for account in accounts:
        identity = account["identity"]
        for day, amount in account["summary"]["daily"].items():
            matches = [rate for rate in rates if rate["identity"] == identity and rate["start"] <= day < rate["end"]]
            if len(matches) != 1:
                unknown.append(f"{identity}:{day}")
                continue
            rate = matches[0]
            currency = rate["currency"]
            converted[currency] = converted.get(currency, Decimal(0)) + credit(amount) * credit(rate["per_credit"])
    return {
        "known_amounts": {key: str(value) for key, value in converted.items()},
        "complete": not unknown,
        "unknown_account_days": unknown,
    }


def _unique_accounts(eligible: list[dict]) -> tuple[list[dict], list[str]]:
    unique: dict[str, dict] = {}
    failed = []
    for account in eligible:
        if account.get("status") != "ok":
            failed.append(account.get("connection", "unknown"))
            continue
        identity = account.get("identity")
        if not identity:
            raise ValueError("billing cache lacks account identity")
        if identity in unique and unique[identity]["summary"] != account["summary"]:
            raise ValueError("conflicting snapshots for the same account")
        unique[identity] = account
    return list(unique.values()), failed


def _cycles(accounts: list[dict], thresholds: dict, now: datetime) -> dict:
    daily: dict[str, Decimal] = {}
    for account in accounts:
        for day, amount in account["summary"]["daily"].items():
            daily[day] = daily.get(day, Decimal(0)) + credit(amount)
    today = now.astimezone(timezone.utc).date()
    monday = today - timedelta(days=date.weekday(today))
    today_credits = daily.get(str(today), Decimal(0))
    week_credits = sum((value for day, value in daily.items() if str(monday) <= day <= str(today)), Decimal(0))
    warnings = []
    for cycle, value in (("daily", today_credits), ("weekly", week_credits)):
        limit = thresholds.get(f"{cycle}_warning_credits")
        if limit is not None and value >= credit(limit):
            warnings.append(f"{cycle} observed credits exceed warning threshold")
    return {
        "daily_observed_credits": str(today_credits),
        "weekly_observed_credits": str(week_credits),
        "warnings": warnings,
        "thresholds_configured": any(value is not None for value in thresholds.values()),
    }


def report(cache: dict, config: dict, now: datetime) -> dict:
    """Return deduplicated account totals with explicit freshness and coverage."""
    if not cache:
        return {
            "status": "uncollected",
            "coverage": "none",
            "total_credits": None,
            "warnings": ["No billing cache; collect explicitly."],
            "accounts": [],
        }
    if cache.get("schema_version") != 1 or not isinstance(cache.get("accounts"), list):
        raise ValueError("unsupported billing cache")
    expected = {row["connection"] for row in config.get("accounts", [])}
    eligible = [row for row in cache["accounts"] if not expected or row.get("connection") in expected]
    accounts, failed = _unique_accounts(eligible)
    missing = expected - {row.get("connection") for row in eligible}
    total = sum((credit(row["summary"]["total_credits"]) for row in accounts), Decimal(0))
    cycles = _cycles(accounts, config.get("thresholds", {}), now)
    stale = any(_stale(row.get("collected_at", ""), now) for row in accounts)
    degraded = bool(failed or missing or stale or not accounts)
    if degraded:
        cycles["warnings"].append("Billing coverage is incomplete or stale; amounts are not a current spending limit.")
    return {
        "status": "degraded" if degraded else "ok",
        "coverage": "none" if not accounts else "partial" if failed or missing else "complete",
        "stale": stale,
        "window_start": cache.get("window_start"),
        "window_end": cache.get("window_end"),
        "total_credits": str(total) if accounts else None,
        **cycles,
        "enforcement": "unconfigured; warning thresholds only",
        "currency": _currency(accounts, config.get("rates", [])),
        "accounts": accounts,
        "failed_connections": [row for row in eligible if row.get("status") != "ok"],
        "missing_connections": sorted(missing),
        "source": "SNOWFLAKE.ACCOUNT_USAGE.SNOWFLAKE_COCO_USAGE_HISTORY; CLI; all users of configured accounts",
    }
