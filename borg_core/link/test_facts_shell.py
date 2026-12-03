"""The I/O half of the deriver against real files: temporary git repositories, checkpoint stores and a stubbed fork.

Expected epochs are written by hand from GIT_COMMITTER_DATE and checkpoint names under TZ=UTC; nothing here asks the
code under test what the answer should be.
"""

from __future__ import annotations

import os
import subprocess
import time
from pathlib import Path

import pytest

from borg_core import proc
from borg_core.link import facts_shell, shell

# 2026-11-05T09:00:00Z and 2026-11-15T09:00:00Z, by hand: 2026-01-01T00:00:00Z is 1767225600, plus 308 days and 9h.
NOV_05 = 1793869200
NOV_15 = 1794733200


@pytest.fixture
def utc():
    """Checkpoint names are local time; pin the zone so the epochs above are the answer."""
    before = os.environ.get("TZ")
    os.environ["TZ"] = "UTC"
    time.tzset()
    yield
    if before is None:
        del os.environ["TZ"]
    else:
        os.environ["TZ"] = before
    time.tzset()


def _git(directory: Path, *args: str, date: str | None = None) -> None:
    env = {**os.environ, **({"GIT_COMMITTER_DATE": date, "GIT_AUTHOR_DATE": date} if date else {})}
    subprocess.run(["git", "-C", str(directory), *args], check=True, capture_output=True, env=env)


def _repository(path: Path, date: str | None = "2026-11-05T09:00:00Z") -> Path:
    path.mkdir(parents=True)
    _git(path, "init", "-q")
    (path / ".git" / "info" / "exclude").write_text(".borg/\n")
    if date:
        (path / "a.txt").write_text("a\n")
        _git(path, "add", "a.txt")
        _git(path, "commit", "-q", "-m", "one", date=date)
    return path


def _checkpoint(path: Path, name: str, body: str = "# checkpoint\n") -> None:
    store = path / ".borg" / "checkpoints"
    store.mkdir(parents=True, exist_ok=True)
    (store / name).write_text(body)


def test_live_panes_resolves_each_path_and_keeps_the_command(monkeypatch, tmp_path):
    real = tmp_path / "real"
    real.mkdir()
    (tmp_path / "link").symlink_to(real)
    seen = []

    def fake(argv, timeout=None, cwd=None):
        seen.append(argv)
        return 0, f"2.1.205\t{tmp_path / 'link'}\nzsh\t{real}\n"

    monkeypatch.setattr(proc, "run_capture", fake)
    assert facts_shell.live_panes() == [("2.1.205", str(real.resolve())), ("zsh", str(real.resolve()))]
    assert seen == [["tmux", "list-panes", "-a", "-F", "#{pane_current_command}\t#{pane_current_path}"]]


@pytest.mark.parametrize("captured", [None, (1, "claude\t/x\n")])
def test_no_tmux_or_a_failed_listing_is_no_panes(monkeypatch, captured):
    monkeypatch.setattr(proc, "run_capture", lambda argv, timeout=None, cwd=None: captured)
    assert facts_shell.live_panes() == []


def test_commit_epoch_reads_the_reflog_without_forking(monkeypatch, tmp_path):
    repository = _repository(tmp_path / "r")
    monkeypatch.setattr(proc, "run_capture", lambda *a, **k: pytest.fail("commit_epoch forked"))
    assert facts_shell.commit_epoch(str(repository)) == NOV_05


def test_a_huge_reflog_is_read_from_its_tail(tmp_path):
    repository = _repository(tmp_path / "r")
    reflog = repository / ".git" / "logs" / "HEAD"
    newest = reflog.read_text()
    reflog.write_text("x" * 20000 + "\n" + newest)
    assert facts_shell.commit_epoch(str(repository)) == NOV_05


def test_no_history_or_no_git_is_no_commit(tmp_path):
    assert facts_shell.commit_epoch(str(_repository(tmp_path / "empty", date=None))) is None
    plain = tmp_path / "plain"
    plain.mkdir()
    assert facts_shell.commit_epoch(str(plain)) is None


def test_the_newest_unmarked_checkpoint_names_the_time(utc, tmp_path):
    _checkpoint(tmp_path, "2026-11-15-090000-aaaaaa.md")
    _checkpoint(tmp_path, "2026-11-10-090000-bbbbbb.md")
    _checkpoint(tmp_path, "2026-12-01-090000-cccccc.md", "<!-- borg:auto-checkpoint session=sweep -->\n")
    _checkpoint(tmp_path, "2026-12-02-090000-dddddd.txt")
    _checkpoint(tmp_path, "zz-notes.md")
    (tmp_path / ".borg" / "checkpoints" / "2026-12-03-090000-dir.md").mkdir()
    assert facts_shell.checkpoint_epoch(str(tmp_path)) == NOV_15


def test_only_marked_checkpoints_or_none_is_no_checkpoint(tmp_path):
    assert facts_shell.checkpoint_epoch(str(tmp_path)) is None
    _checkpoint(tmp_path, "2026-12-01-090000-cccccc.md", "<!-- borg:auto-checkpoint -->\n")
    assert facts_shell.checkpoint_epoch(str(tmp_path)) is None


def test_last_touched_takes_the_newer_owner_through_a_symlink(utc, tmp_path):
    repository = _repository(tmp_path / "r")
    (tmp_path / "alias").symlink_to(repository)
    assert facts_shell.last_touched(str(tmp_path / "alias")) == (NOV_05, "commit")
    _checkpoint(repository, "2026-11-15-090000-aaaaaa.md")
    assert facts_shell.last_touched(str(tmp_path / "alias")) == (NOV_15, "checkpoint")


@pytest.mark.parametrize("path", ["", "null", "/no/such/borg/dir"])
def test_no_usable_path_is_never_touched(path):
    assert facts_shell.last_touched(path) == (None, None)


def test_dirty_counts_every_porcelain_line_with_one_locked_free_fork(monkeypatch, tmp_path):
    repository = _repository(tmp_path / "r")
    (repository / "a.txt").write_text("changed\n")
    (repository / "new.txt").write_text("new\n")
    forks = []
    real = proc.run_capture

    def spy(argv, timeout=None, cwd=None):
        forks.append(argv)
        return real(argv, timeout, cwd)

    monkeypatch.setattr(proc, "run_capture", spy)
    assert facts_shell.dirty(str(repository)) == 2
    assert forks == [["git", "--no-optional-locks", "-C", str(repository.resolve()), "status", "--porcelain"]]


def test_a_clean_repository_is_zero_and_no_commits_still_counts(tmp_path):
    assert facts_shell.dirty(str(_repository(tmp_path / "clean"))) == 0
    empty = _repository(tmp_path / "empty", date=None)
    (empty / "draft.txt").write_text("d\n")
    assert facts_shell.dirty(str(empty)) == 1


@pytest.mark.parametrize("path", [None, "", "null", "/no/such/borg/dir"])
def test_no_usable_path_is_not_a_git_repo(path):
    assert facts_shell.dirty(path) is None


def test_a_plain_directory_is_not_a_git_repo_and_forks_nothing(monkeypatch, tmp_path):
    monkeypatch.setattr(proc, "run_capture", lambda *a, **k: pytest.fail("dirty forked outside git"))
    assert facts_shell.dirty(str(tmp_path)) is None


def test_a_failed_status_is_unknown_never_clean(monkeypatch, tmp_path):
    repository = _repository(tmp_path / "r")
    monkeypatch.setattr(proc, "run_capture", lambda argv, timeout=None, cwd=None: (128, ""))
    assert facts_shell.dirty(str(repository)) is None


def test_derive_registry_derives_every_entry_from_its_own_path(monkeypatch, tmp_path):
    live = _repository(tmp_path / "live")
    quiet = _repository(tmp_path / "quiet", date="2026-11-15T09:00:00Z")
    monkeypatch.setattr(facts_shell, "live_panes", lambda: [("claude", str(live.resolve()))])
    registry = {
        "repositories": {
            "live": {"path": str(live), "status": "waiting", "waiting_reason": "q"},
            "quiet": {"path": str(quiet), "status": "active", "last_activity": "2099-01-01T00:00:00Z"},
            "pathless": {"path": None, "status": "active"},
        },
        "other": 1,
    }
    got = facts_shell.derive_registry(registry)
    assert got["other"] == 1
    rows = got["repositories"]
    assert (rows["live"]["status"], rows["live"]["last_activity"], rows["live"]["waiting_reason"]) == (
        "waiting",
        "2026-11-05T09:00:00Z",
        "q",
    )
    assert (rows["quiet"]["status"], rows["quiet"]["last_activity"]) == ("idle", "2026-11-15T09:00:00Z")
    assert (rows["pathless"]["status"], rows["pathless"]["last_activity"]) == ("idle", None)


def test_the_read_path_never_applies_the_reap_overlay(monkeypatch):
    calls = []

    def fake(apply_reap=True, now=None):
        calls.append((apply_reap, now))
        return {"repositories": {}}

    monkeypatch.setattr(shell, "registry_with_state", fake)
    monkeypatch.setattr(facts_shell, "live_panes", lambda: [])
    assert facts_shell.registry(now=7) == {"repositories": {}}
    assert calls == [(False, 7)]
