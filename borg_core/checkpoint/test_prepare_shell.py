"""Tests for the impure reads behind `borg checkpoint-prepare` and its exit-0-always CLI."""

import json
import os
import subprocess
from datetime import datetime
from pathlib import Path

import pytest

from borg_core import proc
from borg_core.checkpoint import prepare, prepare_cli, prepare_shell, tracked_hint


@pytest.fixture(autouse=True)
def _sandbox(tmp_path, monkeypatch):
    """Machine-layer extensions and the git identity live in the sandbox, never the developer's."""
    monkeypatch.setenv("BORG_DIR", str(tmp_path / "borgdir"))
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    monkeypatch.delenv("CLAUDE_CODE_SESSION_ID", raising=False)
    monkeypatch.delenv(prepare_shell.NOW_OVERRIDE_ENV, raising=False)


def _git_repo(tmp_path: Path) -> Path:
    repo = tmp_path / "repo"
    repo.mkdir()
    subprocess.run(["git", "init", "-q", str(repo)], check=True)
    return repo


# ------------------------------------------------------------------------------------------ budget


def test_budget_slice_is_the_cap_while_time_remains(monkeypatch):
    monkeypatch.setattr(prepare_shell.time, "monotonic", lambda: 100.0)
    budget = prepare_shell.Budget(20.0)
    assert budget.slice(5.0) == 5.0
    assert budget.slice(50.0) == 20.0


def test_budget_slice_is_zero_once_spent(monkeypatch):
    clock = iter([100.0, 125.0, 125.0])
    monkeypatch.setattr(prepare_shell.time, "monotonic", lambda: next(clock))
    budget = prepare_shell.Budget(20.0)
    assert budget.remaining() == 0.0
    assert budget.slice(5.0) == 0.0


def test_run_skips_the_subprocess_when_the_budget_is_spent(monkeypatch):
    calls = []
    monkeypatch.setattr(proc, "run_capture", lambda *a, **k: calls.append(a) or (0, ""))
    budget = prepare_shell.Budget(0.0)
    assert prepare_shell._run(["git", "status"], budget, 5.0) is None
    assert calls == []


# --------------------------------------------------------------------------------------------- clock


def test_now_honours_a_valid_override_and_ignores_garbage(monkeypatch):
    monkeypatch.setenv(prepare_shell.NOW_OVERRIDE_ENV, "2026-10-14T10:10:10")
    assert prepare_shell.now() == datetime(2026, 10, 14, 10, 10, 10)
    monkeypatch.setenv(prepare_shell.NOW_OVERRIDE_ENV, "not a time")
    assert prepare_shell.now().year >= 2026


# ----------------------------------------------------------------------------------- root and plan


def test_repository_root_is_the_git_toplevel_from_a_subdirectory(tmp_path):
    repo = _git_repo(tmp_path)
    sub = repo / "a" / "b"
    sub.mkdir(parents=True)
    root = prepare_shell.repository_root(str(sub), prepare_shell.Budget())
    assert Path(root).resolve() == repo.resolve()


def test_repository_root_falls_back_to_the_cwd_outside_a_repository(tmp_path):
    plain = tmp_path / "plain"
    plain.mkdir()
    assert prepare_shell.repository_root(str(plain), prepare_shell.Budget()) == str(plain)


def test_plan_path_prefers_the_root_file_then_docs_plans(tmp_path):
    assert prepare_shell.plan_path(str(tmp_path)) == ""
    (tmp_path / "docs" / "plans").mkdir(parents=True)
    (tmp_path / "docs" / "plans" / "PROJECT_PLAN.md").write_text("x")
    assert prepare_shell.plan_path(str(tmp_path)).endswith(os.path.join("docs", "plans", "PROJECT_PLAN.md"))
    (tmp_path / "PROJECT_PLAN.md").write_text("x")
    assert prepare_shell.plan_path(str(tmp_path)) == str(tmp_path / "PROJECT_PLAN.md")


def test_plan_path_follows_a_symlink_to_the_directive(tmp_path):
    """#538: PROJECT_PLAN.md is a link to the in-flight directive; a live link is a plan, a dangling one is not."""
    (tmp_path / "docs" / "plans" / "directives").mkdir(parents=True)
    (tmp_path / "docs" / "plans" / "directives" / "d.md").write_text("x")
    (tmp_path / "PROJECT_PLAN.md").symlink_to("docs/plans/directives/d.md")
    assert prepare_shell.plan_path(str(tmp_path)) == str(tmp_path / "PROJECT_PLAN.md")
    (tmp_path / "docs" / "plans" / "directives" / "d.md").unlink()
    assert prepare_shell.plan_path(str(tmp_path)) == ""


def test_plan_tracked_is_true_only_for_a_plan_git_tracks(tmp_path):
    repo = _git_repo(tmp_path)
    plan = repo / "PROJECT_PLAN.md"
    plan.write_text("x")
    assert prepare_shell.plan_tracked(str(repo), str(plan), prepare_shell.Budget(20.0)) is False
    subprocess.run(["git", "-C", str(repo), "add", "PROJECT_PLAN.md"], check=True)
    assert prepare_shell.plan_tracked(str(repo), str(plan), prepare_shell.Budget(20.0)) is True
    assert prepare_shell.plan_tracked(str(repo), "", prepare_shell.Budget(20.0)) is False


def test_a_tracked_plan_is_still_read_and_reported(tmp_path):
    repo = _git_repo(tmp_path)
    (repo / "PROJECT_PLAN.md").write_text("x")
    subprocess.run(["git", "-C", str(repo), "add", "PROJECT_PLAN.md"], check=True)
    facts = prepare_shell.gather(str(repo))
    assert facts.plan.endswith("PROJECT_PLAN.md")
    assert facts.plan_tracked.endswith("PROJECT_PLAN.md")


def test_a_tracked_dangling_link_is_reported_and_is_no_plan(tmp_path):
    repo = _git_repo(tmp_path)
    (repo / "PROJECT_PLAN.md").symlink_to("docs/plans/directives/gone.md")
    subprocess.run(["git", "-C", str(repo), "add", "PROJECT_PLAN.md"], check=True)
    assert prepare_shell.tracked_plan(str(repo), prepare_shell.Budget(20.0)) == str(repo / "PROJECT_PLAN.md")
    facts = prepare_shell.gather(str(repo))
    assert facts.plan == ""
    assert facts.plan_tracked.endswith("PROJECT_PLAN.md")
    assert facts.plan_stem == ""


def test_a_dangling_root_link_does_not_hide_a_tracked_legacy_plan(tmp_path):
    """#538: each candidate is asked of git's index on its own, whatever state the root link is in."""
    repo = _git_repo(tmp_path)
    (repo / "docs" / "plans").mkdir(parents=True)
    (repo / "docs" / "plans" / "PROJECT_PLAN.md").write_text("x")
    subprocess.run(["git", "-C", str(repo), "add", "docs/plans/PROJECT_PLAN.md"], check=True)
    (repo / "PROJECT_PLAN.md").symlink_to("docs/plans/directives/gone.md")
    legacy = str(repo / "docs" / "plans" / "PROJECT_PLAN.md")
    assert prepare_shell.tracked_plan(str(repo), prepare_shell.Budget(20.0)) == legacy
    facts = prepare_shell.gather(str(repo))
    assert facts.plan_tracked == legacy
    line = [x for x in prepare.render(facts).splitlines() if x.startswith("PLAN_TRACKED")][0]
    assert "git mv docs/plans/PROJECT_PLAN.md docs/plans/directives/<date>-<slug>.md" in line


def test_tracked_hint_is_the_one_source_of_the_hook_text(tmp_path):
    repo = _git_repo(tmp_path)
    directives = repo / "docs" / "plans" / "directives"
    directives.mkdir(parents=True)
    (directives / "2026-11-29-my-slug.md").write_text("x")
    (repo / "PROJECT_PLAN.md").symlink_to("docs/plans/directives/2026-11-29-my-slug.md")
    hint = tracked_hint.hint_for(str(repo), "PROJECT_PLAN.md")
    assert hint == prepare.plan_tracked_hint(str(repo / "PROJECT_PLAN.md"), "2026-11-29-my-slug")
    assert "git rm --cached PROJECT_PLAN.md" in hint and "borg start 2026-11-29-my-slug" in hint
    legacy = tracked_hint.hint_for(str(repo), "docs/plans/PROJECT_PLAN.md")
    assert "git mv docs/plans/PROJECT_PLAN.md docs/plans/directives/<date>-<slug>.md" in legacy
    assert "git rm --cached" not in legacy


def test_directive_stem_is_the_full_stem_of_a_linked_directive_else_empty(tmp_path):
    repo = _git_repo(tmp_path)
    directives = repo / "docs" / "plans" / "directives"
    directives.mkdir(parents=True)
    (directives / "2026-11-29-my-slug.md").write_text("x")
    (repo / "PROJECT_PLAN.md").symlink_to("docs/plans/directives/2026-11-29-my-slug.md")
    assert prepare_shell.directive_stem(str(repo / "PROJECT_PLAN.md")) == "2026-11-29-my-slug"
    (repo / "docs" / "plans" / "PROJECT_PLAN.md").write_text("x")
    assert prepare_shell.directive_stem(str(repo / "docs" / "plans" / "PROJECT_PLAN.md")) == ""
    assert prepare_shell.directive_stem("") == ""


# ------------------------------------------------------------------------------------ git status


def test_git_status_reports_the_branch_line_and_changes(tmp_path):
    repo = _git_repo(tmp_path)
    (repo / "new.txt").write_text("x")
    out, reason = prepare_shell.git_status(str(repo), prepare_shell.Budget())
    assert reason == ""
    assert out is not None and out.startswith("## ") and "?? new.txt" in out


def test_git_status_outside_a_repository_is_a_reason_not_an_error(tmp_path):
    out, reason = prepare_shell.git_status(str(tmp_path), prepare_shell.Budget())
    assert out is None and "exited" in reason


def test_git_status_without_git_installed(monkeypatch, tmp_path):
    monkeypatch.setattr(prepare_shell.shutil, "which", lambda name: None)
    assert prepare_shell.git_status(str(tmp_path), prepare_shell.Budget()) == (None, "git not installed")


def test_git_status_that_times_out(monkeypatch, tmp_path):
    monkeypatch.setattr(proc, "run_capture", lambda *a, **k: None)
    out, reason = prepare_shell.git_status(str(tmp_path), prepare_shell.Budget())
    assert out is None and "in time" in reason


def test_git_status_does_not_touch_the_index(tmp_path):
    repo = _git_repo(tmp_path)
    tracked = repo / "t.txt"
    tracked.write_text("one")
    subprocess.run(["git", "-C", str(repo), "add", "t.txt"], check=True)
    subprocess.run(
        ["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t.invalid", "commit", "-qm", "i"], check=True
    )
    tracked.write_text("one")  # same bytes, new stat: a plain `git status` would refresh the index
    index = repo / ".git" / "index"
    before = index.stat().st_mtime_ns
    prepare_shell.git_status(str(repo), prepare_shell.Budget())
    assert index.stat().st_mtime_ns == before


# ------------------------------------------------------------------------------------- manifest


def test_manifest_resolve_refuses_with_the_first_stderr_line(tmp_path):
    stem, reason = prepare_shell.manifest_resolve(str(tmp_path))
    assert stem == "" and reason.startswith("no manifest")


def test_manifest_resolve_returns_the_stem_for_one_manifest(tmp_path):
    from borg_core.manifest import cli as manifest_cli

    assert manifest_cli.main(["scaffold", "--repository", str(tmp_path), "--name", "s1", "--desc", "d"]) == 0
    assert prepare_shell.manifest_resolve(str(tmp_path)) == ("s1", "")


def test_manifest_resolve_survives_a_systemexit(monkeypatch, tmp_path):
    def boom(argv):
        raise SystemExit(2)

    monkeypatch.setattr(prepare_shell.manifest_cli, "main", boom)
    assert prepare_shell.manifest_resolve(str(tmp_path)) == ("", "resolve refused without a reason")


# ---------------------------------------------------------------------------------------------- PR


def _gh(monkeypatch, *, answer, head=(0, "topic\n")):
    monkeypatch.setattr(prepare_shell.shutil, "which", lambda name: f"/bin/{name}")

    def fake(argv, timeout=None, cwd=None):
        return head if argv[0] == "git" else answer

    monkeypatch.setattr(proc, "run_capture", fake)


def test_pull_request_reads_owner_repo_number_and_url(monkeypatch, tmp_path):
    body = json.dumps({"number": 7, "url": "https://github.com/own/rep/pull/7"})
    _gh(monkeypatch, answer=(0, body))
    assert prepare_shell.pull_request(str(tmp_path), prepare_shell.Budget()) == (
        "own/rep#7",
        "https://github.com/own/rep/pull/7",
        "",
    )


@pytest.mark.parametrize(
    "answer, head, expected",
    [
        (None, (0, "topic\n"), "did not answer"),
        ((1, ""), (0, "topic\n"), "exited 1"),
        ((0, "not json"), (0, "topic\n"), "unexpected shape"),
        ((0, json.dumps({"number": 7})), (0, "topic\n"), "unexpected shape"),
        ((0, json.dumps({"number": 7, "url": "https://evil.example/x y/pull/7"})), (0, "t\n"), "not a pull request"),
        ((0, json.dumps({"number": 8, "url": "https://github.com/o/r/pull/7"})), (0, "t\n"), "not a pull request"),
        ((0, "{}"), (1, ""), "detached HEAD"),
    ],
)
def test_pull_request_failures_become_reasons(monkeypatch, tmp_path, answer, head, expected):
    _gh(monkeypatch, answer=answer, head=head)
    ref, url, reason = prepare_shell.pull_request(str(tmp_path), prepare_shell.Budget())
    assert (ref, url) == ("", "") and expected in reason


def test_pull_request_without_gh(monkeypatch, tmp_path):
    monkeypatch.setattr(prepare_shell.shutil, "which", lambda name: None)
    assert prepare_shell.pull_request(str(tmp_path), prepare_shell.Budget()) == ("", "", "gh not installed")


# ------------------------------------------------------------------------------------ extensions


def _write_ext(base: Path, hook: str, text: str) -> Path:
    path = base / "skill-extensions" / "borg-link-up" / f"{hook}.md"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def test_extensions_absent_everywhere(tmp_path):
    found, rows = prepare_shell.extensions(str(tmp_path))
    assert rows == ()
    assert [e.hook for e in found] == list(prepare.HOOKS)
    assert all(e.machine is None and e.repository is None and e.precedence == prepare.NO_EXTENSION for e in found)


def test_extensions_both_layers_prose_repository_wins(tmp_path):
    _write_ext(tmp_path / "borgdir" / "extensions", "01-context", "machine text\n")
    _write_ext(tmp_path / ".borg", "01-context", "repo text\n")
    first = prepare_shell.extensions(str(tmp_path))[0][0]
    assert first.machine is not None and first.machine.body == "machine text\n"
    assert first.repository is not None and first.repository.body == "repo text\n"
    assert "repository layer wins" in first.precedence


def test_extensions_prefer_tool_row_and_machine_wins(tmp_path):
    _write_ext(tmp_path / "borgdir" / "extensions", "02-output", "- Prefer-tool: `mycli`\n- Instead-of: `gh`\n")
    _write_ext(tmp_path / ".borg", "02-output", "prose only\n")
    found, rows = prepare_shell.extensions(str(tmp_path))
    assert "machine layer wins" in found[1].precedence
    assert [(r.hook, r.layer, r.prefer, r.instead_of) for r in rows] == [("02-output", "machine", "mycli", "gh")]


def test_extensions_same_key_in_both_layers_is_flagged(tmp_path):
    _write_ext(tmp_path / "borgdir" / "extensions", "03-followup", "- Prefer-tool: a\n")
    _write_ext(tmp_path / ".borg", "03-followup", "- Prefer-tool: b\n")
    assert "both assert the same key" in prepare_shell.extensions(str(tmp_path))[0][2].precedence


def test_extensions_single_layer_note(tmp_path):
    _write_ext(tmp_path / ".borg", "01-context", "x")
    assert prepare_shell.extensions(str(tmp_path))[0][0].precedence == "only the repository layer is present"


def test_read_layer_is_bounded_and_reports_the_real_size(tmp_path):
    big = tmp_path / "big.md"
    big.write_bytes(b"a" * (prepare_shell.READ_CAP_BYTES + 5000))
    layer = prepare_shell._read_layer(str(big))
    assert layer is not None
    assert len(layer.body) == prepare_shell.READ_CAP_BYTES
    assert layer.total_bytes == prepare_shell.READ_CAP_BYTES + 5000


def test_read_layer_treats_unreadable_and_directories_as_absent(tmp_path):
    assert prepare_shell._read_layer(str(tmp_path / "missing.md")) is None
    assert prepare_shell._read_layer(str(tmp_path)) is None


def test_read_layer_survives_invalid_utf8(tmp_path):
    path = tmp_path / "bad.md"
    path.write_bytes(b"ok \xff\xfe bytes")
    layer = prepare_shell._read_layer(str(path))
    assert layer is not None and layer.body.startswith("ok ")


# ----------------------------------------------------------------------------------------- gather


def test_gather_on_an_empty_repository_has_no_problems(tmp_path, monkeypatch):
    monkeypatch.setenv(prepare_shell.NOW_OVERRIDE_ENV, "2026-10-14T10:10:10")
    monkeypatch.setattr(prepare_shell.shutil, "which", lambda name: "/usr/bin/git" if name == "git" else None)
    repo = _git_repo(tmp_path)
    facts = prepare_shell.gather(str(repo), "3b0f70ca-74cd")
    assert facts.problems == ()
    assert facts.checkpoint_path.endswith("/.borg/checkpoints/2026-10-14-101010-3b0f70.md")
    assert facts.pr_reason == "gh not installed"
    assert facts.git_status is not None


def test_source_dir_is_the_directory_holding_borg_core(tmp_path, monkeypatch):
    monkeypatch.setenv(prepare_shell.NOW_OVERRIDE_ENV, "2026-10-14T10:10:10")
    found = Path(prepare_shell.source_dir())
    assert found.is_absolute()
    assert (found / "borg_core" / "checkpoint" / "prepare_shell.py").is_file()
    assert prepare_shell.gather(str(_git_repo(tmp_path))).source_dir == str(found)


def test_gather_advances_the_checkpoint_name_past_an_existing_file(tmp_path, monkeypatch):
    monkeypatch.setenv(prepare_shell.NOW_OVERRIDE_ENV, "2026-10-14T10:10:10")
    repo = _git_repo(tmp_path)
    taken = repo / ".borg" / "checkpoints"
    taken.mkdir(parents=True)
    (taken / "2026-10-14-101010.md").write_text("x")
    assert prepare_shell.gather(str(repo)).checkpoint_path.endswith("2026-10-14-101010-2.md")


def test_gather_turns_a_raising_step_into_a_problem_and_keeps_going(tmp_path, monkeypatch):
    def boom(root):
        raise RuntimeError("disk on fire")

    monkeypatch.setattr(prepare_shell, "plan_path", boom)
    facts = prepare_shell.gather(str(_git_repo(tmp_path)))
    assert facts.plan == ""
    assert any("plan lookup failed: RuntimeError: disk on fire" in p for p in facts.problems)
    assert facts.extensions


def test_gather_flags_a_missing_cwd(tmp_path):
    facts = prepare_shell.gather(str(tmp_path / "nope"))
    assert any("cwd is not a directory" in p for p in facts.problems)


@pytest.mark.skipif(os.geteuid() == 0, reason="root can read a mode 000 directory")
def test_gather_flags_an_unreadable_cwd(tmp_path):
    locked = tmp_path / "locked"
    locked.mkdir()
    locked.chmod(0)
    try:
        facts = prepare_shell.gather(str(locked))
    finally:
        locked.chmod(0o755)
    assert any("cwd is not readable" in p for p in facts.problems)


# ------------------------------------------------------------------------------------------ CLI


def test_build_with_bad_arguments_is_a_skeleton_with_a_fallback(capsys):
    text = prepare_cli.build(prepare_cli.parse_quietly(["--no-such-flag"]))
    assert text.splitlines()[0] == "borg checkpoint-prepare v1"
    assert text.splitlines()[-1].startswith("STATUS: fallback: bad arguments:")
    assert capsys.readouterr().err == ""


def test_build_turns_a_crash_into_a_skeleton(monkeypatch):
    def boom(cwd, session):
        raise RuntimeError("kaput")

    monkeypatch.setattr(prepare_cli.prepare_shell, "gather", boom)
    assert (
        prepare_cli.build(prepare_cli.parse_quietly([])).splitlines()[-1]
        == "STATUS: fallback: internal error: RuntimeError: kaput"
    )


def test_build_passes_cwd_and_session_through(tmp_path, monkeypatch):
    seen = []

    def spy(cwd, session):
        seen.append((cwd, session))
        return prepare.Facts()

    monkeypatch.setattr(prepare_cli.prepare_shell, "gather", spy)
    prepare_cli.build(prepare_cli.parse_quietly(["--cwd", str(tmp_path), "--session", "abc"]))
    assert seen == [(str(tmp_path), "abc")]


def test_main_writes_the_document_to_stdout_and_returns_zero(tmp_path, capsysbinary):
    assert prepare_cli.main(["--cwd", str(tmp_path)]) == 0
    assert capsysbinary.readouterr().out.startswith(b"borg checkpoint-prepare v1\n")


def test_main_returns_zero_on_a_closed_pipe(monkeypatch, tmp_path):
    class Closed:
        class buffer:  # noqa: N801 - mimics sys.stdout.buffer
            @staticmethod
            def write(data):
                raise BrokenPipeError

            @staticmethod
            def flush():
                raise BrokenPipeError

        @staticmethod
        def fileno():
            raise OSError("no fd")

    monkeypatch.setattr(prepare_cli.sys, "stdout", Closed)
    assert prepare_cli.main(["--cwd", str(tmp_path)]) == 0


def test_the_docs_give_the_same_migration_as_the_hint():
    """One procedure: `git mv` into the directives directory, commit, `borg start`.

    The docs say it or defer to the line."""
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    with open(os.path.join(root, "docs", "upgrading.md"), encoding="utf-8") as handle:
        upgrading = handle.read()
    with open(os.path.join(root, "skills", "borg-link-up", "references", "criteria.md"), encoding="utf-8") as handle:
        criteria = handle.read()
    assert "git mv PROJECT_PLAN.md docs/plans/directives/<date>-<slug>.md`, commit, then `borg start" in upgrading
    assert "git rm --cached PROJECT_PLAN.md, move" not in criteria
    assert "PLAN_TRACKED:" in criteria and "do not paraphrase" in criteria


# ------------------------------------------------------------------------------------ carry forward

CHECKPOINT_WITH_ITEMS = """# Checkpoint

## 4. Blockers
No blockers.

Waits on you:
- Decide whether to ship the parser change now.
- Rotate the demo token in the vault.
- Approve the merge of #5 after the review.
- Pick the retry policy.
  - Why open: two designs fit.
  - Options: A) retry thrice, B) fail fast.
  - Recommend: A.

## 5. Next Session
- Decide whether to start the next slice.
"""


def _checkpoint(repo: Path, name: str, body: str, mtime: int | None = None) -> Path:
    path = repo / ".borg" / "checkpoints" / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(body, encoding="utf-8")
    if mtime is not None:
        os.utime(path, (mtime, mtime))
    return path


def test_carry_forward_lists_one_line_decisions_only(tmp_path):
    repo = _git_repo(tmp_path)
    _checkpoint(repo, "2026-12-01-101010-aaaaaa.md", CHECKPOINT_WITH_ITEMS)
    assert prepare_shell.carry_forward(str(repo)) == (
        "Decide whether to ship the parser change now.",
        "Approve the merge of #5 after the review.",
    )


def test_carry_forward_skips_cards_chores_and_none(tmp_path):
    repo = _git_repo(tmp_path)
    body = "## 4. Blockers\nWaits on you:\n- Rotate the demo token.\n- Pick X.\n  - Why open: y.\n  - Options: a, b.\n"
    _checkpoint(repo, "2026-12-01-101010-aaaaaa.md", body)
    assert prepare_shell.carry_forward(str(repo)) == ()
    _checkpoint(repo, "2026-12-02-101010-bbbbbb.md", "## 4. Blockers\nWaits on you: none\n")
    assert prepare_shell.carry_forward(str(repo)) == ()


def test_carry_forward_is_empty_without_a_previous_checkpoint(tmp_path):
    repo = _git_repo(tmp_path)
    assert prepare_shell.carry_forward(str(repo)) == ()
    (repo / ".borg" / "checkpoints").mkdir(parents=True)
    assert prepare_shell.carry_forward(str(repo)) == ()


def test_carry_forward_reads_only_the_newest_checkpoint(tmp_path):
    repo = _git_repo(tmp_path)
    _checkpoint(repo, "2026-12-01-101010-aaaaaa.md", CHECKPOINT_WITH_ITEMS, mtime=1_000)
    _checkpoint(repo, "2026-12-02-101010-bbbbbb.md", "## 4. Blockers\nWaits on you: none\n", mtime=2_000)
    assert prepare_shell.carry_forward(str(repo)) == ()


def test_gather_fills_carry_forward_from_the_previous_checkpoint(tmp_path):
    repo = _git_repo(tmp_path)
    _checkpoint(repo, "2026-12-01-101010-aaaaaa.md", CHECKPOINT_WITH_ITEMS)
    facts = prepare_shell.gather(cwd=str(repo))
    assert "Decide whether to ship the parser change now." in facts.carry_forward
    assert facts.problems == ()
