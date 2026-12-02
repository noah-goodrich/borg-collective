"""Prove launch bounds without creating an inference session."""

import copy
import subprocess
from types import SimpleNamespace

import pytest

from borg_core.cortex_cost import execution, install, policy, storage


@pytest.fixture
def setup(tmp_path, monkeypatch):
    home = tmp_path / "user"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    for key in (
        "CORTEX_AGENT_MODEL",
        "CORTEX_THINKING_EFFORT",
        "CORTEX_AGENT_SUMMARIZATION_TRIGGER_THRESHOLD",
        "CORTEX_ENABLE_1M_CONTEXT",
        "CORTEX_CODE_EXPERIMENTAL_FEATURES",
        "CORTEX_MAX_ITERATIONS",
    ):
        monkeypatch.delenv(key, raising=False)
    document = {
        "schema_version": 1,
        "settings": copy.deepcopy(policy.DEFAULT_SETTINGS),
        "limits": policy.DEFAULT_LIMITS.copy(),
    }
    settings = home / "settings.json"
    state = home / "state"
    install.install(document, settings, state / "installation.json")
    return document, settings, home, state


def test_argv_pins_and_disables_unverified_workers(setup):
    document, settings, cwd, _ = setup
    result = execution.prepare(document, settings, cwd)
    argv = result["argv"]
    assert argv[argv.index("--model") + 1] == "claude-sonnet-4-6"
    assert argv[argv.index("--effort") + 1] == "medium"
    assert argv[argv.index("--max-turns") + 1] == "30"
    assert "spawn_teammate" in argv
    assert "task" in argv
    assert result["auto_wake"] == "disabled"


@pytest.mark.parametrize("flag", ["model", "effort"])
def test_premium_exception_is_explicit(setup, flag):
    document, settings, cwd, _ = setup
    value = "other-explicit-model" if flag == "model" else "high"
    with pytest.raises(ValueError, match="allow-premium"):
        execution.prepare(document, settings, cwd, **{flag: value})
    prepared = execution.prepare(document, settings, cwd, premium=True, **{flag: value})
    assert value in prepared["argv"]
    assert storage.read_json(settings) == document["settings"]


def test_resume_is_explicit_uuid_and_still_pinned(setup):
    document, settings, cwd, _ = setup
    with pytest.raises(ValueError, match="exact session UUID"):
        execution.prepare(document, settings, cwd, resume="last")
    session = "12345678-1234-4234-8234-123456789abc"
    argv = execution.prepare(document, settings, cwd, resume=session)["argv"]
    assert argv[-2:] == ["--resume", session]
    assert "--model" in argv


def test_conflicting_project_env_and_settings_refused(setup, monkeypatch):
    document, settings, cwd, _ = setup
    storage.atomic_json(cwd / ".cortex/settings.json", {"model": "other-explicit-model"})
    with pytest.raises(ValueError, match="overrides"):
        execution.prepare(document, settings, cwd)
    (cwd / ".cortex/settings.json").unlink()
    monkeypatch.setenv("CORTEX_ENABLE_1M_CONTEXT", "1")
    with pytest.raises(ValueError, match="CORTEX_ENABLE_1M_CONTEXT"):
        execution.prepare(document, settings, cwd)


def test_harmless_project_permissions_preserved(setup):
    document, settings, cwd, _ = setup
    storage.atomic_json(cwd / ".claude/settings.json", {"permissions": {"deny": ["Bash(rm *)"]}})
    execution.prepare(document, settings, cwd)


def test_binary_capabilities_without_model(monkeypatch):
    monkeypatch.setattr(execution.shutil, "which", lambda _: "/test/cortex")
    calls = []

    def run(argv, **kwargs):
        calls.append(argv)
        return SimpleNamespace(returncode=0, stdout=" ".join(execution.REQUIRED_FLAGS))

    monkeypatch.setattr(subprocess, "run", run)
    assert execution.verify_binary("cortex") == "/test/cortex"
    assert calls == [["/test/cortex", "--help"]]


def test_missing_flags_refused(monkeypatch):
    monkeypatch.setattr(execution.shutil, "which", lambda _: "/test/cortex")
    monkeypatch.setattr(subprocess, "run", lambda *args, **kwargs: SimpleNamespace(returncode=0, stdout="old help"))
    with pytest.raises(ValueError, match="lacks required"):
        execution.verify_binary("cortex")


def test_failure_does_not_retry(setup, monkeypatch):
    document, settings, cwd, state = setup
    prepared = execution.prepare(document, settings, cwd)
    monkeypatch.setattr(execution, "verify_binary", lambda _: "/test/cortex")
    calls = []

    def failed(argv, **kwargs):
        calls.append(argv)
        return SimpleNamespace(returncode=1)

    monkeypatch.setattr(subprocess, "run", failed)
    assert execution.run(prepared, state) == 1
    assert len(calls) == 1
    jobs = list((state / "jobs").glob("*.json"))
    assert storage.read_json(jobs[0])["status"] == "failed"
    assert not execution.wake_allowed(cwd, state)


def test_terminal_job_refuses_resume(setup, monkeypatch):
    document, settings, cwd, state = setup
    session = "12345678-1234-4234-8234-123456789abc"
    storage.atomic_json(state / "jobs" / f"{session}.json", {"status": "cost_stopped"})
    monkeypatch.setattr(execution, "verify_binary", lambda _: "/test/cortex")
    prepared = execution.prepare(document, settings, cwd, resume=session)
    with pytest.raises(ValueError, match="stopped"):
        execution.run(prepared, state, resume=session)


def test_legacy_wake_unchanged(tmp_path):
    assert execution.wake_allowed(tmp_path, tmp_path / "state")
    assert not (tmp_path / "state").exists()
