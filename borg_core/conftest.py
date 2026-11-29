"""Shared pytest fixtures for borg_core.

Autouse git identity, applied to every test in this tree (present and future) that shells to
`git commit`.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

PLAN_DIRECTIVE = "docs/plans/directives/2026-11-01-thing.md"


def git(cwd: Path, *args: str) -> None:
    """Run `git -C cwd <args>`, raising on failure. For building fixture repositories."""
    subprocess.run(["git", "-C", str(cwd), *args], check=True, capture_output=True)


@pytest.fixture(name="plan_repo")
def _plan_repo(tmp_path: Path) -> Path:
    """A main checkout whose first commit lacks the directive, whose second commit adds it (with a `- Plan-slug:`
    line), and whose PROJECT_PLAN.md is the untracked link `borg start` makes. Branch off `main~1` for a worktree
    whose branch has no copy of the directive, off `main` for one that has it."""
    main = tmp_path / "main"
    main.mkdir()
    git(main, "init", "-q", "-b", "main")
    (main / "README.md").write_text("hello\n")
    git(main, "add", "-A")
    git(main, "commit", "-q", "-m", "first")
    (main / PLAN_DIRECTIVE).parent.mkdir(parents=True)
    (main / PLAN_DIRECTIVE).write_text("# plan\n\n- Plan-slug: `2026-11-01-thing`\n")
    git(main, "add", "-A")
    git(main, "commit", "-q", "-m", "directive")
    (main / "PROJECT_PLAN.md").symlink_to(PLAN_DIRECTIVE)
    return main


def add_worktree(repo: Path, name: str, ref: str) -> Path:
    """A linked worktree of `repo` named `name`, on a new branch started at `ref`."""
    path = repo.parent / name
    git(repo, "worktree", "add", "-q", "-b", name, str(path), ref)
    return path


@pytest.fixture(autouse=True)
def _git_identity(monkeypatch):
    """Give every pytest run a git identity, the same way bats does.

    SAME BUG CLASS AS `tests/test_helper/setup.bash`'s "GIVE THE SANDBOX A GIT IDENTITY" fix
    (98264f3), but a DIFFERENT MECHANISM. bats redirects HOME, so `~/.gitconfig` is gone by
    construction. pytest does not redirect HOME at all — Noah's machine has a global
    `~/.gitconfig` that git falls back to, so `test_a_worktree_registered_beside_its_parent_loads_
    each_manifest_once` and `test_repository_slug_resolves_a_real_linked_worktree` (both in
    borg_core/manifest/test_shell.py, both of which shell to `git commit` to build a fixture
    worktree) pass locally and die on a fresh GitHub runner with `CalledProcessError` rc=128
    ("please tell me who you are") — the runner has no global identity to fall back to. Both are
    the same root cause: the dev environment silently supplies what CI doesn't.

    Same values as the bats harness (`borg tests` / `tests@borg.invalid`) so the two suites can
    never drift into disagreeing about what a "test git identity" is. `GIT_CONFIG_NOSYSTEM=1`
    closes the one hole neither HOME nor this fixture covers: the system gitconfig
    (/etc/gitconfig, /opt/homebrew/etc/gitconfig) is read regardless of the user's HOME.
    """
    monkeypatch.setenv("GIT_AUTHOR_NAME", "borg tests")
    monkeypatch.setenv("GIT_AUTHOR_EMAIL", "tests@borg.invalid")
    monkeypatch.setenv("GIT_COMMITTER_NAME", "borg tests")
    monkeypatch.setenv("GIT_COMMITTER_EMAIL", "tests@borg.invalid")
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    # The global config is the other ambient layer: a `core.excludesFile` ignoring `.borg/` would change
    # what `git check-ignore` answers for every scaffold-placement test. CI has none; a dev machine may.
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", os.devnull)


@pytest.fixture(autouse=True)
def _ambient_no_color(monkeypatch):
    """Drop NO_COLOR so a developer who exports it still gets the coloured pages the goldens pin.

    The variable is ambient state `borg link` now reads (link/cli.py `_color_enabled`). Tests that exercise it
    set it themselves, through `monkeypatch.setenv`, which runs after this fixture.
    """
    monkeypatch.delenv("NO_COLOR", raising=False)


@pytest.fixture(autouse=True)
def _sandbox_map_dir(monkeypatch, tmp_path_factory):
    """Point BORG_MAP_DIR at a directory that does not exist for every test.

    The compass reader defaults to `$HOME/dev/map` and pytest never redirects HOME, so without this a test that
    builds the `borg link --json` document would read the developer's REAL map. Tests that exercise the reader
    set the variable themselves.
    """
    monkeypatch.setenv("BORG_MAP_DIR", str(tmp_path_factory.mktemp("map-parent") / "absent"))


@pytest.fixture(autouse=True)
def _sandbox_state_home(monkeypatch, tmp_path_factory):
    """Point XDG_STATE_HOME at an empty sandbox dir for every test.

    Readers now look in the state root before the config dir (AC4 expand phase), so an unset
    XDG_STATE_HOME would let a developer's REAL ~/.local/state/borg leak into any test that reads
    an operational file. Tests that exercise the state root set or delete the variable themselves.
    """
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path_factory.mktemp("xdg-state")))


@pytest.fixture(autouse=True)
def _state_root_sandbox(monkeypatch, tmp_path_factory):
    """Point the state root at a scratch directory so no test writes the developer's real `~/.local/state/borg`.

    `borg next --rows` and the Queen's `borg link` write the glance cache (`next-glance`) as a side effect; without
    this a pytest run on a dev machine would put fixture rows in the line the real statusline shows. A test that
    needs its own state root sets `XDG_STATE_HOME` itself, after this runs.
    """
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path_factory.mktemp("state")))


@pytest.fixture(autouse=True)
def _launch_agents_sandbox(monkeypatch, tmp_path_factory):
    """Point the LaunchAgents directory at an empty scratch one: `borg next` asks whether the eval sweep agent is
    installed, and a developer's real plist must not make a test see an installed agent."""
    monkeypatch.setenv("BORG_LAUNCH_AGENTS_DIR", str(tmp_path_factory.mktemp("launch-agents")))
