"""Tests for the chores reviewer: output parsing, the nested command's isolation, and `borg chores run` end to end
against a fake `claude` on PATH. Tier 1: no model and no network; no live call is made here."""

from __future__ import annotations

import json
import subprocess
import time
from pathlib import Path

import pytest

from borg_core.chores import cli, review


def _git(repo: Path, *args: str) -> None:
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True)


@pytest.fixture(autouse=True)
def _hermetic(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.delenv("BORG_CHORES_REVIEW", raising=False)


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    r = tmp_path / "fixture"
    r.mkdir()
    _git(r, "init", "-q", "-b", "main")
    (r / "a.py").write_text("x = 1\n", encoding="utf-8")
    _git(r, "add", "-A")
    _git(r, "commit", "-qm", "base")
    _git(r, "checkout", "-q", "-b", "feat/x")
    (r / "a.py").write_text("x = 2\ny = 3\n", encoding="utf-8")
    _git(r, "commit", "-qam", "change")
    return r


def _fake_claude(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, body: str) -> Path:
    """A `claude` on PATH that logs its argv and environment, then runs `body` (shell)."""
    bindir = tmp_path / "bin"
    bindir.mkdir()
    log = tmp_path / "claude-calls.log"
    script = bindir / "claude"
    script.write_text(
        f'#!/bin/sh\n{{ echo "ARGS: $*"; echo "ENV: $BORG_CHORES_REVIEW $BORG_CHORES_GATE $BORG_DECISION_GATE '
        f'$BORG_NO_SESSION_HOOKS"; }} >> "{log}"\n{body}\n',
        encoding="utf-8",
    )
    script.chmod(0o755)
    monkeypatch.setenv("PATH", f"{bindir}:/usr/bin:/bin")
    return log


def _result(text: str, cost: float | None = 0.0123) -> str:
    return json.dumps({"type": "result", "is_error": False, "result": text, "total_cost_usd": cost})


def _answer(text: str, cost: float | None = 0.0123) -> str:
    return f"cat <<'JSON'\n{_result(text, cost)}\nJSON"


def _run(repo: Path, monkeypatch: pytest.MonkeyPatch) -> tuple[str, dict]:
    monkeypatch.chdir(repo)
    out = "\n".join(cli.run("main", str(repo)))
    row = json.loads(cli.ledger_path().read_text(encoding="utf-8").splitlines()[-1])
    return out, row


def test_findings_are_printed_and_recorded(repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _fake_claude(tmp_path, monkeypatch, _answer("a.py:2: y is never used\n- a.py:1 x changed without a test"))
    out, row = _run(repo, monkeypatch)
    assert "a.py:2  y is never used" in out and "a.py:1  x changed without a test" in out
    assert "reviewer findings (2)" in out
    assert row["review"] == "ok" and row["findings"] == 2 and row["cost_usd"] == 0.0123


def test_more_than_twenty_lines_are_capped(repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    text = "\n".join(f"a.py:{i}: finding number {i}" for i in range(1, 31))
    _fake_claude(tmp_path, monkeypatch, _answer(text))
    out, row = _run(repo, monkeypatch)
    printed = [line for line in out.splitlines() if "finding number" in line]
    assert len(printed) == 20 and "finding number 21" not in out
    assert "(30, showing 20)" in out and row["findings"] == 30


def test_no_findings_is_ok_with_zero(repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _fake_claude(tmp_path, monkeypatch, _answer("NO FINDINGS"))
    out, row = _run(repo, monkeypatch)
    assert "reviewer findings (0)" in out and row["review"] == "ok" and row["findings"] == 0


def test_timeout_falls_back(repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _fake_claude(tmp_path, monkeypatch, "sleep 30")
    monkeypatch.setattr(review, "REVIEW_TIMEOUT", 0.5)
    started = time.monotonic()
    out, row = _run(repo, monkeypatch)
    assert time.monotonic() - started < 15
    assert "chores review: the reviewer timed out after 0.5s; using the checklist alone" in out
    assert "tidy checklist:" in out
    assert row["review"] == "timeout" and row["findings"] is None and row["cost_usd"] is None


def test_non_zero_exit_falls_back(repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _fake_claude(tmp_path, monkeypatch, "echo boom; exit 3")
    out, row = _run(repo, monkeypatch)
    assert "the reviewer exited 3" in out and "tidy checklist:" in out
    assert row["review"] == "error" and row["findings"] is None


@pytest.mark.parametrize(
    ("body", "why", "cost"),
    [
        ("echo not json", "was not a usable result", None),
        ('echo \'{"is_error": true, "result": "x"}\'', "was not a usable result", None),
        (_answer("I looked at it and it seems fine."), "had no finding lines", 0.0123),
    ],
)
def test_unparseable_output_falls_back(
    repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, body: str, why: str, cost: float | None
) -> None:
    _fake_claude(tmp_path, monkeypatch, body)
    out, row = _run(repo, monkeypatch)
    assert f"chores review: the reviewer's output {why}" in out
    assert "using the checklist alone" in out and "tidy checklist:" in out
    assert row["review"] == "error" and row["findings"] is None and row["cost_usd"] == cost


def test_empty_branch_diff_is_not_reviewed(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    r = tmp_path / "same"
    r.mkdir()
    _git(r, "init", "-q", "-b", "main")
    (r / "a.py").write_text("x = 1\n", encoding="utf-8")
    _git(r, "add", "-A")
    _git(r, "commit", "-qm", "base")
    log = _fake_claude(tmp_path, monkeypatch, _answer("NO FINDINGS"))
    monkeypatch.chdir(r)
    out = "\n".join(cli.run("main", str(r)))
    assert not log.exists() and "diff is empty or unreadable" in out


def test_missing_claude_falls_back(repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    empty = tmp_path / "empty"
    empty.mkdir()
    monkeypatch.setenv("PATH", f"{empty}:/usr/bin:/bin")
    out, row = _run(repo, monkeypatch)
    assert "claude was not found on PATH" in out and "tidy checklist:" in out
    assert row["review"] == "missing"


def test_switch_off_makes_no_call_and_prints_today_output(
    repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    log = _fake_claude(tmp_path, monkeypatch, _answer("a.py:1: never printed"))
    monkeypatch.setenv("BORG_CHORES_REVIEW", "0")
    out, row = _run(repo, monkeypatch)
    assert not log.exists() and "chores review:" not in out and "reviewer findings" not in out
    assert out.splitlines()[-6] == "tidy checklist:"
    assert row["review"] == "off" and row["findings"] is None and row["cost_usd"] is None


def test_nested_session_is_isolated(repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    log = _fake_claude(tmp_path, monkeypatch, _answer("NO FINDINGS"))
    _run(repo, monkeypatch)
    text = log.read_text(encoding="utf-8")
    assert "ENV: 0 0 0 1" in text
    for flag in ("--safe-mode", "--tools Read,Grep,Glob", "--permission-mode dontAsk", "--no-session-persistence"):
        assert flag in text
    assert "--model sonnet" in text and "--output-format json" in text and "Bash" not in text


def test_reviewer_is_not_launched_without_a_base(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    r = tmp_path / "nobase"
    r.mkdir()
    _git(r, "init", "-q", "-b", "topic")
    log = _fake_claude(tmp_path, monkeypatch, _answer("NO FINDINGS"))
    monkeypatch.chdir(r)
    out = "\n".join(cli.run(None, str(r)))
    assert not log.exists() and "no base to diff against" in out


def test_parse_findings_ignores_noise_and_requires_the_format() -> None:
    assert review.parse_findings("Here you go:\n```\na/b.py:7-9: bad\n```") == ["a/b.py:7  bad"]
    assert review.parse_findings("nothing parseable") is None
    assert review.parse_findings("No findings.") == []
