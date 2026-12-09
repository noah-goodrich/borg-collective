"""Table-driven tests for the commit/push/pr-create/chores-run parser, in both directions."""

from __future__ import annotations

import shlex
import time

import pytest

from borg_core.chores.core import CHORES_RUN, COMMIT, PR_CREATE, PUSH, Invocation, parse_commands

FOUND = [
    ("git commit -m x", [Invocation(COMMIT, None)]),
    ("git -C /w/p commit -m x", [Invocation(COMMIT, "/w/p")]),
    ("git -c user.name=a commit -m x", [Invocation(COMMIT, None)]),
    ("git -c user.name=a -C /w/p -c k=v commit", [Invocation(COMMIT, "/w/p")]),
    ("git --no-pager -C /w/p commit", [Invocation(COMMIT, "/w/p")]),
    ("run-in /w/p git commit -m x", [Invocation(COMMIT, "/w/p")]),
    ("GIT_AUTHOR_NAME=a git commit -m x", [Invocation(COMMIT, None)]),
    ("FOO=1 BAR=2 git -C /w/p commit", [Invocation(COMMIT, "/w/p")]),
    ("git add -A && git commit -m x", [Invocation(COMMIT, None)]),
    ("git add -A; git commit -m x", [Invocation(COMMIT, None)]),
    ("false || git commit -m x", [Invocation(COMMIT, None)]),
    ("echo hi | git commit -F -", [Invocation(COMMIT, None)]),
    ("git commit -m 'a git push in the message'", [Invocation(COMMIT, None)]),
    ("cd /w/p && git commit -m x", [Invocation(COMMIT, "/w/p")]),
    ("git -C sub commit", [Invocation(COMMIT, "sub")]),
    ("cd /w/p && git -C sub commit", [Invocation(COMMIT, "/w/p/sub")]),
    ("bash -c 'git commit -m x'", [Invocation(COMMIT, None)]),
    ('zsh -c "git -C /w/p commit -m x"', [Invocation(COMMIT, "/w/p")]),
    ("bash -lc 'git commit'", [Invocation(COMMIT, None)]),
    ("bash -c \"bash -c 'git commit'\"", [Invocation(COMMIT, None)]),
    ("git push", [Invocation(PUSH, None)]),
    ("git push -u origin feat/x", [Invocation(PUSH, None)]),
    ("git -C /w/p push origin HEAD", [Invocation(PUSH, "/w/p")]),
    ("run-in /w/p git push", [Invocation(PUSH, "/w/p")]),
    ("git commit -m x && git push -q", [Invocation(COMMIT, None), Invocation(PUSH, None)]),
    ("bash -c 'git add . && git push'", [Invocation(PUSH, None)]),
    ("gh pr create --title t --body b", [Invocation(PR_CREATE, None)]),
    ("gh pr create -R o/r --title t", [Invocation(PR_CREATE, None)]),
    ("gh -R o/r pr create --title t", [Invocation(PR_CREATE, None)]),
    ("gh pr create --repo o/r", [Invocation(PR_CREATE, None)]),
    ("git push && gh pr create --fill", [Invocation(PUSH, None), Invocation(PR_CREATE, None)]),
    ("borg chores run", [Invocation(CHORES_RUN, None)]),
    ("borg chores run --base origin/main", [Invocation(CHORES_RUN, None)]),
    ("cd /w/p && borg chores run", [Invocation(CHORES_RUN, "/w/p")]),
    ("run-in /w/p borg chores run", [Invocation(CHORES_RUN, "/w/p")]),
    ("python3 -m borg_core.chores.cli run", [Invocation(CHORES_RUN, None)]),
    ("PYTHONPATH=/x python3 -m borg_core.chores.cli run --base main", [Invocation(CHORES_RUN, None)]),
    ("git commit -m x\ngit push", [Invocation(COMMIT, None), Invocation(PUSH, None)]),
    ("(git commit -m x)", [Invocation(COMMIT, None)]),
    ("sudo git push", [Invocation(PUSH, None)]),
    ("sudo -E git push", [Invocation(PUSH, None)]),
    ("timeout 60 git push", [Invocation(PUSH, None)]),
    ("timeout -s KILL 60 git -C /w/p push", [Invocation(PUSH, "/w/p")]),
    ("echo `git push`", [Invocation(PUSH, None)]),
    ("gh pr --repo o/r create --fill", [Invocation(PR_CREATE, None)]),
    ("run-in /w/p gh pr create --fill", [Invocation(PR_CREATE, "/w/p")]),
    ("cd /w/p && gh pr create --fill", [Invocation(PR_CREATE, "/w/p")]),
    ("bash -c 'cd /w/p && gh pr create'", [Invocation(PR_CREATE, "/w/p")]),
    ("borg chores run -C /w/p", [Invocation(CHORES_RUN, "/w/p")]),
    ("cd /w && borg chores run -C p --base main", [Invocation(CHORES_RUN, "/w/p")]),
]

NOT_FOUND = [
    'grep "git commit" file',
    "grep -rn 'git push' docs/",
    'echo "run git commit then git push"',
    'gh pr comment 12 --body "remember to git push before gh pr create"',
    "git log --grep commit",
    "git log --oneline -5",
    "git status && git diff",
    "git commit --dry-run",
    "git -C /w/p commit --dry-run -m x",
    "git push --dry-run",
    "git push -n origin main",
    "git push -nu origin main",
    "gh pr create --dry-run",
    "gh pr view 12",
    "gh pr list --head feat/x",
    "gh issue create --title t",
    "borg chores",
    "borg link",
    "echo borg chores run",
    "python3 -m borg_core.chores.core",
    "cat <<'EOF'\ngit commit -m x\ngit push\nEOF",
    "cat <<EOF > f.md\nrun gh pr create now\nEOF",
    "cat > notes.md <<'NOTES'\nborg chores run\nNOTES\ngit status",
    "# git commit later",
    "bash script.sh git commit",
    "git",
    "",
    "   ",
]

UNTOKENISABLE = [
    "git commit -m 'unterminated",
    'echo "open && git push',
]


@pytest.mark.parametrize(("command", "expected"), FOUND)
def test_real_invocations_are_found(command: str, expected: list[Invocation]) -> None:
    assert parse_commands(command) == expected


@pytest.mark.parametrize("command", NOT_FOUND)
def test_mentions_and_dry_runs_are_not_reported(command: str) -> None:
    assert parse_commands(command) == []


@pytest.mark.parametrize("command", UNTOKENISABLE)
def test_untokenisable_input_returns_nothing(command: str) -> None:
    assert parse_commands(command) == []


@pytest.mark.parametrize("value", [None, 5, b"git commit"])
def test_non_string_input_returns_nothing(value: object) -> None:
    assert parse_commands(value) == []  # type: ignore[arg-type]


def test_shell_recursion_stops_at_depth_three() -> None:
    inner = "git commit"
    for _ in range(3):
        inner = "bash -c " + shlex.quote(inner)
    assert parse_commands(inner) == [Invocation(COMMIT, None)]
    assert parse_commands("bash -c " + shlex.quote(inner)) == []


def test_long_command_parses_fast() -> None:
    command = "git add -A && " + "echo 'filler text' && " * 100 + "git -C /w/p commit -m 'x'"
    assert len(command) >= 2000
    start = time.perf_counter()
    result = parse_commands(command)
    assert result == [Invocation(COMMIT, "/w/p")]
    assert time.perf_counter() - start < 0.5
