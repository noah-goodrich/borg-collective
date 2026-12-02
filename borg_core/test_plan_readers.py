"""Every Python plan reader agrees with the shared resolver (borg_core/plan_resolve.py) about a LINKED worktree.

Before #551 `PROJECT_PLAN.md` was tracked, so a nanoprobe, verify or plain `git worktree add` worktree had the plan.
Now the plan is an untracked link, and only `borg start` and `drone` make one. A worktree whose branch carries the
in-flight directive finds the plan through the resolver; one whose branch lacks it finds none; a link into
`docs/plans/assimilated/` is a finished plan. Real git worktrees throughout: the readers' input is what git says."""

from __future__ import annotations

import os
from pathlib import Path

import pytest

from borg_core.checkpoint import prepare_cli, prepare_shell
from borg_core.conftest import PLAN_DIRECTIVE, add_worktree, git
from borg_core.link import shell as link_shell
from borg_core.manifest import cli as manifest_cli
from borg_core.nextpick import shell as nextpick_shell
from borg_core.planstate import cli as planstate_cli


def _archive_in_main(repo: Path) -> None:
    """Assimilate in the main checkout: the directive moves to docs/plans/assimilated/ and the link follows it."""
    archived = repo / "docs/plans/assimilated/2026-11-01-thing.md"
    archived.parent.mkdir(parents=True)
    (repo / PLAN_DIRECTIVE).rename(archived)
    (repo / "PROJECT_PLAN.md").unlink()
    (repo / "PROJECT_PLAN.md").symlink_to("docs/plans/assimilated/2026-11-01-thing.md")
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "archive")


def test_link_read_plan_finds_the_plan_in_a_worktree_with_the_directive(plan_repo: Path) -> None:
    assert link_shell.read_plan(str(add_worktree(plan_repo, "with", "main"))) is not None


def test_link_read_plan_finds_none_in_a_worktree_without_the_directive(plan_repo: Path) -> None:
    assert link_shell.read_plan(str(add_worktree(plan_repo, "without", "main~1"))) is None


def test_link_read_plan_treats_an_assimilated_link_as_no_plan(plan_repo: Path) -> None:
    _archive_in_main(plan_repo)
    assert link_shell.read_plan(str(plan_repo)) is None
    assert link_shell.read_plan(str(add_worktree(plan_repo, "finished", "main"))) is None


def test_link_read_directives_leaves_the_in_flight_directive_out_of_a_worktree(plan_repo: Path) -> None:
    worktree = add_worktree(plan_repo, "with", "main")
    assert link_shell.read_directives(str(worktree)) == []
    assert [d["slug"] for d in link_shell.read_directives(str(add_worktree(plan_repo, "bare", "main~1")))] == []


def test_nextpick_read_plans_finds_the_plan_in_a_worktree_with_the_directive(plan_repo: Path) -> None:
    with_plan = add_worktree(plan_repo, "with", "main")
    without = add_worktree(plan_repo, "without", "main~1")
    repositories = {"a": {"path": str(with_plan)}, "b": {"path": str(without)}}
    assert sorted(nextpick_shell.read_plans(repositories, ["a", "b"])) == ["a"]


def test_nextpick_read_plans_skips_an_assimilated_link(plan_repo: Path) -> None:
    _archive_in_main(plan_repo)
    assert nextpick_shell.read_plans({"a": {"path": str(plan_repo)}}, ["a"]) == {}


def test_manifest_declared_slug_reads_the_directive_copy_in_a_worktree(plan_repo: Path) -> None:
    worktree = add_worktree(plan_repo, "with", "main")
    assert manifest_cli._declared_plan_slug(str(worktree)) == "2026-11-01-thing"  # pylint: disable=protected-access
    bare = add_worktree(plan_repo, "bare", "main~1")
    assert manifest_cli._declared_plan_slug(str(bare)) == ""  # pylint: disable=protected-access


def test_checkpoint_prepare_plan_path_resolves_in_a_worktree(plan_repo: Path) -> None:
    worktree = add_worktree(plan_repo, "with", "main")
    assert prepare_shell.plan_path(str(worktree)) == str(worktree / PLAN_DIRECTIVE)
    assert prepare_shell.plan_path(str(add_worktree(plan_repo, "bare", "main~1"))) == ""


def test_checkpoint_prepare_plan_path_flag_prints_only_the_resolved_path(plan_repo: Path) -> None:
    worktree = add_worktree(plan_repo, "with", "main")
    bare = add_worktree(plan_repo, "bare", "main~1")
    found = prepare_cli.plan_path_run(prepare_cli.parse_quietly(["--plan-path", "--cwd", str(worktree)]))
    assert found == (str(worktree / PLAN_DIRECTIVE) + "\n", "", 0)
    assert prepare_cli.plan_path_run(prepare_cli.parse_quietly(["--plan-path", "--cwd", str(bare)])) == ("", "", 0)


def test_plan_path_flag_never_prints_the_skeleton_on_a_crash(monkeypatch, capfd) -> None:
    def boom(cwd: str = "") -> str:
        raise RuntimeError("disk on fire")

    monkeypatch.setattr(prepare_shell, "resolved_plan", boom)
    assert prepare_cli.main(["--plan-path"]) == 1
    seen = capfd.readouterr()
    assert seen.out == ""
    assert "disk on fire" in seen.err


def test_plan_path_flag_never_prints_the_skeleton_on_a_bad_argument(capfd) -> None:
    assert prepare_cli.main(["--plan-path", "--bogus"]) == 2
    seen = capfd.readouterr()
    assert seen.out == ""
    assert "bad arguments" in seen.err


@pytest.mark.parametrize(
    "argv",
    [["--plan", "--bogus"], ["--plan-path=1"], ["--plan", "--cwd"], ["--p", "--bogus"], ["--plan-p=1"]],
)
def test_a_plan_path_spelling_that_fails_to_parse_prints_nothing_and_exits_2(argv: list[str], capfd) -> None:
    assert prepare_cli.main(argv) == 2
    seen = capfd.readouterr()
    assert seen.out == ""
    assert "bad arguments" in seen.err


@pytest.mark.parametrize("argv", [["--plan", "--help"], ["--plan-path=x", "-h"], ["--plan-path", "--help"]])
def test_a_plan_path_help_request_prints_no_usage_on_stdout_and_exits_2(argv: list[str], capfd) -> None:
    assert prepare_cli.main(argv) == 2
    assert capfd.readouterr().out == ""


def test_help_outside_plan_mode_prints_its_usage(capfd) -> None:
    with pytest.raises(SystemExit) as raised:
        prepare_cli.main(["--help"])
    assert raised.value.code == 0
    assert "--plan-path" in capfd.readouterr().out


def test_plan_path_flag_exits_zero_and_prints_nothing_when_there_is_no_plan(tmp_path: Path, capfd) -> None:
    assert prepare_cli.main(["--plan-path", "--cwd", str(tmp_path)]) == 0
    assert capfd.readouterr().out == ""


def test_planstate_apply_writes_the_directive_copy_of_a_worktree_without_a_link(plan_repo: Path) -> None:
    worktree = add_worktree(plan_repo, "with", "main")
    copy = worktree / PLAN_DIRECTIVE
    copy.write_text(
        "# plan\n\n## Acceptance criteria\n\n- [ ] AC1 it exists.\n  - Evidence: `path:docs/shipped.md`\n",
        encoding="utf-8",
    )
    (worktree / "docs/shipped.md").write_text("shipped\n", encoding="utf-8")
    try:
        planstate_cli.main([str(worktree / "PROJECT_PLAN.md"), "--json", "--apply", "--root", str(worktree)])
    except SystemExit as exc:
        assert not exc.code
    assert "- [x] AC1" in copy.read_text(encoding="utf-8")
    assert not os.path.lexists(worktree / "PROJECT_PLAN.md")


def test_an_abbreviated_plan_path_flag_still_prints_only_the_path(plan_repo: Path, capfd) -> None:
    worktree = add_worktree(plan_repo, "abbrev", "main")
    assert prepare_cli.main(["--plan", "--cwd", str(worktree)]) == 0
    assert capfd.readouterr().out == str(worktree / PLAN_DIRECTIVE) + "\n"
