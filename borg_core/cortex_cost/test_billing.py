"""Billing adapters operate offline in tests; collection is mocked at the wire."""

import socket
import subprocess
from datetime import datetime, timezone
from types import SimpleNamespace

import pytest

from borg_core.cortex_cost import accounting, billing, storage

NOW = datetime(2026, 10, 26, 12, tzinfo=timezone.utc)


def summary(amount):
    return accounting.summarize(
        [{"request_id": "id", "usage_date": "2026-10-26", "token_credits": amount, "credits_granular": {}}]
    )


def test_collection_replaces_window_instead_of_double_counting(tmp_path, monkeypatch):
    config, cache = tmp_path / "config.json", tmp_path / "cache.json"
    storage.atomic_json(config, {"accounts": [{"connection": "one"}]})
    monkeypatch.setattr(billing, "query_account", lambda *args: {"identity": "ORG.ONE", "summary": summary("2")})
    assert billing.collect(config, cache, NOW)["total_credits"] == "2"
    monkeypatch.setattr(billing, "query_account", lambda *args: {"identity": "ORG.ONE", "summary": summary("3")})
    assert billing.collect(config, cache, NOW)["total_credits"] == "3"
    assert cache.stat().st_mode & 0o777 == 0o600


def test_failure_preserves_last_good_data_without_claiming_current(tmp_path, monkeypatch):
    config, cache = tmp_path / "config.json", tmp_path / "cache.json"
    storage.atomic_json(config, {"accounts": [{"connection": "one"}]})
    monkeypatch.setattr(billing, "query_account", lambda *args: {"identity": "ORG.ONE", "summary": summary("2")})
    billing.collect(config, cache, NOW)

    def failed(*_args):
        raise RuntimeError("private provider error must not be persisted")

    monkeypatch.setattr(billing, "query_account", failed)
    result = billing.collect(config, cache, NOW)
    assert result["total_credits"] is None
    assert result["failed_connections"][0]["summary"]["total_credits"] == "2"
    assert "private provider error" not in cache.read_text()
    assert result["status"] == "degraded"


def test_cached_report_never_reaches_network_or_connector(tmp_path, monkeypatch):
    cache = tmp_path / "cache.json"

    def forbidden(*_args, **_kwargs):
        raise AssertionError("cached report cannot call external services")

    monkeypatch.setattr(socket, "create_connection", forbidden)
    monkeypatch.setattr(subprocess, "run", forbidden)
    monkeypatch.setattr(billing.importlib, "import_module", forbidden)
    result = billing.report(None, cache, NOW)
    assert result["total_credits"] is None
    assert result["status"] == "uncollected"
    assert not cache.exists()


def test_invalid_config_and_corrupt_cache_loud(tmp_path):
    path = tmp_path / "config.json"
    storage.atomic_json(path, {"accounts": [{"connection": "one", "password": "invented"}]})
    with pytest.raises(ValueError, match="only"):
        billing.config(path)
    path.write_text("bad json")
    with pytest.raises(ValueError, match="invalid JSON"):
        billing.report(None, path, NOW)
    with pytest.raises(ValueError, match="no billing connections"):
        billing.collect(None, tmp_path / "other", NOW)


def test_connector_uses_cli_filter_parameterized_window_and_limits(monkeypatch):
    calls = []

    class Cursor:
        description = [(name,) for name in ["REQUEST_ID", "USAGE_DATE", "TOKEN_CREDITS", "CREDITS_GRANULAR"]]

        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def execute(self, *args):
            calls.append(args)

        def fetchone(self):
            return ("ORG", "ACCOUNT")

        def fetchmany(self, limit):
            assert limit == billing.MAX_ROWS + 1
            return [("id", "2026-10-26", "2.000000001", {})] * 2

    connection = SimpleNamespace(cursor=Cursor, close=lambda: None)
    monkeypatch.setattr(
        billing.importlib, "import_module", lambda _: SimpleNamespace(connect=lambda **kwargs: connection)
    )
    result = billing.query_account("local", NOW, NOW)
    assert result["summary"]["total_credits"] == "2.000000001"
    assert calls[1] == (billing.USAGE_SQL, (NOW, NOW))
    assert "LOWER(interface) = 'cli'" in billing.USAGE_SQL
    assert "SUM(" not in billing.USAGE_SQL


def test_overlapping_rates_refused(tmp_path):
    rate = {"identity": "ORG.ONE", "start": "2026-01-01", "end": "2027-01-01", "currency": "USD", "per_credit": "2"}
    path = tmp_path / "config.json"
    storage.atomic_json(path, {"rates": [rate, rate]})
    with pytest.raises(ValueError, match="overlapping"):
        billing.config(path)
