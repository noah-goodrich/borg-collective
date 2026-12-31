"""Oracles for the census gate's entry point: streams, exit codes, and the root it is run against."""

from __future__ import annotations

import runpy
import sys
from pathlib import Path

import pytest

from borg_core.census import cli

REPO_ROOT = Path(__file__).resolve().parents[2]

TABLE_HEAD = "| Store | Kind | Reader |\n|---|---|---|\n"


def _tree(root: Path, *, code="", census_rows="", reader_body=None) -> Path:
    (root / "lib").mkdir(parents=True, exist_ok=True)
    (root / "docs").mkdir(parents=True, exist_ok=True)
    (root / "lib" / "reader.sh").write_text(code if reader_body is None else reader_body, encoding="utf-8")
    (root / "docs" / "state-census.md").write_text(TABLE_HEAD + census_rows, encoding="utf-8")
    return root


def _run(*argv: str) -> int:
    with pytest.raises(SystemExit) as exc:
        cli.main(list(argv))
    return int(exc.value.code or 0)


def test_a_clean_tree_passes_on_stdout_only(tmp_path, capsys):
    _tree(tmp_path, code="read .borg/widgets\n", census_rows="| `.borg/widgets` | runtime | lib/reader.sh |\n")
    assert _run(str(tmp_path)) == 0
    captured = capsys.readouterr()
    assert captured.out == "census: 1 declared, 0 violations\n"
    assert captured.err == ""


def test_an_empty_tree_passes_with_zero_declared(tmp_path, capsys):
    _tree(tmp_path)
    assert _run(str(tmp_path)) == 0
    assert capsys.readouterr().out == "census: 0 declared, 0 violations\n"


def test_an_undeclared_reference_fails_on_stderr_only(tmp_path, capsys):
    _tree(tmp_path, code="read .borg/rogue\n")
    assert _run(str(tmp_path)) == 1
    captured = capsys.readouterr()
    assert captured.out == ""
    lines = captured.err.splitlines()
    assert len(lines) == 2
    assert lines[0].startswith("census: .borg/rogue:")
    assert lines[1] == "census: 1 violation(s)"


def test_a_declared_but_unreferenced_store_is_a_violation(tmp_path, capsys):
    _tree(tmp_path, census_rows="| `.borg/ghost` | runtime | lib/reader.sh |\n")
    assert _run(str(tmp_path)) == 1
    err = capsys.readouterr().err
    assert "census: .borg/ghost: declared in the census but referenced nowhere" in err
    assert err.splitlines()[-1] == "census: 1 violation(s)"


def test_a_reader_that_does_not_mention_its_store_is_a_violation(tmp_path, capsys):
    _tree(
        tmp_path,
        code="read .borg/widgets\n",
        reader_body="nothing to see\n",
        census_rows="| `.borg/widgets` | runtime | lib/reader.sh |\n",
    )
    (tmp_path / "CLAUDE.md").write_text("mentions .borg/widgets\n", encoding="utf-8")
    assert _run(str(tmp_path)) == 1
    assert "census: .borg/widgets" in capsys.readouterr().err


def test_every_violation_gets_its_own_line_and_the_count_matches(tmp_path, capsys):
    _tree(tmp_path, code="read .borg/one\nread .borg/two\n")
    assert _run(str(tmp_path)) == 1
    lines = capsys.readouterr().err.splitlines()
    assert [ln.split(":")[1].strip() for ln in lines[:2]] == [".borg/one", ".borg/two"]
    assert lines[2] == "census: 2 violation(s)"


def test_the_root_defaults_to_the_working_directory(tmp_path, capsys, monkeypatch):
    _tree(tmp_path, code="read .borg/rogue\n")
    monkeypatch.chdir(tmp_path)
    assert _run() == 1
    assert ".borg/rogue" in capsys.readouterr().err


def test_with_no_argv_it_reads_the_process_arguments(tmp_path, capsys, monkeypatch):
    _tree(tmp_path)
    monkeypatch.setattr(sys, "argv", ["census", str(tmp_path)])
    with pytest.raises(SystemExit) as exc:
        cli.main()
    assert exc.value.code == 0
    assert capsys.readouterr().out == "census: 0 declared, 0 violations\n"


def test_a_missing_census_file_means_nothing_is_declared(tmp_path, capsys):
    (tmp_path / "lib").mkdir()
    (tmp_path / "lib" / "reader.sh").write_text("read .borg/rogue\n", encoding="utf-8")
    assert _run(str(tmp_path)) == 1
    assert ".borg/rogue" in capsys.readouterr().err


@pytest.mark.filterwarnings("ignore::RuntimeWarning")
def test_the_module_entry_point_gates_this_repository(monkeypatch, capsys):
    monkeypatch.setattr(sys, "argv", ["census", str(REPO_ROOT)])
    with pytest.raises(SystemExit) as exc:
        runpy.run_module("borg_core.census.cli", run_name="__main__")
    assert exc.value.code == 0
    assert capsys.readouterr().out.endswith(", 0 violations\n")
