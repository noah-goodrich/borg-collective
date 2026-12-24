"""Oracles for the extension CLI: the survey report and the `check` verdict, on a sandboxed machine."""

from __future__ import annotations

import json
import runpy
import sys
from pathlib import Path

import pytest

from borg_core.extensions import cli

REPO_ROOT = Path(__file__).resolve().parents[2]


def _prefer(name: str, instead: str, requires: str | None) -> str:
    lines = [f"- Prefer-tool: `{name}`", f"- Instead-of: `{instead}`"]
    if requires is not None:
        lines.append(f"- Requires: {requires}")
    return "\n".join(lines) + "\n\nDelegate it.\n"


@pytest.fixture(name="box")
def _box(tmp_path, monkeypatch):
    """A private HOME, config dir and repository root; returns a writer for either layer."""
    home = tmp_path / "home"
    home.mkdir()
    machine = tmp_path / "config" / "borg"
    repo = tmp_path / "repo"
    (repo / ".git").mkdir(parents=True)
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path / "config"))
    monkeypatch.setenv("BORG_DIR", str(machine))
    monkeypatch.setenv("PATH", f"{tmp_path / 'bin'}:/usr/bin:/bin")
    monkeypatch.chdir(repo)

    class Box:
        repo_dir = repo

        @staticmethod
        def write(layer: str, name: str, text: str) -> None:
            base = machine / "extensions" if layer == "machine" else repo / ".borg"
            path = base / "agent-extensions" / name / "brief.md"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")

    return Box


def _survey(*extra):
    return cli.main(["survey", *extra])


def test_an_empty_machine_says_so(box, capsys):
    assert _survey() == 0
    assert capsys.readouterr().out == ("no prefer-tool extensions on this machine or in this repository\n")


def test_an_empty_machine_is_an_empty_json_list(box, capsys):
    assert _survey("--json") == 0
    assert json.loads(capsys.readouterr().out) == {"extensions": []}


def test_a_live_preference_is_marked_ok(box, capsys):
    box.write("machine", "alpha", _prefer("pr-tool", "gh pr create", "command:sh"))
    assert _survey() == 0
    out = capsys.readouterr().out.splitlines()
    assert out == ["[ok] alpha/brief (machine) prefer 'pr-tool'", "        instead of: gh pr create"]


def test_a_dead_preference_names_the_unmet_requirement(box, capsys):
    box.write("machine", "alpha", _prefer("pr-tool", "gh pr create", "command:no-such-binary-xyz"))
    _survey()
    assert capsys.readouterr().out.splitlines() == [
        "[DEAD] alpha/brief (machine) prefer 'pr-tool'",
        "        instead of: gh pr create",
        "        requirement NOT satisfied: command:no-such-binary-xyz -- falling back to the default",
    ]


def test_a_preference_without_requires_is_unprobed_not_live(box, capsys):
    box.write("machine", "alpha", _prefer("pr-tool", "gh pr create", None))
    _survey()
    assert capsys.readouterr().out.splitlines() == [
        "[UNPROBED] alpha/brief (machine) prefer 'pr-tool'",
        "        instead of: gh pr create",
        "        declares no `- Requires:` line, so its absence cannot be checked",
    ]


def test_a_preference_with_no_instead_of_prints_no_instead_line(box, capsys):
    box.write("machine", "alpha", "- Prefer-tool: `pr-tool`\n- Requires: command:sh\n\nbody\n")
    _survey()
    assert capsys.readouterr().out == "[ok] alpha/brief (machine) prefer 'pr-tool'\n"


def test_both_layers_asserting_the_same_key_is_flagged_and_the_machine_wins(box, capsys):
    box.write("machine", "alpha", _prefer("machine-tool", "gh pr create", "command:sh"))
    box.write("repository", "alpha", _prefer("repo-tool", "gh pr create", "command:sh"))
    _survey()
    out = capsys.readouterr().out.splitlines()
    assert out[0] == "[ok] alpha/brief (machine) prefer 'machine-tool'"
    assert out[-1] == "        both layers assert the same key; the machine layer wins for prefer-tool"


def test_a_repository_only_preference_is_attributed_to_the_repository(box, capsys):
    box.write("repository", "beta", _prefer("repo-tool", "make", "command:sh"))
    _survey()
    assert capsys.readouterr().out.startswith("[ok] beta/brief (repository) prefer 'repo-tool'")


def test_a_prose_only_extension_is_not_listed(box, capsys):
    box.write("machine", "alpha", "Just some prose guidance.\n")
    _survey()
    assert capsys.readouterr().out.startswith("no prefer-tool extensions")


def test_json_survey_carries_every_field_of_every_row(box, capsys):
    box.write("machine", "alpha", _prefer("pr-tool", "gh pr create", "command:sh"))
    box.write("repository", "beta", _prefer("other", "make", None))
    assert _survey("--json") == 0
    rows = json.loads(capsys.readouterr().out)["extensions"]
    assert [(r["name"], r["layer"], r["status"], r["conflicted"]) for r in rows] == [
        ("alpha", "machine", "live", False),
        ("beta", "repository", "unprobed", False),
    ]
    first = rows[0]
    assert first["prefer"] == "pr-tool" and first["instead_of"] == "gh pr create"
    assert first["requires"] == "command:sh" and first["kind"] == "agent-extensions"
    assert first["hook"] == "brief" and first["path"].endswith("agent-extensions/alpha/brief.md")


def test_repository_flag_selects_the_repository_layer(box, capsys, tmp_path):
    other = tmp_path / "other"
    (other / ".git").mkdir(parents=True)
    path = other / ".borg" / "agent-extensions" / "gamma" / "brief.md"
    path.parent.mkdir(parents=True)
    path.write_text(_prefer("x", "make", "command:sh"), encoding="utf-8")
    _survey("--repository", str(other))
    assert capsys.readouterr().out.startswith("[ok] gamma/brief (repository)")


# ── check ───────────────────────────────────────────────────────────────────────────────────────


def test_check_prints_the_row_and_exits_0_when_a_live_preference_matches(box, capsys):
    box.write("machine", "alpha", _prefer("pr-tool", "gh pr create", "command:sh"))
    assert cli.main(["check", "gh pr create --title x"]) == 0
    row = json.loads(capsys.readouterr().out)
    assert (row["name"], row["prefer"], row["status"]) == ("alpha", "pr-tool", "live")


def test_check_exits_1_silently_when_nothing_matches(box, capsys):
    box.write("machine", "alpha", _prefer("pr-tool", "gh pr create", "command:sh"))
    assert cli.main(["check", "git status"]) == 1
    assert capsys.readouterr().out == ""


def test_check_ignores_a_dead_preference(box, capsys):
    box.write("machine", "alpha", _prefer("pr-tool", "gh pr create", "command:no-such-binary-xyz"))
    assert cli.main(["check", "gh pr create"]) == 1
    assert capsys.readouterr().out == ""


def test_check_ignores_an_unprobed_preference(box):
    box.write("machine", "alpha", _prefer("pr-tool", "gh pr create", None))
    assert cli.main(["check", "gh pr create"]) == 1


def test_check_ignores_a_live_preference_with_no_instead_of(box):
    box.write("machine", "alpha", "- Prefer-tool: `t`\n- Requires: command:sh\n")
    assert cli.main(["check", "anything at all"]) == 1


def test_check_skips_a_non_matching_row_and_finds_a_later_one(box, capsys):
    box.write("machine", "alpha", _prefer("a-tool", "make build", "command:sh"))
    box.write("machine", "beta", _prefer("b-tool", "gh pr create", "command:sh"))
    assert cli.main(["check", "gh pr create"]) == 0
    assert json.loads(capsys.readouterr().out)["name"] == "beta"


def test_check_without_a_command_is_a_usage_error(box, capsys):
    with pytest.raises(SystemExit) as exc:
        cli.main(["check"])
    assert exc.value.code == 2
    assert "check requires a command" in capsys.readouterr().err


def test_an_unknown_verb_is_a_usage_error(box):
    with pytest.raises(SystemExit) as exc:
        cli.main(["frobnicate"])
    assert exc.value.code == 2


def test_a_closed_pipe_exits_0(box, monkeypatch):
    def broken(*_args, **_kwargs):
        raise BrokenPipeError

    monkeypatch.setattr(cli.shell, "survey", broken)
    assert _survey() == 0
    assert cli.main(["check", "x"]) == 0


@pytest.mark.filterwarnings("ignore::RuntimeWarning")
def test_the_module_entry_point_propagates_the_exit_code(box, monkeypatch, capsys):
    monkeypatch.setattr(sys, "argv", ["ext", "check", "gh pr create"])
    with pytest.raises(SystemExit) as exc:
        runpy.run_module("borg_core.extensions.cli", run_name="__main__")
    assert exc.value.code == 1
    assert capsys.readouterr().out == ""
