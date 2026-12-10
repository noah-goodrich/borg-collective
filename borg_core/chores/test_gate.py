"""Tests for the one-time stop: the decision table, no re-arm, docs-only, the backstop and the fail-open table."""

from __future__ import annotations

import io
import json
import os
import re
import subprocess
import time
from pathlib import Path

import pytest

from borg_core.chores import cli, gate

NANO = "borg-collective:borg-nanoprobe"
PUSH = "git push -u origin feat/x"


def _git(repo: Path, *args: str) -> None:
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True)


def _write(repo: Path, rel: str, text: str) -> None:
    path = repo / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


@pytest.fixture(autouse=True)
def state(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """An isolated state root, so no test touches the real markers or ledger."""
    root = tmp_path / "xdg-state"
    monkeypatch.setenv("XDG_STATE_HOME", str(root))
    return root / "borg"


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    """A borg-managed repository on `feat/x`, one code file ahead of `main`."""
    r = tmp_path / "fixture"
    r.mkdir()
    _git(r, "init", "-q", "-b", "main")
    (r / ".borg").mkdir()
    _write(r, "README.md", "base\n")
    _git(r, "add", "-A")
    _git(r, "commit", "-qm", "base")
    _git(r, "checkout", "-q", "-b", "feat/x")
    _write(r, "lib/tool.py", "X = 1\n")
    _git(r, "add", "-A")
    _git(r, "commit", "-qm", "code")
    return r


def _payload(repo: Path, command: str = PUSH, agent_id: str | None = "agent-1", agent_type: str | None = NANO) -> dict:
    payload: dict = {"tool_name": "Bash", "cwd": str(repo), "tool_input": {"command": command}}
    if agent_id is not None:
        payload["agent_id"] = agent_id
    if agent_type is not None:
        payload["agent_type"] = agent_type
    return payload


def _rows(state: Path) -> list[dict]:
    path = state / gate.LOG_NAME
    if not path.is_file():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]


def _outcomes(state: Path) -> list[str]:
    return [r["outcome"] for r in _rows(state)]


def test_first_push_is_denied_and_names_the_command(repo: Path, state: Path) -> None:
    decision = gate.decide(_payload(repo), "enforce")
    assert decision.outcome == gate.BLOCKED
    assert "borg chores run" in decision.deny
    assert _outcomes(state) == [gate.BLOCKED]


def test_deny_text_is_short_and_names_no_skill(repo: Path) -> None:
    deny = gate.decide(_payload(repo), "enforce").deny
    assert len(deny.splitlines()) <= 4
    assert not re.search(r"(^|\s)/[a-z]", deny)
    assert "BORG_CHORES_GATE" not in deny


def test_retry_of_the_same_push_is_allowed(repo: Path, state: Path) -> None:
    gate.decide(_payload(repo), "enforce")
    retry = gate.decide(_payload(repo), "enforce")
    assert not retry.deny
    assert retry.outcome == gate.BLOCKED_UNDELIVERED
    assert _outcomes(state) == [gate.BLOCKED, gate.BLOCKED_UNDELIVERED]


def test_delivered_stop_logs_allowed_after_block(repo: Path, state: Path) -> None:
    gate.confirm_delivery(gate.decide(_payload(repo), "enforce"))
    assert gate.decide(_payload(repo), "enforce").outcome == gate.ALLOWED_AFTER_BLOCK
    assert _outcomes(state) == [gate.BLOCKED, gate.ALLOWED_AFTER_BLOCK]


@pytest.mark.parametrize(
    "command",
    [
        "git commit -m again",
        "git rebase main",
        "git commit --amend --no-edit",
        "git push --force-with-lease origin feat/x",
        "gh pr create --title t --body b",
        "git push",
    ],
)
def test_no_rearm_after_a_stop(repo: Path, command: str) -> None:
    gate.confirm_delivery(gate.decide(_payload(repo), "enforce"))
    _write(repo, "lib/tool.py", "X = 2\n")
    _git(repo, "commit", "-qam", "fix")
    assert not gate.decide(_payload(repo, command), "enforce").deny


def test_chores_run_records_and_allows_a_later_push(repo: Path, state: Path) -> None:
    assert not gate.decide(_payload(repo, "borg chores run"), "enforce").deny
    assert not gate.decide(_payload(repo), "enforce").deny
    assert _outcomes(state) == [gate.SATISFIED, gate.SATISFIED]


def test_chain_with_chores_run_before_the_push_is_allowed(repo: Path) -> None:
    assert not gate.decide(_payload(repo, f"borg chores run && {PUSH}"), "enforce").deny


def test_a_push_before_chores_run_in_one_call_is_still_stopped(repo: Path, state: Path) -> None:
    denied = gate.decide(_payload(repo, f"{PUSH}; borg chores run"), "enforce")
    assert denied.deny and denied.outcome == gate.BLOCKED
    assert not (gate.gate_root() / "ran").exists()


def test_a_push_before_chores_run_is_late_but_the_chore_still_counts_afterwards(repo: Path, state: Path) -> None:
    gate.confirm_delivery(gate.decide(_payload(repo), "enforce"))
    allowed = gate.decide(_payload(repo, f"{PUSH}; borg chores run"), "enforce")
    assert not allowed.deny and allowed.outcome == gate.ALLOWED_AFTER_BLOCK


def test_a_ledger_row_for_the_branch_satisfies_the_gate(repo: Path, state: Path) -> None:
    assert cli.append_ledger(str(repo), "feat/x", "abc")
    decision = gate.decide(_payload(repo, agent_id="someone-else"), "enforce")
    assert decision.outcome == gate.SATISFIED and not decision.deny


def test_a_ledger_row_for_another_branch_does_not(repo: Path) -> None:
    cli.append_ledger(str(repo), "other", "abc")
    assert gate.decide(_payload(repo), "enforce").deny


def test_docs_only_branch_is_never_stopped(repo: Path, state: Path) -> None:
    _git(repo, "checkout", "-q", "-b", "docs-only", "main")
    _write(repo, "docs/guide.md", "x\n")
    _write(repo, "NOTES.md", "y\n")
    _git(repo, "add", "-A")
    _git(repo, "commit", "-qm", "docs")
    decision = gate.decide(_payload(repo), "enforce")
    assert decision.outcome == gate.EXEMPT_DOCS_ONLY and not decision.deny


def test_one_code_file_among_docs_is_stopped(repo: Path) -> None:
    _write(repo, "docs/guide.md", "x\n")
    _git(repo, "add", "-A")
    _git(repo, "commit", "-qm", "docs too")
    assert gate.decide(_payload(repo), "enforce").deny


@pytest.mark.parametrize("agent_type", [None, "borg-verifier", "general-purpose"])
def test_main_session_and_other_agents_are_never_stopped(repo: Path, state: Path, agent_type: str | None) -> None:
    assert not gate.decide(_payload(repo, agent_type=agent_type), "enforce").deny
    assert _rows(state) == []


def test_bare_nanoprobe_type_is_stopped(repo: Path) -> None:
    assert gate.decide(_payload(repo, agent_type="borg-nanoprobe"), "enforce").deny


def test_not_a_bash_call_is_allowed(repo: Path) -> None:
    payload = _payload(repo)
    payload["tool_name"] = "Write"
    assert gate.decide(payload, "enforce").outcome == gate.IGNORED


def test_repository_without_borg_is_allowed(repo: Path, state: Path) -> None:
    (repo / ".borg").rmdir()
    assert not gate.decide(_payload(repo), "enforce").deny
    assert _rows(state) == []


def test_borg_project_marker_counts_as_borg(repo: Path) -> None:
    (repo / ".borg").rmdir()
    (repo / ".borg-project").write_text("x", encoding="utf-8")
    assert gate.decide(_payload(repo), "enforce").deny


def test_linked_worktree_of_a_borg_repository_counts(repo: Path, tmp_path: Path) -> None:
    wt = tmp_path / "wt"
    _git(repo, "worktree", "add", "-q", "-b", "wt-branch", str(wt), "feat/x")
    assert gate.decide(_payload(wt), "enforce").deny


def test_dash_c_target_decides_the_repository(repo: Path, tmp_path: Path) -> None:
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    assert gate.decide(_payload(elsewhere, f"git -C {repo} push"), "enforce").deny
    assert not gate.decide(_payload(repo, f"git -C {elsewhere} push", agent_id="b"), "enforce").deny


def test_pr_create_target_directory_decides_the_repository(repo: Path, tmp_path: Path) -> None:
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    create = "gh pr create --fill"
    assert gate.decide(_payload(elsewhere, f"run-in {repo} {create}"), "enforce").deny
    assert gate.decide(_payload(elsewhere, f"cd {repo} && {create}", agent_id="b"), "enforce").deny
    assert not gate.decide(_payload(repo, f"run-in {elsewhere} {create}", agent_id="c"), "enforce").deny
    assert not gate.decide(_payload(repo, f"cd {elsewhere} && {create}", agent_id="d"), "enforce").deny


def test_chores_run_dash_c_records_for_the_agent_whatever_the_directory(repo: Path, tmp_path: Path) -> None:
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    assert gate.decide(_payload(elsewhere, f"borg chores run -C {repo}"), "enforce").outcome == gate.SATISFIED
    assert gate.decide(_payload(repo), "enforce").outcome == gate.SATISFIED


def test_non_push_commands_are_ignored(repo: Path, state: Path) -> None:
    for command in ("git status", "git commit -m x", "grep 'git push' notes.txt", "gh pr view"):
        assert gate.decide(_payload(repo, command), "enforce").outcome == gate.IGNORED
    assert _rows(state) == []


def test_off_switch_allows_everything(repo: Path, state: Path) -> None:
    assert gate.decide(_payload(repo), "off").outcome == gate.IGNORED
    assert _rows(state) == []


def test_dry_mode_logs_would_block_and_never_denies(repo: Path, state: Path) -> None:
    for _ in range(2):
        decision = gate.decide(_payload(repo), "dry")
        assert decision.outcome == gate.WOULD_BLOCK and not decision.deny
    assert _outcomes(state) == [gate.WOULD_BLOCK, gate.WOULD_BLOCK]
    assert gate.decide(_payload(repo), "enforce").deny


def test_mode_from_environment_value() -> None:
    assert [gate.mode_from(v) for v in (None, "", "1", "0", "dry", "DRY")] == [
        "enforce",
        "enforce",
        "enforce",
        "off",
        "dry",
        "enforce",
    ]


def test_without_an_agent_id_the_key_is_repository_and_branch(repo: Path) -> None:
    assert gate.decide(_payload(repo, agent_id=None), "enforce").deny
    assert not gate.decide(_payload(repo, agent_id=None), "enforce").deny


def test_two_agents_on_one_branch_are_each_stopped_once(repo: Path) -> None:
    assert gate.decide(_payload(repo, agent_id="a"), "enforce").deny
    assert gate.decide(_payload(repo, agent_id="b"), "enforce").deny
    assert not gate.decide(_payload(repo, agent_id="a"), "enforce").deny


def test_backstop_allows_a_third_agent_on_a_branch_with_two_stops(repo: Path, state: Path) -> None:
    assert gate.decide(_payload(repo, agent_id="a"), "enforce").deny
    assert gate.decide(_payload(repo, agent_id="b"), "enforce").deny
    third = gate.decide(_payload(repo, agent_id="c"), "enforce")
    assert third.outcome == gate.BACKSTOP_ALLOWED and not third.deny
    assert _outcomes(state)[-1] == gate.BACKSTOP_ALLOWED


def test_backstop_allowed_agent_is_not_logged_as_undelivered_on_its_next_push(repo: Path, state: Path) -> None:
    assert gate.decide(_payload(repo, agent_id="a"), "enforce").deny
    assert gate.decide(_payload(repo, agent_id="b"), "enforce").deny
    assert gate.decide(_payload(repo, agent_id="c"), "enforce").outcome == gate.BACKSTOP_ALLOWED
    assert gate.decide(_payload(repo, agent_id="c"), "enforce").outcome == gate.ALLOWED_AFTER_BLOCK


def test_marker_is_written_before_the_deny_text_is_delivered(repo: Path, state: Path) -> None:
    first = gate.decide(_payload(repo), "enforce")
    assert first.deny and first.marker is not None and first.marker.read_text(encoding="utf-8") == "pending\n"
    del first
    again = gate.decide(_payload(repo), "enforce")
    assert again.outcome == gate.BLOCKED_UNDELIVERED and not again.deny


def test_a_denied_chain_leaves_the_repository_untouched(repo: Path) -> None:
    head = subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"], capture_output=True, text=True, check=True)
    chain = "git add . && git commit -m x && git push"
    assert gate.decide(_payload(repo, chain), "enforce").deny
    after = subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"], capture_output=True, text=True, check=True)
    assert after.stdout == head.stdout
    assert not gate.decide(_payload(repo, chain), "enforce").deny


def test_main_denies_with_exit_2_and_marks_the_stop_delivered(
    repo: Path, state: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.delenv("BORG_CHORES_GATE", raising=False)
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps(_payload(repo))))
    assert gate.main() == 2
    assert "borg chores run" in capsys.readouterr().err
    markers = list((state / gate.GATE_DIR / "stopped").iterdir())
    assert [m.read_text(encoding="utf-8") for m in markers] == ["delivered\n"]
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps(_payload(repo))))
    assert gate.main() == 0
    assert _outcomes(state) == [gate.BLOCKED, gate.ALLOWED_AFTER_BLOCK]


class TestFailOpen:
    """Every internal failure allows, and an error is logged as error-allowed when a decision was reached."""

    @pytest.mark.parametrize("stdin", ["", "not json", "[]", "null", "{}"])
    def test_bad_payloads_allow(self, monkeypatch: pytest.MonkeyPatch, stdin: str) -> None:
        monkeypatch.setattr("sys.stdin", io.StringIO(stdin))
        assert gate.main() == 0

    def test_git_that_times_out_allows(self, repo: Path, state: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(gate, "run_git", lambda *a: None)
        decision = gate.decide(_payload(repo), "enforce")
        assert decision.outcome == gate.ERROR_ALLOWED and not decision.deny
        assert _outcomes(state) == [gate.ERROR_ALLOWED]

    def test_failing_diff_allows(self, repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        real = gate.run_git

        def flaky(cwd: str, *args: str) -> tuple[int, str] | None:
            return None if args[:1] == ("diff",) else real(cwd, *args)

        monkeypatch.setattr(gate, "run_git", flaky)
        assert gate.decide(_payload(repo), "enforce").outcome == gate.ERROR_ALLOWED

    def test_no_default_branch_allows(self, repo: Path) -> None:
        _git(repo, "branch", "-m", "main", "trunk")
        assert gate.decide(_payload(repo), "enforce").outcome == gate.ERROR_ALLOWED

    def test_unwritable_state_directory_allows(self, repo: Path, state: Path) -> None:
        state.parent.mkdir(parents=True, exist_ok=True)
        state.write_text("a file where the state root should be", encoding="utf-8")
        decision = gate.decide(_payload(repo), "enforce")
        assert not decision.deny
        assert decision.outcome == gate.ERROR_ALLOWED

    def test_any_exception_allows(self, repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        def boom(_repo: object) -> bool:
            raise RuntimeError("boom")

        monkeypatch.setattr(gate, "docs_only", boom)
        assert not gate.decide(_payload(repo), "enforce").deny

    def test_missing_directory_allows(self, tmp_path: Path) -> None:
        assert not gate.decide(_payload(tmp_path / "nope"), "enforce").deny

    def test_a_log_that_cannot_be_written_does_not_change_the_verdict(self, repo: Path, state: Path) -> None:
        state.mkdir(parents=True)
        (state / gate.LOG_NAME).mkdir()
        assert gate.decide(_payload(repo), "enforce").deny


def _slow_git_on_path(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """A `git` that sleeps well past the deadline, ahead of the real one on PATH."""
    bin_dir = tmp_path / "slowbin"
    bin_dir.mkdir()
    stub = bin_dir / "git"
    stub.write_text("#!/bin/sh\nexec sleep 3\n", encoding="utf-8")
    stub.chmod(0o755)
    monkeypatch.setenv("PATH", f"{bin_dir}:{os.environ['PATH']}")


def test_total_deadline_stays_below_the_registered_hook_timeout() -> None:
    assert gate.TOTAL_DEADLINE < 5


def test_slow_git_allows_within_the_deadline_and_logs_it(
    repo: Path, state: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(gate, "TOTAL_DEADLINE", 0.4)
    _slow_git_on_path(tmp_path, monkeypatch)
    started = time.monotonic()
    decision = gate.decide(_payload(repo), "enforce")
    elapsed = time.monotonic() - started
    assert not decision.deny
    assert elapsed < 1.5
    assert _outcomes(state) == [gate.DEADLINE_ALLOWED]


def test_fast_git_still_denies_then_allows_with_the_deadline_armed(repo: Path, state: Path) -> None:
    assert gate.decide(_payload(repo), "enforce").deny
    gate.confirm_delivery(gate.decide(_payload(repo, agent_id="agent-2"), "enforce"))
    assert gate.DEADLINE_ALLOWED not in _outcomes(state)
