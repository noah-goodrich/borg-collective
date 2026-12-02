"""Offline policy and install contracts; no real user files are touched."""

import copy
import json
import socket
import subprocess

import pytest

from borg_core.cortex_cost import cli, install, policy, storage


@pytest.fixture
def document():
    return {
        "schema_version": 1,
        "settings": copy.deepcopy(policy.DEFAULT_SETTINGS),
        "limits": policy.DEFAULT_LIMITS.copy(),
    }


@pytest.fixture(autouse=True)
def no_inference(monkeypatch):
    def refuse(*_args, **_kwargs):
        raise AssertionError("policy path attempted network or subprocess")

    monkeypatch.setattr(socket, "create_connection", refuse)
    monkeypatch.setattr(subprocess, "run", refuse)
    monkeypatch.setattr(subprocess, "Popen", refuse)


@pytest.mark.parametrize(
    "key,value",
    [
        ("autoCompactThreshold", 7),
        ("autoCompactThreshold", True),
        ("autoCompactThreshold", float("nan")),
        ("model", "auto-intelligent"),
        ("model", "inherit"),
        ("model", "a; bad"),
        ("maxAgentsPerSession", 0),
        ("maxAgentsPerSession", True),
        ("agentMode", "unknown"),
        ("alwaysShowContextUsage", 1),
        ("contextUsageFormat", "unknown"),
    ],
)
def test_invalid_setting(document, key, value):
    document["settings"][key] = value
    with pytest.raises(ValueError):
        policy.validate(document)


def test_no_unknown_keys_or_secrets(document):
    document["settings"]["cortexAgentConnectionName"] = "private"
    with pytest.raises(ValueError):
        policy.validate(document)


def test_validation_is_independent(document):
    result = policy.validate(document)
    result["settings"]["env"]["CORTEX_THINKING_EFFORT"] = "low"
    assert document["settings"]["env"]["CORTEX_THINKING_EFFORT"] == "medium"


def test_install_idempotent_and_rollback_preserves_other_edits(tmp_path, document):
    target, receipt = tmp_path / "settings.json", tmp_path / "state/installation.json"
    original = {
        "model": "old-model",
        "env": {"OTHER": "keep"},
        "permissions": {"allow": ["Read"]},
        "cortexAgentConnectionName": "local-account",
    }
    storage.atomic_json(target, original)
    assert install.install(document, target, receipt)["status"] == "installed"
    first = (target.read_bytes(), receipt.read_bytes(), target.stat().st_mtime_ns, receipt.stat().st_mtime_ns)
    assert install.install(document, target, receipt)["status"] == "unchanged"
    assert first == (target.read_bytes(), receipt.read_bytes(), target.stat().st_mtime_ns, receipt.stat().st_mtime_ns)
    current = storage.read_json(target)
    current["theme"] = "new-theme"
    storage.atomic_json(target, current)
    install.rollback(target, receipt)
    assert storage.read_json(target) == dict(original, theme="new-theme")
    assert install.rollback(target, receipt)["status"] == "unchanged"


def test_symlink_not_replaced(tmp_path, document):
    target, link, receipt = tmp_path / "real.json", tmp_path / "settings.json", tmp_path / "receipt.json"
    storage.atomic_json(target, {"theme": "dark"})
    link.symlink_to(target.name)
    install.install(document, link, receipt)
    assert link.is_symlink()
    assert storage.read_json(target)["model"] == document["settings"]["model"]
    assert target.stat().st_mode & 0o777 == 0o600


def test_reject_malformed_and_invalid_policy_before_write(tmp_path, document):
    target, receipt = tmp_path / "settings.json", tmp_path / "receipt.json"
    target.write_text("{bad")
    with pytest.raises(ValueError):
        install.install(document, target, receipt)
    assert target.read_text() == "{bad"
    assert not receipt.exists()
    document["settings"]["autoCompactThreshold"] = 7
    with pytest.raises(ValueError):
        install.install(document, target, receipt)
    assert not receipt.exists()


def test_rollback_refuses_owned_drift(tmp_path, document):
    target, receipt = tmp_path / "settings.json", tmp_path / "receipt.json"
    install.install(document, target, receipt)
    current = storage.read_json(target)
    current["model"] = "another-model"
    storage.atomic_json(target, current)
    with pytest.raises(ValueError, match="later edits"):
        install.rollback(target, receipt)
    assert storage.read_json(target)["model"] == "another-model"


def test_crash_after_settings_write_recovers(tmp_path, document, monkeypatch):
    target, receipt = tmp_path / "settings.json", tmp_path / "receipt.json"
    real_write = storage.atomic_json

    def interrupt(path, data):
        if path == receipt and data.get("status") == "installed":
            raise OSError("simulated crash")
        real_write(path, data)

    monkeypatch.setattr(storage, "atomic_json", interrupt)
    with pytest.raises(OSError):
        install.install(document, target, receipt)
    assert storage.read_json(receipt)["status"] == "pending"
    monkeypatch.setattr(storage, "atomic_json", real_write)
    install.install(document, target, receipt)
    install.rollback(target, receipt)
    assert storage.read_json(target) == {}


def test_doctor_is_read_only(tmp_path, document):
    target, receipt = tmp_path / "missing/settings.json", tmp_path / "missing/receipt.json"
    result = install.doctor(document, target, receipt)
    assert result["status"] == "drift"
    assert "unconfigured" in result["spending_enforcement"]
    assert not target.parent.exists()


@pytest.mark.parametrize("username", ["alice", "different user"])
def test_portable_locations(tmp_path, monkeypatch, username):
    home = tmp_path / username
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("XDG_CONFIG_HOME", str(home / "config"))
    monkeypatch.setenv("XDG_STATE_HOME", str(home / "state"))
    monkeypatch.setenv("SNOWFLAKE_HOME", str(home / "snow"))
    paths = storage.locations()
    assert paths["policy"] == home / "config/dotfiles/cortex/cost-policy.json"
    assert paths["settings"] == home / "snow/cortex/settings.json"
    assert paths["receipt"] == home / "state/borg/cortex-cost/installation.json"


def test_cli_offline(tmp_path, document, capsys):
    source, target, receipt = (tmp_path / name for name in ["policy.json", "settings.json", "receipt.json"])
    storage.atomic_json(source, document)
    options = ["--policy", str(source), "--settings", str(target), "--receipt", str(receipt)]
    assert cli.main(["policy", "check", *options]) == 0
    assert json.loads(capsys.readouterr().out)["status"] == "valid"
    assert not target.exists()
    assert cli.main(["policy", "install", *options]) == 0
    assert cli.main(["doctor", *options]) == 0


def test_lock_conflict(tmp_path):
    with storage.locked(tmp_path / "lock"):
        with pytest.raises(ValueError, match="another cost-policy"):
            with storage.locked(tmp_path / "lock"):
                pass
