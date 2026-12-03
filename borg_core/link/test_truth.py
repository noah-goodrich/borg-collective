"""The truth test: the board against real git repos, a tmux pane listing and stale state that lies.

AC6 of docs/plans/directives/2026-12-02-derive-dont-store.md. `test_screen_contract.py` pins the page's shape over
synthetic rows; nothing compared the page to the systems that own its facts, which is how every open session came to
read idle, the board came to sort oldest first and a dirty tree came to read clean. Each case here builds its input the
way production does (real `git init`/`commit`, the real lifecycle hooks writing hook state, a `tmux` on PATH that
answers with a pane listing) and asserts what `borg link` derived against what git and the listing say.

THE CLI RUNS AS A SUBPROCESS from this checkout, with a sandboxed HOME, config, state root and PATH, so the same file
runs unchanged against an older commit: the S1 PR quotes it red on `dd2372a`.

THE FAKE `tmux` ANSWERS TWO QUESTIONS. `list-panes` prints `<command>\\t<path>` lines (the pane listing the deriver
reads); `list-windows` prints window names that DRIFTED from the registry (`kypr` for a `keypai` window), the listing
the old name match read. Pane paths are written physical, the way tmux reports them; registry paths stay as pytest
made them, which on macOS is the `/var` side of the `/private/var` symlink.

Times are fixed: commits carry GIT_COMMITTER_DATE (the reflog records it) and checkpoint filenames are read under
TZ=UTC, so every expected date below is written down, not computed by the code under test.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path

import pytest

from borg_core.link import arrival

ROOT = Path(__file__).resolve().parents[2]
HOOKS = ROOT / "hooks"
AUTO_MARKER = "<!-- borg:auto-checkpoint session=sweep -->"

FAKE_TMUX = """#!/usr/bin/env bash
case "$1" in
    list-panes) cat "$FAKE_TMUX_DIR/panes" ;;
    list-windows) cat "$FAKE_TMUX_DIR/windows" ;;
esac
exit 0
"""


class World:
    """One sandbox: a registry, repositories under it, a fake tmux and the env every subprocess runs with."""

    def __init__(self, root: Path):
        self.root = root
        self.repos = root / "repos"
        self.repos.mkdir()
        self.ws = root / "ws"
        self.ws.mkdir()
        self.borg_dir = root / "config" / "borg"
        self.borg_dir.mkdir(parents=True)
        self.tmux_dir = root / "tmux"
        self.tmux_dir.mkdir()
        (self.tmux_dir / "panes").write_text("", encoding="utf-8")
        (self.tmux_dir / "windows").write_text("", encoding="utf-8")
        bin_dir = root / "bin"
        bin_dir.mkdir()
        tmux = bin_dir / "tmux"
        tmux.write_text(FAKE_TMUX, encoding="utf-8")
        tmux.chmod(0o755)
        no_adapters = root / "no-adapters"
        no_adapters.mkdir()
        no_fetch = root / "no-fetch.json"
        no_fetch.write_text(json.dumps({"nodes": {}}), encoding="utf-8")
        home = root / "home"
        home.mkdir()
        keep = {k: v for k, v in os.environ.items() if not k.startswith(("BORG_", "XDG_", "CLAUDE", "TMUX"))}
        self.env = {
            **keep,
            "HOME": str(home),
            "PATH": f"{bin_dir}{os.pathsep}{os.environ.get('PATH', '')}",
            "PYTHONPATH": str(ROOT),
            "TZ": "UTC",
            "NO_COLOR": "1",
            "XDG_CONFIG_HOME": str(root / "config"),
            "XDG_STATE_HOME": str(root / "state"),
            "XDG_DATA_HOME": str(root / "data"),
            "XDG_CACHE_HOME": str(root / "cache"),
            "BORG_DIR": str(self.borg_dir),
            "BORG_REGISTRY": str(self.borg_dir / "registry.json"),
            "BORG_ORCHESTRATOR_ROOT": str(self.ws),
            "BORG_TMUX_SESSION": "borg",
            "BORG_RECON_ADAPTER_PATH": str(no_adapters),
            "BORG_LINK_FETCH_FIXTURE": str(no_fetch),
            "FAKE_TMUX_DIR": str(self.tmux_dir),
            "GIT_AUTHOR_NAME": "borg tests",
            "GIT_AUTHOR_EMAIL": "tests@borg.invalid",
            "GIT_COMMITTER_NAME": "borg tests",
            "GIT_COMMITTER_EMAIL": "tests@borg.invalid",
            "GIT_CONFIG_NOSYSTEM": "1",
        }
        self.entries: dict[str, dict] = {}

    # ── building the world ────────────────────────────────────────────────────────────────────────

    def git(self, path: Path, *args: str, date: str | None = None) -> str:
        env = dict(self.env)
        if date:
            env["GIT_COMMITTER_DATE"] = env["GIT_AUTHOR_DATE"] = date
        out = subprocess.run(["git", "-C", str(path), *args], env=env, check=True, capture_output=True, text=True)
        return out.stdout

    def repository(self, name: str, *, commit: str | None = None, parent: Path | None = None, **stored) -> Path:
        """A registered real git repo, with one commit at `commit` when given. `stored` is what the registry claims."""
        path = (parent or self.repos) / name
        path.mkdir(parents=True)
        self.git(path, "init", "-q")
        # Most repositories ignore borg's own directory; a stale state file must not count as a dirty file.
        (path / ".git" / "info" / "exclude").write_text(".borg/\n", encoding="utf-8")
        if commit:
            (path / "a.txt").write_text("a\n", encoding="utf-8")
            self.git(path, "add", "a.txt")
            self.git(path, "commit", "-q", "-m", "first", date=commit)
        common = self.git(path, "rev-parse", "--path-format=absolute", "--git-common-dir").strip()
        self.entries[name] = {"path": str(path), "repo": common, "source": "cli", **stored}
        return path

    def directory(self, name: str, **stored) -> Path:
        """A registered directory that is not a git repo."""
        path = self.repos / name
        path.mkdir()
        self.entries[name] = {"path": str(path), "source": "cli", **stored}
        return path

    def save(self) -> None:
        (self.borg_dir / "registry.json").write_text(json.dumps({"repositories": self.entries}), encoding="utf-8")

    def panes(self, *rows: tuple[str, Path]) -> None:
        lines = [f"{command}\t{os.path.realpath(path)}" for command, path in rows]
        (self.tmux_dir / "panes").write_text("".join(f"{line}\n" for line in lines), encoding="utf-8")

    def windows(self, *names: str) -> None:
        (self.tmux_dir / "windows").write_text("".join(f"{name}\n" for name in names), encoding="utf-8")

    def hook(self, script: str, path: Path) -> None:
        """Run a real lifecycle hook for a session in `path`, the way Claude Code does."""
        payload = json.dumps({"session_id": f"s-{path.name}", "cwd": str(path), "message": "needs you"})
        subprocess.run(
            ["bash", str(HOOKS / script)],
            input=payload,
            env=self.env,
            cwd=str(path),
            capture_output=True,
            text=True,
            check=False,
        )

    # ── reading the board ─────────────────────────────────────────────────────────────────────────

    def link(self, *args: str, cwd: Path | None = None) -> str:
        out = subprocess.run(
            [sys.executable, "-m", "borg_core.link.cli", "--local", *args],
            env=self.env,
            cwd=str(cwd or self.ws),
            capture_output=True,
            text=True,
            check=False,
        )
        assert out.returncode == 0, out.stderr
        return out.stdout

    def board(self) -> dict:
        document: dict = json.loads(self.link("--json"))
        return document

    def page(self, name: str) -> dict:
        document: dict = json.loads(self.link(name, "--json"))
        return document


def checkpoint(path: Path, stamp: str, body: str = "## 1. Goal\n\nwork\n") -> Path:
    store = path / ".borg" / "checkpoints"
    store.mkdir(parents=True, exist_ok=True)
    file = store / f"{stamp}-abc123.md"
    file.write_text(body, encoding="utf-8")
    return file


def porcelain_count(path: Path) -> int:
    """What AC1 defines the count as: `git status --porcelain | wc -l`, asked of git directly."""
    out = subprocess.run(["git", "-C", str(path), "status", "--porcelain"], capture_output=True, text=True, check=True)
    return len(out.stdout.splitlines())


@pytest.fixture()
def world(tmp_path) -> World:
    return World(tmp_path)


@pytest.fixture(scope="module")
def board_world(tmp_path_factory) -> World:
    """Every row the board can hold, each with stored state that claims the opposite of the truth.

    Built once per module: ten repositories and six hook runs cost seconds, and every test that takes it only reads.

    | row       | git        | owner says             | stored claim                  |
    |-----------|------------|------------------------|-------------------------------|
    | waitb     | 11-25      | Claude pane, notify    | notified second               |
    | waita     | 11-02      | Claude pane, notify    | notified first                |
    | busy      | 11-04      | cortex pane, start     | (hook state only)             |
    | inner     | 11-07      | pane in inner/src      | Stop wrote idle               |
    | dirty     | 11-03, 2   | Claude pane, drift     | idle, clean, window keypai    |
    | untracked | 11-20, 1   | no pane                | legacy state: active, 2099    |
    | notrepo   | not git    | checkpoint 11-10       | legacy state: nulls           |
    | outer     | 11-06      | no pane (inner has it) | nothing                       |
    | clean     | 11-01      | zsh pane only, start   | dirty                         |
    | nocommits | no commits | no checkpoint          | seeded 2026-04-14             |
    """
    w = World(tmp_path_factory.mktemp("board"))
    waitb = w.repository("waitb", commit="2026-11-25T12:00:00Z")
    waita = w.repository("waita", commit="2026-11-02T12:00:00Z")
    busy = w.repository("busy", commit="2026-11-04T12:00:00Z")
    outer = w.repository("outer", commit="2026-11-06T12:00:00Z")
    inner = w.repository("inner", commit="2026-11-07T12:00:00Z", parent=outer)
    (inner / "src").mkdir()
    dirty = w.repository(
        "dirty", commit="2026-11-03T12:00:00Z", status="idle", has_uncommitted_changes=False, tmux_window="keypai"
    )
    (dirty / "a.txt").write_text("changed\n", encoding="utf-8")
    (dirty / "new.txt").write_text("new\n", encoding="utf-8")
    untracked = w.repository("untracked", commit="2026-11-20T12:00:00Z")
    (untracked / "loose.txt").write_text("loose\n", encoding="utf-8")
    (untracked / ".borg").mkdir()
    (untracked / ".borg" / "state.json").write_text(
        json.dumps({"status": "active", "last_activity": "2099-01-01T00:00:00Z", "has_uncommitted_changes": False}),
        encoding="utf-8",
    )
    notrepo = w.directory("notrepo")
    checkpoint(notrepo, "2026-11-10-120000")
    (notrepo / ".borg" / "state.json").write_text(json.dumps({"status": None, "last_activity": None}), encoding="utf-8")
    clean = w.repository("clean", commit="2026-11-01T12:00:00Z", has_uncommitted_changes=True)
    nocommits = w.repository("nocommits", last_activity="2026-04-14T00:00:00Z")
    (nocommits / "draft.txt").write_text("draft\n", encoding="utf-8")
    w.save()

    # The older repository is notified first and sorts first by name, so neither a hook's `now` nor the name
    # tie-break can put the newer one on top: only the derived last-touched can.
    for path in (waita, waitb):
        w.hook("borg-notify.sh", path)
    w.hook("borg-link-down.sh", busy)
    w.hook("borg-link-down.sh", clean)
    w.hook("borg-link-up.sh", inner)
    w.hook("borg-link-up.sh", dirty)
    w.panes(
        ("2.1.205", waitb),
        ("claude", waita),
        ("cortex", busy),
        ("claude", inner / "src"),
        ("claude", dirty),
        ("zsh", clean),
    )
    w.windows("kypr", "clean", "busy")
    return w


# ── AC2: open regardless of window name ───────────────────────────────────────────────────────────


def test_status_comes_from_the_live_pane_and_the_hook_never_from_a_window_name(board_world):
    """A live agent pane at the row's path makes it open, active or waiting by the hook; no live pane is idle.

    `dirty`'s window is named `kypr` while the registry says `keypai`, so a name match finds no session; its pane is
    a live Claude at its path. `clean` has a window under its own name and a hook that said active, but its only pane
    runs `zsh`. `untracked` claims active in a legacy state file with no pane at all. `inner` is a repo nested in
    `outer`: the pane in `inner/src` belongs to the LONGEST registered prefix, so `outer` stays idle.
    """
    projects = board_world.board()["projects"]

    assert {name: projects[name]["status"] for name in projects} == {
        "waitb": "waiting",
        "waita": "waiting",
        "busy": "active",
        "inner": "open",
        "dirty": "open",
        "untracked": "idle",
        "notrepo": "idle",
        "outer": "idle",
        "clean": "idle",
        "nocommits": "idle",
    }


def test_the_repository_page_states_the_derived_status(board_world):
    page = board_world.link("dirty")

    assert re.search(r"^\s*Status:\s+open\s*$", page, re.MULTILINE), page


# ── AC3: newest first within a status rank ────────────────────────────────────────────────────────


def test_the_board_ranks_waiting_active_open_idle_and_newest_first_inside_each(board_world):
    """Last touched is the newer of the HEAD reflog and an unmarked checkpoint; "never" sorts last."""
    assert board_world.board()["order"] == [
        "waitb",
        "waita",
        "busy",
        "inner",
        "dirty",
        "untracked",
        "notrepo",
        "outer",
        "clean",
        "nocommits",
    ]


def test_waiting_on_you_lists_the_newer_waiting_session_first(board_world):
    rows = board_world.board()["waiting"]["rows"]

    assert [row["project"] for row in rows if row.get("item") == "session"] == ["waitb", "waita"]


def test_last_touched_is_read_from_git_and_checkpoints_and_never_from_stored_state(board_world):
    """A stored date, a stored null and a hook's `now` all lose to the owners; "never" needs no history at all."""
    projects = board_world.board()["projects"]
    touched = {
        name: (projects[name].get("last_activity"), projects[name].get("last_activity_source")) for name in projects
    }

    assert touched == {
        "waitb": ("2026-11-25T12:00:00Z", "commit"),
        "waita": ("2026-11-02T12:00:00Z", "commit"),
        "busy": ("2026-11-04T12:00:00Z", "commit"),
        "inner": ("2026-11-07T12:00:00Z", "commit"),
        "dirty": ("2026-11-03T12:00:00Z", "commit"),
        "untracked": ("2026-11-20T12:00:00Z", "commit"),
        "notrepo": ("2026-11-10T12:00:00Z", "checkpoint"),
        "outer": ("2026-11-06T12:00:00Z", "commit"),
        "clean": ("2026-11-01T12:00:00Z", "commit"),
        "nocommits": (None, None),
    }
    assert [name for name in projects if projects[name]["relative_activity"] == "never"] == ["nocommits"]


def test_a_checkpoint_newer_than_the_last_commit_is_the_last_touch(world):
    path = world.repository("both", commit="2026-11-05T12:00:00Z")
    checkpoint(path, "2026-11-15-090000")
    world.save()

    entry = world.board()["projects"]["both"]

    assert (entry["last_activity"], entry["last_activity_source"]) == ("2026-11-15T09:00:00Z", "checkpoint")


# ── AC1: dirty from git ───────────────────────────────────────────────────────────────────────────


@pytest.mark.parametrize(("name", "expected"), [("dirty", 2), ("untracked", 1), ("clean", 0), ("nocommits", 1)])
def test_the_repository_page_counts_what_git_status_counts(board_world, name, expected):
    """Every porcelain line, untracked included, against a registry flag that says the opposite."""
    path = Path(board_world.entries[name]["path"])
    assert porcelain_count(path) == expected, "the fixture built the tree it meant to"

    document = board_world.page(name)
    page = board_world.link(name)

    assert document["focus"]["dirty"] == expected
    noun = "file" if expected == 1 else "files"
    assert re.search(rf"^\s*Uncommitted:\s+{expected} {noun}\s*$", page, re.MULTILINE), page


def test_a_directory_that_is_not_a_git_repo_says_so_and_never_zero(board_world):
    document = board_world.page("notrepo")
    page = board_world.link("notrepo")

    assert document["focus"]["dirty"] is None
    assert re.search(r"^\s*Uncommitted:\s+not a git repo\s*$", page, re.MULTILINE), page
    assert "not a git repo" in arrival.brief(document)


def test_the_arrival_brief_counts_the_dirty_tree(board_world):
    """The brief read the Stop hook's flag, which skipped untracked files and went stale between turns."""
    assert "2 uncommitted files" in arrival.brief(board_world.page("dirty"))
    assert "1 uncommitted file" in arrival.brief(board_world.page("untracked"))
    assert "uncommitted" not in arrival.brief(board_world.page("clean"))


def test_the_queen_board_carries_no_dirty_count(board_world):
    """Dirty is repository scope only (Non-Goals): the Queen's JSON carries no count. test_grid pins its zero forks."""
    document = board_world.board()

    assert (document.get("focus") or {}).get("dirty") is None
    assert all("dirty" not in entry for entry in document["projects"].values())


# ── AC5: a sweep is not activity ──────────────────────────────────────────────────────────────────


def test_a_marked_checkpoint_and_the_stop_hook_leave_last_touched_unchanged(world):
    """The usage-watch sweep sends /borg-link-up auto to each pane; it writes a marked checkpoint and the turn ends."""
    path = world.repository("swept", commit="2026-11-05T12:00:00Z")
    checkpoint(path, "2026-11-15-090000")
    world.save()
    before = world.board()["projects"]["swept"]

    checkpoint(path, "2026-12-01-080000", body=f"{AUTO_MARKER}\n## 1. Goal\n\ncarried forward\n")
    world.hook("borg-link-up.sh", path)
    after = world.board()["projects"]["swept"]

    assert before["last_activity"] == "2026-11-15T09:00:00Z"
    assert (after["last_activity"], after["last_activity_source"]) == (before["last_activity"], "checkpoint")
