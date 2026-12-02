"""Request identity, account identity, late data, and currency correctness."""

from datetime import datetime, timezone
from decimal import Decimal

import pytest

from borg_core.cortex_cost import accounting

NOW = datetime(2026, 10, 26, 12, tzinfo=timezone.utc)


def row(request="one", amount="1.000000001", day="2026-10-26"):
    return {
        "request_id": request,
        "usage_date": day,
        "token_credits": amount,
        "credits_granular": {"unknown-model": {"input": amount}},
    }


def account(connection="first", identity="ORG.ACCOUNT", amount="1.000000001"):
    return {
        "connection": connection,
        "identity": identity,
        "status": "ok",
        "collected_at": NOW.isoformat(),
        "summary": accounting.summarize([row(amount=amount)]),
    }


@pytest.mark.parametrize("value", [None, "NaN", "Infinity", "-1", True, "bad"])
def test_invalid_credit(value):
    with pytest.raises(ValueError):
        accounting.credit(value)


def test_duplicate_request_counted_once():
    result = accounting.summarize([row(), row(), row("two", "2")])
    assert Decimal(result["total_credits"]) == Decimal("3.000000001")
    assert result["request_count"] == 2
    assert result["model_reconciliation_credits"] == "0E-9"
    assert result["unattributed_credits"] == result["total_credits"]


def test_conflicting_duplicate_refused():
    with pytest.raises(ValueError, match="conflicting"):
        accounting.summarize([row(), row(amount="9")])


def test_model_components_separate_from_authoritative_total():
    source = row(amount="10")
    source["credits_granular"] = {"a": {"input": "2", "cache_read_input": "3"}, "b": {"output": "5"}}
    result = accounting.summarize([source])
    assert result["total_credits"] == "10"
    assert result["models"] == {"a": "5", "b": "5"}


def test_missing_request_identity_refused():
    with pytest.raises(ValueError, match="identity"):
        accounting.summarize([dict(row(), request_id=None)])


def test_two_connections_one_account_not_counted_twice():
    cache = {"schema_version": 1, "accounts": [account(), account("second")]}
    result = accounting.report(cache, {}, NOW)
    assert result["total_credits"] == "1.000000001"
    assert len(result["accounts"]) == 1
    assert result["currency"]["complete"] is False
    assert result["currency"]["known_amounts"] == {}


def test_two_accounts_counted_and_currency_effective_date():
    cache = {"schema_version": 1, "accounts": [account(), account("second", "ORG.SECOND", "2")]}
    rates = [
        {"identity": "ORG.ACCOUNT", "start": "2026-10-01", "end": "2026-11-01", "currency": "USD", "per_credit": "2"},
        {"identity": "ORG.SECOND", "start": "2026-10-01", "end": "2026-11-01", "currency": "USD", "per_credit": "3"},
    ]
    result = accounting.report(cache, {"rates": rates}, NOW)
    assert result["total_credits"] == "3.000000001"
    assert result["currency"]["known_amounts"] == {"USD": "8.000000002"}
    assert result["currency"]["complete"]


def test_failed_and_missing_accounts_are_not_zero():
    cache = {"schema_version": 1, "accounts": [{"connection": "first", "status": "failed"}]}
    result = accounting.report(cache, {"accounts": [{"connection": "first"}, {"connection": "second"}]}, NOW)
    assert result["total_credits"] is None
    assert result["coverage"] == "none"
    assert result["status"] == "degraded"
    assert result["missing_connections"] == ["second"]


def test_thresholds_use_actual_calendar_cycles():
    current = account()
    current["summary"] = accounting.summarize([row("old", "1000", "2026-10-25"), row("new", "2")])
    result = accounting.report(
        {"schema_version": 1, "accounts": [current]},
        {"thresholds": {"daily_warning_credits": "3", "weekly_warning_credits": "3"}},
        NOW,
    )
    assert result["daily_observed_credits"] == "2"
    assert result["weekly_observed_credits"] == "2"
    assert not result["warnings"]


def test_stale_and_conflicting_snapshots():
    current = account()
    current["collected_at"] = "2026-10-01T00:00:00+00:00"
    assert accounting.report({"schema_version": 1, "accounts": [current]}, {}, NOW)["stale"]
    with pytest.raises(ValueError, match="same account"):
        accounting.report({"schema_version": 1, "accounts": [account(), account("second", amount="2")]}, {}, NOW)
