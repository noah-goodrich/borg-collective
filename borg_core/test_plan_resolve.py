"""Tests for the shared plan resolver (borg_core/plan_resolve.py). Real git repositories and worktrees, no mocks:
the resolver's whole job is to read what git says about a worktree."""

from __future__ import annotations

from pathlib import Path

from borg_core import plan_resolve
from borg_core.conftest import PLAN_DIRECTIVE, add_worktree, git


def test_linked_worktree_with_the_directive_finds_it(plan_repo: Path) -> None:
    worktree = add_worktree(plan_repo, "with", "main")
    assert plan_resolve.resolve_plan(worktree) == worktree / PLAN_DIRECTIVE
    assert plan_resolve.inflight_directive(worktree) == plan_resolve.physical_path(worktree / PLAN_DIRECTIVE)


def test_linked_worktree_without_the_directive_has_no_plan(plan_repo: Path) -> None:
    worktree = add_worktree(plan_repo, "without", "main~1")
    assert plan_resolve.resolve_plan(worktree) is None
    assert plan_resolve.inflight_directive(worktree) == ""


def test_main_checkout_returns_its_own_link(plan_repo: Path) -> None:
    assert plan_resolve.resolve_plan(plan_repo) == plan_repo / "PROJECT_PLAN.md"
    assert plan_resolve.inflight_directive(plan_repo) == plan_resolve.physical_path(plan_repo / PLAN_DIRECTIVE)


def test_worktree_own_plan_file_wins_over_the_main_link(plan_repo: Path) -> None:
    worktree = add_worktree(plan_repo, "own", "main")
    (worktree / "PROJECT_PLAN.md").write_text("plain file\n")
    assert plan_resolve.resolve_plan(worktree) == worktree / "PROJECT_PLAN.md"
    assert plan_resolve.inflight_directive(worktree) == ""


def test_assimilated_link_is_no_plan_anywhere(plan_repo: Path) -> None:
    archived = plan_repo / "docs/plans/assimilated/2026-11-01-thing.md"
    archived.parent.mkdir(parents=True)
    (plan_repo / PLAN_DIRECTIVE).rename(archived)
    (plan_repo / "PROJECT_PLAN.md").unlink()
    (plan_repo / "PROJECT_PLAN.md").symlink_to("docs/plans/assimilated/2026-11-01-thing.md")
    git(plan_repo, "add", "-A")
    git(plan_repo, "commit", "-q", "-m", "archive")
    worktree = add_worktree(plan_repo, "finished", "main")
    assert plan_resolve.resolve_plan(plan_repo) is None
    assert plan_resolve.resolve_plan(worktree) is None
    assert plan_resolve.inflight_directive(plan_repo) == ""


def test_dangling_link_is_returned_as_is(plan_repo: Path) -> None:
    (plan_repo / "PROJECT_PLAN.md").unlink()
    (plan_repo / "PROJECT_PLAN.md").symlink_to("docs/plans/directives/gone.md")
    plan = plan_resolve.resolve_plan(plan_repo)
    assert plan == plan_repo / "PROJECT_PLAN.md"
    assert plan is not None and not plan.exists()


def test_absolute_or_escaping_main_link_is_not_followed(plan_repo: Path) -> None:
    (plan_repo / "PROJECT_PLAN.md").unlink()
    (plan_repo / "PROJECT_PLAN.md").symlink_to(plan_repo / PLAN_DIRECTIVE)
    worktree = add_worktree(plan_repo, "absolute", "main")
    assert plan_resolve.resolve_plan(worktree) is None
    (plan_repo / "PROJECT_PLAN.md").unlink()
    (plan_repo / "PROJECT_PLAN.md").symlink_to("../elsewhere.md")
    assert plan_resolve.resolve_plan(worktree) is None


def test_not_a_repository_has_no_plan(tmp_path: Path) -> None:
    assert plan_resolve.resolve_plan(tmp_path) is None
