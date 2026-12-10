"""Tests for `borg chores run`: the stale-mention scan on a fixture repository, the cap, the ledger, exit 0."""

from __future__ import annotations

import json
import subprocess
import time
from pathlib import Path

import pytest

from borg_core.chores import cli, scan


def _git(repo: Path, *args: str) -> None:
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True)


def _write(repo: Path, rel: str, text: str) -> None:
    path = repo / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


@pytest.fixture(autouse=True)
def _hermetic(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """A private state root, and the reviewer off: only the tests that opt in launch a (fake) claude."""
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.setenv("BORG_CHORES_REVIEW", "0")


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    r = tmp_path / "fixture"
    r.mkdir()
    _git(r, "init", "-q", "-b", "main")
    _write(r, "lib/tools.py", "def compute_totals(x):\n    return x\n\n\ndef keep_this():\n    return 1\n")
    _write(r, "docs/guide.md", "Call compute_totals to sum.\nUse --legacy-mode for old data.\nSee lib/old_helper.py.\n")
    _write(r, "docs/other.md", "Nothing here names anything removed.\nkeep_this is fine.\n")
    _write(r, "lib/old_helper.py", "X = 1\n")
    _write(r, "src/notes.py", "# compute_totals was the old entry point\nvalue = 1\n")
    _git(r, "add", "-A")
    _git(r, "commit", "-qm", "base")
    _git(r, "checkout", "-q", "-b", "feat/x")
    return r


def _run(repo: Path, monkeypatch: pytest.MonkeyPatch, base: str | None = None) -> str:
    monkeypatch.chdir(repo)
    lines = cli.run(base, str(repo))
    return "\n".join(lines)


def _remove_function(repo: Path) -> None:
    _write(repo, "lib/tools.py", "def keep_this():\n    return 1\n")
    _git(repo, "commit", "-qam", "drop compute_totals")


def test_removed_function_still_named_in_a_doc_is_found(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _remove_function(repo)
    out = _run(repo, monkeypatch)
    assert "docs/guide.md:1  compute_totals" in out
    assert "src/notes.py:1  compute_totals" in out


def test_unrelated_doc_is_not_found(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _remove_function(repo)
    out = _run(repo, monkeypatch)
    assert "docs/other.md" not in out


def test_name_still_live_in_code_is_not_reported(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _write(repo, "lib/tools.py", "def keep_this():\n    return compute_totals(1)\n")
    _git(repo, "commit", "-qam", "drop def, keep a caller")
    assert "compute_totals" not in _run(repo, monkeypatch)


def test_name_moved_to_another_file_is_not_reported(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _write(repo, "lib/tools.py", "def keep_this():\n    return 1\n")
    _write(repo, "lib/more.py", "def compute_totals(x):\n    return x\n")
    _git(repo, "add", "-A")
    _git(repo, "commit", "-qm", "move")
    assert "compute_totals" not in _run(repo, monkeypatch)


def test_removed_flag_and_deleted_path_are_found(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _write(repo, "lib/flags.sh", "usage() { echo '--legacy-mode'; }\n")
    _git(repo, "add", "-A")
    _git(repo, "commit", "-qm", "flag lands")
    _git(repo, "checkout", "-q", "-B", "main")
    _git(repo, "checkout", "-q", "-b", "feat/y")
    _write(repo, "lib/flags.sh", "usage() { echo 'none'; }\n")
    _git(repo, "rm", "-q", "lib/old_helper.py")
    _git(repo, "add", "-A")
    _git(repo, "commit", "-qm", "drop flag and helper")
    out = _run(repo, monkeypatch)
    assert "docs/guide.md:3  lib/old_helper.py" in out
    assert "docs/guide.md:2  --legacy-mode" in out


def test_renamed_file_old_path_is_found(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _git(repo, "mv", "lib/old_helper.py", "lib/new_helper.py")
    _git(repo, "commit", "-qm", "rename")
    assert "docs/guide.md:3  lib/old_helper.py" in _run(repo, monkeypatch)


def test_cap_prints_count_of_the_rest(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _write(repo, "docs/many.md", "".join(f"mentions compute_totals {i}\n" for i in range(30)))
    _git(repo, "add", "-A")
    _git(repo, "commit", "-qm", "docs")
    _git(repo, "checkout", "-q", "-B", "main")
    _git(repo, "checkout", "-q", "-b", "feat/z")
    _remove_function(repo)
    out = _run(repo, monkeypatch)
    listed = [line for line in out.splitlines() if line.startswith("  ") and "compute_totals" in line]
    assert len(listed) == cli.MAX_MENTION_LINES
    assert "... and 12 more not shown" in out


def test_checklist_is_five_lines_or_fewer(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    out = _run(repo, monkeypatch).splitlines()
    start = out.index("tidy checklist:")
    assert 1 <= len(out[start + 1 :]) <= 5


def test_ledger_row_has_time_repository_branch_and_head(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _run(repo, monkeypatch)
    rows = [json.loads(line) for line in cli.ledger_path().read_text(encoding="utf-8").splitlines()]
    assert len(rows) == 1
    head = subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    assert rows[0]["repository"] == str(repo.resolve())
    assert rows[0]["branch"] == "feat/x"
    assert rows[0]["head"] == head
    assert rows[0]["ts"]
    _run(repo, monkeypatch)
    assert len(cli.ledger_path().read_text(encoding="utf-8").splitlines()) == 2


def test_ledger_rotates_at_the_cap(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    path = cli.ledger_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("x" * (1024 * 1024), encoding="utf-8")
    _run(repo, monkeypatch)
    assert path.with_name(path.name + ".1").exists()
    assert len(path.read_text(encoding="utf-8").splitlines()) == 1


def test_not_a_repository_exits_zero_and_still_writes_the_row(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    plain = tmp_path / "plain"
    plain.mkdir()
    monkeypatch.chdir(plain)
    cli.main(["run"])
    assert "not a git repository" in capsys.readouterr().out
    assert len(cli.ledger_path().read_text(encoding="utf-8").splitlines()) == 1


def test_module_entry_exits_zero_outside_a_repository(tmp_path: Path) -> None:
    root = Path(__file__).resolve().parents[2]
    env = {
        "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
        "PYTHONPATH": str(root),
        "XDG_STATE_HOME": str(tmp_path / "state"),
        "GIT_CEILING_DIRECTORIES": str(tmp_path),
    }
    done = subprocess.run(
        ["python3", "-m", "borg_core.chores.cli", "run"], cwd=tmp_path, env=env, capture_output=True, text=True
    )
    assert done.returncode == 0
    assert "tidy checklist" in done.stdout


def test_internal_failure_prints_one_line_exits_zero_and_still_writes_the_row(
    repo: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    def boom(*_a: object, **_k: object) -> list[scan.Mention]:
        raise RuntimeError("grep exploded")

    monkeypatch.setattr(scan, "mentions", boom)
    _remove_function(repo)
    monkeypatch.chdir(repo)
    cli.main(["run"])
    out = capsys.readouterr().out
    assert "stale-mention scan failed (RuntimeError: grep exploded)" in out
    assert "tidy checklist" in out
    assert len(cli.ledger_path().read_text(encoding="utf-8").splitlines()) == 1


def test_unwritable_ledger_is_reported_not_fatal(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(cli, "ledger_path", lambda: repo / "docs" / "guide.md" / "nope" / "x.jsonl")
    assert "could not write the ledger row" in _run(repo, monkeypatch)


def test_missing_base_is_one_line(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    out = _run(repo, monkeypatch, base="no-such-ref")
    assert "no merge base with no-such-ref" in out
    assert "tidy checklist:" in out


def test_runs_in_a_few_seconds(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _remove_function(repo)
    start = time.perf_counter()
    _run(repo, monkeypatch)
    assert time.perf_counter() - start < 5


def test_a_mention_in_a_changelog_does_not_clear_the_candidate(repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _git(repo, "checkout", "-q", "main")
    _write(repo, "CHANGELOG.md", "- compute_totals was added\n")
    _write(repo, "notes/old.md", "compute_totals again\n")
    _git(repo, "add", "-A")
    _git(repo, "commit", "-qm", "notes")
    _git(repo, "checkout", "-q", "feat/x")
    _git(repo, "rebase", "-q", "main")
    _remove_function(repo)
    out = _run(repo, monkeypatch)
    assert "docs/guide.md:1  compute_totals" in out


def test_dash_c_points_the_chore_at_another_repository(
    repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    _remove_function(repo)
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    monkeypatch.chdir(elsewhere)
    cli.main(["run", "-C", str(repo)])
    out = capsys.readouterr().out
    assert "docs/guide.md:1  compute_totals" in out
    row = json.loads(cli.ledger_path().read_text(encoding="utf-8").splitlines()[-1])
    assert row["repository"] == str(repo.resolve())


def test_an_unknown_option_is_named_and_the_chore_still_runs(
    repo: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.chdir(repo)
    cli.main(["run", "--cwd", str(repo)])
    out = capsys.readouterr().out
    assert "unknown option --cwd" in out
    assert "tidy checklist:" in out
    assert len(cli.ledger_path().read_text(encoding="utf-8").splitlines()) == 1


def test_parse_args_reads_base_and_directory() -> None:
    assert cli.parse_args(["run", "--base", "origin/dev", "-C", "/w/p"]) == ("origin/dev", "/w/p", [])
    assert cli.parse_args(["run", "-C"])[2] == ["chores: -C needs a value; ignored"]
