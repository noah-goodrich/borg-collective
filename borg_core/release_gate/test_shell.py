"""The git layer against a throwaway repository: facts out, named GateErrors on every failure."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

from borg_core.release_gate import core, shell

BUILD = '_b "$HOOKS_SRC/bash-guard.sh" "$HOOKS_DST/bash-guard.sh" 0\n_l "$LIB_SRC/x.sh"\n'


def _git(root: Path, *args: str) -> None:
    ident = ["-c", "user.email=t@t", "-c", "user.name=t", "-c", "commit.gpgsign=false"]
    subprocess.run(["git", "-C", str(root), *ident, *args], check=True, capture_output=True)


def _write(root: Path, rel: str, text: str) -> None:
    (root / rel).parent.mkdir(parents=True, exist_ok=True)
    (root / rel).write_text(text)


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    _git(tmp_path, "init", "-q", "-b", "main")
    _write(tmp_path, "scripts/build-plugin.sh", BUILD)
    _write(tmp_path, "VERSION", "0.9.14\n")
    _write(tmp_path, "hooks/bash-guard.sh", "a\n")
    _write(tmp_path, "skills/x/SKILL.md", "a\n")
    _git(tmp_path, "add", "-A")
    _git(tmp_path, "commit", "-q", "-m", "base")
    _git(tmp_path, "tag", "v0.9.14")
    _git(tmp_path, "checkout", "-q", "-b", "pr")
    return tmp_path


def test_repo_root_is_the_release_gate_root_variable(monkeypatch, tmp_path):
    monkeypatch.setenv("RELEASE_GATE_ROOT", str(tmp_path))
    assert shell.repo_root() == tmp_path


def test_plugin_paths_from_the_working_tree_and_from_a_ref(repo):
    assert "hooks/bash-guard.sh" in shell.plugin_paths(repo)
    assert "hooks/bash-guard.sh" in shell.plugin_paths(repo, "main")


def test_plugin_paths_missing_script_and_bad_ref_fail_closed(repo):
    with pytest.raises(core.GateError, match=r"derive plugin paths: .*could not read nope:scripts/build-plugin.sh"):
        shell.plugin_paths(repo, "nope")
    (repo / "scripts/build-plugin.sh").unlink()
    with pytest.raises(core.GateError, match="build-plugin.sh is missing"):
        shell.plugin_paths(repo)


def test_a_non_utf8_build_script_is_a_named_gate_error(repo):
    (repo / "scripts/build-plugin.sh").write_bytes(b"\xff\xfe not utf-8")
    with pytest.raises(core.GateError, match="derive plugin paths: could not read .*build-plugin.sh"):
        shell.plugin_paths(repo)


@pytest.mark.skipif(os.geteuid() == 0, reason="root reads any file")
def test_an_unreadable_build_script_is_a_named_gate_error(repo):
    (repo / "scripts/build-plugin.sh").chmod(0)
    with pytest.raises(core.GateError, match="derive plugin paths: could not read .*build-plugin.sh"):
        shell.plugin_paths(repo)


def test_diff_names_and_skill_manifest_lookup(repo):
    _write(repo, "hooks/bash-guard.sh", "b\n")
    _write(repo, "skills/x/references/deep.md", "b\n")
    _write(repo, "skills/draft/notes.md", "b\n")
    _git(repo, "add", "-A")
    _git(repo, "commit", "-q", "-m", "change")
    raw = shell.diff_names(repo, "main", "pr", shell.plugin_paths(repo))
    assert sorted(raw) == ["hooks/bash-guard.sh", "skills/draft/notes.md", "skills/x/references/deep.md"]
    names = shell.skills_with_manifest(repo, "main", "pr", raw)
    assert names == {"x"}
    assert core.classify_changed(raw, names) == ["hooks/bash-guard.sh", "skills/x/references/deep.md"]


def test_a_deleted_skill_still_counts_through_the_base(repo):
    _git(repo, "rm", "-q", "-r", "skills/x")
    _git(repo, "commit", "-q", "-m", "delete")
    raw = shell.diff_names(repo, "main", "pr", shell.plugin_paths(repo))
    assert raw == ["skills/x/SKILL.md"]
    assert shell.skills_with_manifest(repo, "main", "pr", raw) == {"x"}


def test_diff_with_an_unreachable_base_fails_closed(repo):
    with pytest.raises(core.GateError, match="could not diff deadbeef...pr"):
        shell.diff_names(repo, "deadbeef", "pr", ["hooks/bash-guard.sh"])


def test_read_version_and_tags(repo):
    assert shell.read_version(repo, "main") == "0.9.14\n"
    assert shell.version_tags(repo) == ["v0.9.14"]
    with pytest.raises(core.GateError, match="could not read VERSION at nope"):
        shell.read_version(repo, "nope")


def test_version_tags_failure_fails_closed(tmp_path):
    with pytest.raises(core.GateError, match="could not list tags"):
        shell.version_tags(tmp_path / "not-a-repo")


def test_a_moved_reference_file_reports_both_paths(repo):
    _write(repo, "skills/x/references/a.md", "same text\n" * 20)
    _git(repo, "add", "-A")
    _git(repo, "commit", "-q", "-m", "ref")
    _git(repo, "checkout", "-q", "-b", "pr2")
    (repo / "skills/archive").mkdir()
    _git(repo, "mv", "skills/x/references/a.md", "skills/archive/a.md")
    _git(repo, "commit", "-q", "-m", "archive")
    raw = shell.diff_names(repo, "pr", "pr2", shell.plugin_paths(repo))
    assert sorted(raw) == ["skills/archive/a.md", "skills/x/references/a.md"]
    assert core.classify_changed(raw, shell.skills_with_manifest(repo, "pr", "pr2", raw)) == [
        "skills/x/references/a.md"
    ]


def test_retiring_a_whole_skill_by_rename_is_still_a_change(repo):
    _git(repo, "mv", "skills/x", "skills/_retired_x")
    _git(repo, "commit", "-q", "-m", "retire")
    raw = shell.diff_names(repo, "main", "pr", shell.plugin_paths(repo))
    assert "skills/x/SKILL.md" in raw


def test_repo_root_never_falls_back_to_the_working_directory(monkeypatch, repo):
    monkeypatch.delenv("RELEASE_GATE_ROOT", raising=False)
    monkeypatch.chdir(repo)
    with pytest.raises(core.GateError, match="RELEASE_GATE_ROOT"):
        shell.repo_root()


def test_a_missing_git_binary_is_a_named_gate_error(monkeypatch, repo):
    monkeypatch.setenv("PATH", str(repo / "no-such-dir"))
    with pytest.raises(core.GateError, match="git tag: could not run git"):
        shell.version_tags(repo)


def test_non_utf8_git_output_is_a_named_gate_error(monkeypatch, repo):
    def undecodable(*args, **kwargs):
        raise UnicodeDecodeError("utf-8", b"\xff", 0, 1, "invalid start byte")

    monkeypatch.setattr(shell.subprocess, "run", undecodable)
    with pytest.raises(core.GateError, match="git diff: output is not UTF-8"):
        shell.diff_names(repo, "main", "pr", ["hooks/bash-guard.sh"])


def _failing_git(monkeypatch, fail_on: str):
    real = subprocess.run

    def run(cmd, *args, **kwargs):
        if fail_on in cmd:
            return subprocess.CompletedProcess(cmd, 128, stdout="", stderr="fatal: boom")
        return real(cmd, *args, **kwargs)

    monkeypatch.setattr(shell.subprocess, "run", run)


def test_a_git_error_while_looking_up_a_manifest_is_a_named_gate_error(monkeypatch, repo):
    _failing_git(monkeypatch, "ls-tree")
    with pytest.raises(core.GateError, match="could not list skills/ at"):
        shell.skills_with_manifest(repo, "main", "pr", ["skills/x/SKILL.md"])


def test_a_bad_ref_in_the_manifest_lookup_is_a_named_gate_error(repo):
    with pytest.raises(core.GateError, match="could not list skills/ at nope"):
        shell.skills_with_manifest(repo, "main", "nope", ["skills/x/SKILL.md"])


def test_the_manifest_lookup_is_one_git_call_per_ref(monkeypatch, repo):
    calls: list[list[str]] = []
    real = subprocess.run

    def run(cmd, *args, **kwargs):
        calls.append(cmd)
        return real(cmd, *args, **kwargs)

    monkeypatch.setattr(shell.subprocess, "run", run)
    paths = [f"skills/s{i}/SKILL.md" for i in range(5)]
    assert shell.skills_with_manifest(repo, "main", "pr", paths) == set()
    assert len(calls) == 2


def test_git_output_is_decoded_as_utf_8_whatever_the_locale(monkeypatch, repo):
    seen: dict[str, object] = {}
    real = subprocess.run

    def run(cmd, *args, **kwargs):
        seen.update(kwargs)
        return real(cmd, *args, **kwargs)

    monkeypatch.setattr(shell.subprocess, "run", run)
    shell.version_tags(repo)
    assert seen.get("encoding") == "utf-8"
