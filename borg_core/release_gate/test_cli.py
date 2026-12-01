"""The CLI wiring, with the git layer stubbed. Real-repository cases live in tests/release_gate.bats."""

from __future__ import annotations

from pathlib import Path

import pytest

from borg_core.release_gate import cli, core, shell


@pytest.fixture
def stub(monkeypatch):
    """A fake repository: the changed files, VERSION per ref, and the tag list."""
    state = {"changed": ["hooks/a.sh"], "versions": {"head": "0.9.15", "base": "0.9.14"}, "tags": ["v0.9.14"]}
    monkeypatch.setattr(shell, "repo_root", lambda: Path("/nowhere"))
    monkeypatch.setattr(shell, "plugin_paths", lambda root, ref="": ["hooks/a.sh"])
    monkeypatch.setattr(shell, "diff_names", lambda root, base, head, specs: state["changed"])
    monkeypatch.setattr(shell, "skills_with_manifest", lambda root, base, head, paths: set())
    monkeypatch.setattr(shell, "read_version", lambda root, ref: state["versions"][ref])
    monkeypatch.setattr(shell, "version_tags", lambda root: state["tags"])
    return state


@pytest.mark.parametrize(
    "argv",
    [
        [],
        ["bogus"],
        ["check"],
        ["check", "main"],
        ["check", "", "head"],
        ["check", "base", ""],
        ["check", "", ""],
        ["check", "--output=x", "head"],
        ["check", "base", "-h"],
        ["paths", "extra"],
        ["check", "base", "head", "", "extra"],
    ],
)
def test_usage_exits_2(capsys, argv):
    assert cli.main(argv) == 2
    assert "usage:" in capsys.readouterr().err


def test_check_pass_prints_on_stdout(stub, capsys):
    assert cli.main(["check", "base", "head", ""]) == 0
    captured = capsys.readouterr()
    assert "not tagged yet. OK." in captured.out
    assert captured.err == ""


def test_check_failure_prints_on_stderr_and_exits_1(stub, capsys):
    stub["versions"]["head"] = "0.9.14"
    assert cli.main(["check", "base", "head"]) == 1
    captured = capsys.readouterr()
    assert captured.out == ""
    assert "not greater than base VERSION 0.9.14" in captured.err


def test_check_without_labels_argument_is_empty_labels(stub, capsys):
    stub["versions"]["head"] = "0.9.14"
    assert cli.main(["check", "base", "head"]) == 1
    assert cli.main(["check", "base", "head", "unreleased"]) == 0
    capsys.readouterr()


def test_gate_error_is_named_and_fails_closed(stub, capsys):
    stub["tags"] = []
    assert cli.main(["check", "base", "head"]) == 1
    assert capsys.readouterr().err.startswith("release-gate FAILED: no v* tags in this clone")


def test_paths_prints_the_list(stub, capsys):
    assert cli.main(["paths"]) == 0
    assert capsys.readouterr().out == "hooks/a.sh\n"


def test_paths_failure_exits_1(monkeypatch, capsys):
    def fail(root, ref=""):
        raise core.GateError("derive plugin paths: nope.")

    monkeypatch.setattr(shell, "repo_root", lambda: Path("/nowhere"))
    monkeypatch.setattr(shell, "plugin_paths", fail)
    assert cli.main(["paths"]) == 1
    assert "release-gate FAILED: derive plugin paths: nope." in capsys.readouterr().err
