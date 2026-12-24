"""Tests for the canary fix-PR `borg next` row: the pure decisions (canaryrow) and the fail-open read (shell)."""

from __future__ import annotations

import ast
import json
import os
import stat
from pathlib import Path

import pytest

from borg_core import paths
from borg_core.nextpick import canaryrow, shell


def state(version="2.1.5", status="pr_open", pr_url="https://example.test/pr/1", log="/x/fix.log", **over):
    out = {"version": version, "status": status, "pr_url": pr_url, "log": log, "updated_at": "2026-12-23T00:00:00Z"}
    out.update(over)
    return out


def items(states, launcher=None):
    return canaryrow.canary_items([canaryrow.fix_state(s) for s in states if canaryrow.fix_state(s)], launcher)


def test_pr_open_raises_a_you_row_naming_version_and_pr():
    (item,) = items([state()])
    assert item == {
        "text": "Review the canary fix PR for Claude Code 2.1.5: https://example.test/pr/1",
        "owner": "YOU",
    }


@pytest.mark.parametrize("status", ["no_pr", "launch_failed"])
def test_no_pr_and_launch_failed_name_the_log(status):
    (item,) = items([state(status=status, pr_url="", log="/s/canary/fix-2.1.5.log")])
    assert item["owner"] == "YOU"
    assert item["text"] == "Canary fix worker for Claude Code 2.1.5 opened no PR: /s/canary/fix-2.1.5.log"


def test_running_raises_no_row():
    assert items([state(status="running", pr_url="")]) == []


@pytest.mark.parametrize(
    "launcher,shown", [("2.1.4", True), (None, True), ("2.1.5", False), ("2.1.6", False), ("2.2.0", False)]
)
def test_a_version_the_launcher_runs_or_has_passed_is_suppressed(launcher, shown):
    assert bool(items([state(version="2.1.5")], launcher)) is shown


def test_version_comparison_is_numeric_not_lexical():
    assert items([state(version="2.1.10")], "2.1.9") != []
    assert items([state(version="2.1.9")], "2.1.10") == []


@pytest.mark.parametrize(
    "bad",
    [
        None,
        [],
        "x",
        {},
        state(version=""),
        state(version="latest"),
        state(version="2.1.5\n"),
        state(version=215),
        state(status="weird"),
        state(status=None),
        state(pr_url=None),
        state(log=3),
    ],
)
def test_malformed_documents_are_not_fix_states(bad):
    assert canaryrow.fix_state(bad) is None


def test_unknown_keys_are_ignored():
    assert canaryrow.fix_state(state(extra=1)) is not None


def test_several_versions_give_one_row_each_newest_first():
    got = items(
        [state("2.1.5"), state("2.1.10", status="no_pr", pr_url=""), state("2.0.9"), state("2.1.6", status="running")]
    )
    assert [i["text"].split("Claude Code ")[1].split(" ")[0].rstrip(":") for i in got] == ["2.1.10", "2.1.5", "2.0.9"]


def test_canaryrow_imports_only_pure_modules():
    tree = ast.parse(Path(canaryrow.__file__).read_text())
    roots = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            roots.update(a.name.split(".")[0] for a in node.names)
        elif isinstance(node, ast.ImportFrom):
            roots.add((node.module or "").split(".")[0])
    assert roots == {"__future__", "re", "typing"}


# ── the shell read ────────────────────────────────────────────────────────────────────────────


def write_fix(version: str, text: str) -> Path:
    target = shell.canary_dir() / f"fix-{version}.json"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(text)
    return target


def test_the_state_dir_is_under_the_state_root():
    assert shell.canary_dir() == paths.state_root() / "canary"


def test_the_shell_reads_real_files(monkeypatch):
    monkeypatch.setattr(shell, "launcher_version", lambda: "2.1.4")
    write_fix("2.1.5", json.dumps(state()))
    got = shell.canary_items()
    assert [i["text"] for i in got] == ["Review the canary fix PR for Claude Code 2.1.5: https://example.test/pr/1"]


def test_an_unreadable_launcher_still_shows_the_row(monkeypatch):
    monkeypatch.setattr(shell, "launcher_version", lambda: None)
    write_fix("2.1.5", json.dumps(state()))
    assert len(shell.canary_items()) == 1


def test_the_launcher_version_suppresses_through_the_shell(monkeypatch):
    monkeypatch.setattr(shell, "launcher_version", lambda: "2.1.5")
    write_fix("2.1.5", json.dumps(state()))
    assert shell.canary_items() == []


@pytest.mark.parametrize("text", ["", "{", "[]", "null", '{"version": "2.1.5"}', "\x00\xff"])
def test_a_malformed_file_is_skipped_and_good_ones_still_show(monkeypatch, text):
    monkeypatch.setattr(shell, "launcher_version", lambda: None)
    write_fix("2.1.4", text)
    write_fix("2.1.5", json.dumps(state()))
    assert len(shell.canary_items()) == 1


def test_an_unreadable_file_is_skipped(monkeypatch):
    monkeypatch.setattr(shell, "launcher_version", lambda: None)
    target = write_fix("2.1.5", json.dumps(state()))
    target.chmod(0)
    if os.access(target, os.R_OK):
        pytest.skip("running as root: chmod 0 does not hide the file")
    try:
        assert shell.canary_items() == []
    finally:
        target.chmod(stat.S_IRUSR | stat.S_IWUSR)


def test_a_missing_dir_gives_no_row_and_a_broken_reader_never_raises(monkeypatch):
    assert shell.canary_items() == []
    monkeypatch.setattr(shell, "canary_dir", lambda: (_ for _ in ()).throw(RuntimeError("boom")))
    assert shell.canary_items() == []


def test_launcher_version_honours_the_env_launcher_and_reads_the_first_triple(monkeypatch, tmp_path):
    fake = tmp_path / "fake-claude"
    fake.write_text("#!/bin/sh\necho '2.3.4 (Claude Code)'\n")
    fake.chmod(0o755)
    monkeypatch.setenv("BORG_CANARY_LAUNCHER", str(fake))
    assert shell.launcher_version() == "2.3.4"


def test_launcher_version_is_none_when_unreadable(monkeypatch, tmp_path):
    monkeypatch.setenv("BORG_CANARY_LAUNCHER", str(tmp_path / "absent"))
    assert shell.launcher_version() is None
    fake = tmp_path / "noversion"
    fake.write_text("#!/bin/sh\necho hello\n")
    fake.chmod(0o755)
    monkeypatch.setenv("BORG_CANARY_LAUNCHER", str(fake))
    assert shell.launcher_version() is None


def test_launcher_version_times_out_to_none(monkeypatch, tmp_path):
    fake = tmp_path / "slow"
    fake.write_text("#!/bin/sh\nexec sleep 30\n")
    fake.chmod(0o755)
    monkeypatch.setenv("BORG_CANARY_LAUNCHER", str(fake))
    monkeypatch.setattr(shell, "LAUNCHER_TIMEOUT", 0.3)
    assert shell.launcher_version() is None


def test_queen_owned_carries_the_canary_row(monkeypatch):
    monkeypatch.setattr(shell.link_shell, "read_latest_checkpoint", lambda _s: ("", None))
    monkeypatch.setattr(shell, "launcher_version", lambda: None)
    write_fix("2.1.5", json.dumps(state()))
    got = shell.queen_owned()
    assert [i["owner"] for i in got["queen"]["items"]] == ["YOU"]
    assert "Claude Code 2.1.5" in got["queen"]["items"][0]["text"]
