"""Direct read-only billing collection; cached display never imports a connector."""

from __future__ import annotations

import importlib
from datetime import date, datetime, time, timedelta, timezone
from pathlib import Path
from typing import Any

from borg_core.cortex_cost import accounting, storage

MAX_ROWS = 100_000
USAGE_SQL = """SELECT request_id,
       TO_CHAR(CONVERT_TIMEZONE('UTC', usage_time)::DATE, 'YYYY-MM-DD') AS usage_date,
       token_credits, credits_granular
FROM snowflake.account_usage.snowflake_coco_usage_history
WHERE usage_time >= %s AND usage_time < %s
  AND LOWER(interface) = 'cli'
ORDER BY usage_time, request_id
LIMIT 100001"""
IDENTITY_SQL = "SELECT CURRENT_ORGANIZATION_NAME(), CURRENT_ACCOUNT()"


def config(path: Path | None) -> dict:
    """Read private connection names, dates and rates; reject credential fields."""
    value = storage.read_json(path, missing={}) if path else {}
    if not set(value) <= {"accounts", "lookback_days", "rates", "thresholds"}:
        raise ValueError("billing config supports accounts, lookback_days, rates, thresholds only")
    days = value.get("lookback_days", 7)
    if not isinstance(days, int) or isinstance(days, bool) or not 1 <= days <= 30:
        raise ValueError("lookback_days must be 1..30")
    _validate_accounts(value.get("accounts", []))
    _validate_rates(value.get("rates", []))
    thresholds = value.get("thresholds", {})
    if not isinstance(thresholds, dict) or not set(thresholds) <= {"daily_warning_credits", "weekly_warning_credits"}:
        raise ValueError("unknown warning threshold")
    for amount in thresholds.values():
        if amount is not None:
            accounting.credit(amount)
    return value


def _validate_accounts(accounts: Any) -> None:
    if not isinstance(accounts, list) or len(accounts) > 10:
        raise ValueError("accounts must be a list of at most ten connections")
    for account in accounts:
        if not isinstance(account, dict) or set(account) != {"connection"}:
            raise ValueError("each account must contain only its local connection name")
        if not isinstance(account["connection"], str) or not account["connection"].strip():
            raise ValueError("connection names must be nonempty")
    if len({row["connection"] for row in accounts}) != len(accounts):
        raise ValueError("duplicate connection names")


def _validate_rates(rates: Any) -> None:
    if not isinstance(rates, list):
        raise ValueError("rates must be a list")
    for rate in rates:
        if not isinstance(rate, dict) or set(rate) != {"identity", "start", "end", "currency", "per_credit"}:
            raise ValueError("rate needs identity, start, end, currency, per_credit")
        start, end = date.fromisoformat(rate["start"]), date.fromisoformat(rate["end"])
        if start >= end or not isinstance(rate["identity"], str):
            raise ValueError("invalid rate interval/identity")
        if not isinstance(rate["currency"], str) or len(rate["currency"]) != 3:
            raise ValueError("currency must be a three-character code")
        accounting.credit(rate["per_credit"])
    for index, left in enumerate(rates):
        for right in rates[index + 1 :]:
            if left["identity"] == right["identity"] and max(left["start"], right["start"]) < min(
                left["end"], right["end"]
            ):
                raise ValueError("overlapping currency rate intervals")


def query_account(connection_name: str, start: datetime, end: datetime) -> dict:
    """Fetch pinned usage columns with parameters; no AI function or natural-language call."""
    connector = importlib.import_module("snowflake.connector")
    # JUSTIFICATION: The optional connector is used only at this I/O boundary.
    connection = connector.connect(  # pylint: disable=clean-arch-demeter
        connection_name=connection_name,
        login_timeout=15,
        network_timeout=30,
        session_parameters={"TIMEZONE": "UTC", "STATEMENT_TIMEOUT_IN_SECONDS": 60},
    )
    try:
        with connection.cursor() as cursor:
            cursor.execute(IDENTITY_SQL)
            identity = cursor.fetchone()
            if not identity or not all(identity):
                raise ValueError("account identity unavailable")
            cursor.execute(USAGE_SQL, (start, end))
            columns = [column[0].lower() for column in cursor.description]
            rows = cursor.fetchmany(MAX_ROWS + 1)
            if len(rows) > MAX_ROWS:
                raise ValueError("billing row limit exceeded; reduce lookback_days")
            summary = accounting.summarize([dict(zip(columns, row)) for row in rows])
            return {"identity": ".".join(str(part) for part in identity), "summary": summary}
    finally:
        # JUSTIFICATION: Release the third-party connection owned by this I/O function.
        connection.close()  # pylint: disable=clean-arch-demeter


def collect(config_path: Path | None, state_path: Path, now: datetime | None = None) -> dict:
    """Replace the entire bounded window so late data never duplicates earlier totals."""
    settings = config(config_path)
    if not settings.get("accounts"):
        raise ValueError("no billing connections configured; no queries were run")
    instant = now or datetime.now(timezone.utc)
    if instant.tzinfo is None:
        raise ValueError("collection time must include a timezone")
    instant = datetime.astimezone(instant, timezone.utc)
    start = datetime.combine(
        datetime.date(instant) - timedelta(days=settings.get("lookback_days", 7) - 1), time.min, timezone.utc
    )
    with storage.locked(state_path.with_suffix(".lock")):
        previous = storage.read_json(state_path, missing={})
        saved = {row["connection"]: row for row in previous.get("accounts", [])}
        accounts = []
        for account in settings["accounts"]:
            name = account["connection"]
            try:
                result = query_account(name, start, instant)
                result.update(connection=name, status="ok", collected_at=datetime.isoformat(instant))
            # JUSTIFICATION: Isolate provider failures per account and suppress potentially secret exception text.
            except Exception as exc:  # pylint: disable=broad-exception-caught
                # Isolate accounts; provider exception text may contain credentials.
                result = {
                    **saved.get(name, {}),
                    "connection": name,
                    "status": "failed",
                    "error_type": type(exc).__name__,
                    "attempted_at": datetime.isoformat(instant),
                }
            accounts.append(result)
        cache = {
            "schema_version": 1,
            "window_start": datetime.isoformat(start),
            "window_end": datetime.isoformat(instant),
            "accounts": accounts,
        }
        storage.atomic_json(state_path, cache)
    return accounting.report(cache, settings, instant)


def report(config_path: Path | None, state_path: Path, now: datetime | None = None) -> dict:
    """Read a private cache only; missing/corrupt data never appears as zero spend."""
    settings = config(config_path)
    cache = storage.read_json(state_path, missing={})
    return accounting.report(cache, settings, now or datetime.now(timezone.utc))
