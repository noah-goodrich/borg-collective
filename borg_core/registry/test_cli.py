"""Tests for borg_core.registry.cli — the dispatch layer (add/rm argument handling, exit codes).

Mirrors the parity contract pinned in tests/cli_contract.bats: `borg add` exits 0 whenever
registration succeeds, with or without a Claude session (issue #306); real failures, such as
adding a path already held under another name, still exit non-zero.
"""

import os
import subprocess
from pathlib import Path

import pytest

from borg_core.registry import cli, shell


@pytest.fixture()
def isolated_env(tmp_path, monkeypatch):
    monkeypatch.setenv("BORG_DIR", str(tmp_path / "borg-dir"))
    monkeypatch.delenv("XDG_CONFIG_HOME", raising=False)
    monkeypatch.delenv("BORG_REGISTRY", raising=False)
    monkeypatch.delenv("BORG_TMUX_SESSION", raising=False)
    monkeypatch.setattr(Path, "home", lambda: tmp_path)
    monkeypatch.setenv("PATH", "/nonexistent-bin-dir")  # no real tmux on PATH
    return tmp_path


# ── cmd_add ────────────────────────────────────────────────────────────────────


def test_cmd_add_registers_new_repository_keyed_by_basename(isolated_env, capsys):
    proj_dir = isolated_env / "sample-repository"
    proj_dir.mkdir()

    exit_code = cli.cmd_add(str(proj_dir))

    out = capsys.readouterr().out
    assert "Registered: sample-repository" in out
    registry = shell.read_registry()
    assert registry["repositories"]["sample-repository"]["path"] == str(proj_dir)
    assert registry["repositories"]["sample-repository"]["source"] == "cli"
    assert exit_code == 0  # registration succeeded; a missing Claude session is not an error


def test_cmd_add_with_no_path_registers_current_directory(isolated_env, capsys, monkeypatch):
    proj_dir = isolated_env / "cwd-repository"
    proj_dir.mkdir()
    monkeypatch.chdir(proj_dir)

    exit_code = cli.cmd_add(None)

    out = capsys.readouterr().out
    assert "Registered: cwd-repository" in out
    assert exit_code == 0


def test_cmd_add_with_discoverable_session_exits_0_and_prints_latest_session(isolated_env, capsys):
    proj_dir = isolated_env / "has-session"
    proj_dir.mkdir()
    session_dir = shell.claude_project_dir(str(proj_dir))
    session_dir.mkdir(parents=True)
    (session_dir / "abc-123.jsonl").write_text("{}")

    exit_code = cli.cmd_add(str(proj_dir))

    out = capsys.readouterr().out
    assert "Registered: has-session" in out
    assert "Latest session: abc-123" in out
    assert exit_code == 0
    registry = shell.read_registry()
    assert registry["repositories"]["has-session"]["claude_session_id"] == "abc-123"
    # No seed from the transcript mtime: last touched is derived at read time (derive-dont-store S2).
    assert "last_activity" not in registry["repositories"]["has-session"]


def test_cmd_add_upserts_preserving_unrelated_existing_fields(isolated_env, capsys):
    proj_dir = isolated_env / "existing-repository"
    proj_dir.mkdir()
    shell.write_registry({"repositories": {"existing-repository": {"path": "/old", "pinned": True}}})

    cli.cmd_add(str(proj_dir))
    capsys.readouterr()

    registry = shell.read_registry()
    assert registry["repositories"]["existing-repository"]["pinned"] is True
    assert registry["repositories"]["existing-repository"]["path"] == str(proj_dir)


def test_cmd_add_keeps_an_existing_short_tmux_window(isolated_env, capsys):
    proj_dir = isolated_env / "widget-factory"
    proj_dir.mkdir()
    shell.write_registry({"repositories": {"widget-factory": {"path": "/old", "tmux_window": "wf"}}})

    cli.cmd_add(str(proj_dir))
    capsys.readouterr()

    entry = shell.read_registry()["repositories"]["widget-factory"]
    assert entry["tmux_window"] == "wf"
    assert entry["path"] == str(proj_dir)


def test_cmd_add_keeps_the_short_name_even_when_a_long_named_window_is_live(isolated_env, monkeypatch, capsys):
    proj_dir = isolated_env / "widget-factory"
    proj_dir.mkdir()
    shell.write_registry({"repositories": {"widget-factory": {"tmux_window": "wf"}}})
    monkeypatch.setattr(shell, "tmux_window_exists", lambda name: name == "widget-factory")

    cli.cmd_add(str(proj_dir))
    capsys.readouterr()

    assert shell.read_registry()["repositories"]["widget-factory"]["tmux_window"] == "wf"


def test_cmd_add_fresh_and_null_entries_still_take_the_computed_window(isolated_env, monkeypatch, capsys):
    monkeypatch.setattr(shell, "tmux_window_exists", lambda name: True)
    for name, seed in (("fresh-one", None), ("null-one", {"tmux_window": None})):
        proj_dir = isolated_env / name
        proj_dir.mkdir()
        if seed is not None:
            shell.write_registry({"repositories": {name: seed}})
        cli.cmd_add(str(proj_dir))
        capsys.readouterr()
        assert shell.read_registry()["repositories"][name]["tmux_window"] == name


# ── cmd_rm ─────────────────────────────────────────────────────────────────────


def test_cmd_rm_removes_existing_repository(isolated_env, capsys):
    shell.write_registry({"repositories": {"keep-me": {"path": "/tmp/keep"}, "drop-me": {"path": "/tmp/drop"}}})

    exit_code = cli.cmd_rm("drop-me")

    out = capsys.readouterr().out
    assert "Removed: drop-me" in out
    assert exit_code == 0
    registry = shell.read_registry()
    assert "drop-me" not in registry["repositories"]
    assert "keep-me" in registry["repositories"]


def test_cmd_rm_with_no_repository_argument_dies_with_usage(isolated_env):
    shell.write_registry({"repositories": {"keep-me": {"path": "/tmp/keep"}}})

    with pytest.raises(SystemExit) as exc_info:
        cli.cmd_rm(None)

    assert exc_info.value.code == 1
    registry = shell.read_registry()
    assert "keep-me" in registry["repositories"]


def test_cmd_rm_usage_message_matches_contract(isolated_env, capsys):
    with pytest.raises(SystemExit):
        cli.cmd_rm(None)
    err = capsys.readouterr().err
    assert "usage: borg rm" in err


def test_cmd_rm_of_unregistered_repository_dies_cleanly(isolated_env, capsys):
    shell.write_registry({"repositories": {"keep-me": {"path": "/tmp/keep"}}})

    with pytest.raises(SystemExit) as exc_info:
        cli.cmd_rm("ghost-repository")

    assert exc_info.value.code == 1
    err = capsys.readouterr().err
    assert "not in registry" in err
    registry = shell.read_registry()
    assert "keep-me" in registry["repositories"]


# ── main() dispatch ──────────────────────────────────────────────────────────


def test_main_dispatches_add(isolated_env, capsys):
    proj_dir = isolated_env / "via-main"
    proj_dir.mkdir()

    with pytest.raises(SystemExit) as exc_info:
        cli.main(["add", str(proj_dir)])

    assert exc_info.value.code == 0
    out = capsys.readouterr().out
    assert "Registered: via-main" in out


def test_main_dispatches_rm(isolated_env, capsys):
    shell.write_registry({"repositories": {"gone": {"path": "/tmp/gone"}}})

    with pytest.raises(SystemExit) as exc_info:
        cli.main(["rm", "gone"])

    assert exc_info.value.code == 0
    out = capsys.readouterr().out
    assert "Removed: gone" in out


def test_main_requires_a_subcommand(isolated_env):
    with pytest.raises(SystemExit):
        cli.main([])


def test_main_rejects_unknown_command(isolated_env, capsys):
    with pytest.raises(SystemExit) as exc_info:
        cli.main(["frobnicate", "x"])
    assert exc_info.value.code == 1
    err = capsys.readouterr().err
    assert "unknown registry command" in err


def test_main_ignores_extra_positional_arguments_like_zsh_did(isolated_env, capsys):
    # zsh's cmd_add/cmd_rm only ever read $1; a stray trailing token was always silently dropped,
    # not rejected. argparse's default nargs="?" would instead hard-fail on this -- this pins the
    # fix (direct argv indexing) that restores the original permissive behavior.
    proj_dir = isolated_env / "extra-args-ok"
    proj_dir.mkdir()

    with pytest.raises(SystemExit) as exc_info:
        cli.main(["add", str(proj_dir), "some", "extra", "tokens"])

    assert exc_info.value.code == 0  # not an argparse usage error
    out = capsys.readouterr().out
    assert "Registered: extra-args-ok" in out
    registry = shell.read_registry()
    assert "extra-args-ok" in registry["repositories"]


def test_main_treats_dash_prefixed_value_as_literal_data_not_a_flag(isolated_env, capsys, monkeypatch):
    # zsh's cmd_rm has no flag parsing -- "--help" is just a repository name to look up, and the
    # lookup fails normally. argparse would instead intercept --help and print usage text with
    # exit 0; this pins the fix.
    monkeypatch.chdir(isolated_env)

    with pytest.raises(SystemExit) as exc_info:
        cli.main(["rm", "--help"])

    assert exc_info.value.code == 1
    err = capsys.readouterr().err
    assert "repository '--help' not in registry" in err


def test_main_wraps_malformed_registry_in_a_clean_die_not_a_traceback(isolated_env, capsys):
    shell.registry_path().parent.mkdir(parents=True, exist_ok=True)
    shell.registry_path().write_text("{not valid json")

    with pytest.raises(SystemExit) as exc_info:
        cli.main(["rm", "anything"])

    assert exc_info.value.code == 1
    err = capsys.readouterr().err
    assert "not valid JSON" in err


def test_basename_helper_mirrors_zsh_pattern_removal():
    assert cli._basename("/Users/noah/dev/troth") == "troth"
    assert cli._basename("troth") == "troth"
    assert cli._basename("/Users/noah/dev/troth/") == ""


def test_env_path_isolation_marker(isolated_env):
    # Sanity check the fixture itself isolates PATH so tmux lookups can't touch a real session.
    assert os.environ["PATH"] == "/nonexistent-bin-dir"


# ── cmd_backfill_repo ────────────────────────────────────────────────────────
#
# `isolated_env` sets PATH to a nonexistent directory so no real tmux is reachable, which also hides
# `git`. That is right for the `add` tests above -- they assert registration, not identity -- and it
# is why these use their own fixture: backfill's whole job is to resolve a real common dir, and a
# suite that hid `git` from it would pass while proving nothing, the same shape as the reaper default
# that stayed green for three months by never running in production's configuration.


@pytest.fixture()
def git_env(tmp_path, monkeypatch):
    monkeypatch.setenv("BORG_DIR", str(tmp_path / "borg-dir"))
    monkeypatch.delenv("XDG_CONFIG_HOME", raising=False)
    monkeypatch.delenv("BORG_REGISTRY", raising=False)
    return tmp_path


def _repository(root, name):
    directory = root / name
    directory.mkdir(parents=True, exist_ok=True)
    subprocess.run(["git", "init", "-q"], cwd=str(directory), check=True, capture_output=True)
    subprocess.run(
        ["git", "commit", "-q", "--allow-empty", "-m", "root"],
        cwd=str(directory),
        check=True,
        capture_output=True,
    )
    return str(directory)


def _worktree(repository, path, branch):
    subprocess.run(
        ["git", "worktree", "add", "-q", "-b", branch, str(path)],
        cwd=repository,
        check=True,
        capture_output=True,
    )
    return str(path)


def _register(name, path, **extra):
    entry = {"path": path, "source": "cli", "summary": None}
    entry.update(extra)
    shell.registry_merge(name, entry)


def test_backfill_repo_groups_a_worktree_with_its_parent(git_env, capsys):
    repository = _repository(git_env, "sp")
    worktree = _worktree(repository, git_env / "sp-feat", "feat/atlas")
    _register("sp", repository)
    _register("sp-feat", worktree)

    assert cli.cmd_backfill_repo() == 0

    repositories = shell.read_registry()["repositories"]
    assert repositories["sp"]["repo"] == repositories["sp-feat"]["repo"]
    assert repositories["sp"]["repo"] is not None
    assert "filled 2" in capsys.readouterr().out


def test_backfill_repo_is_idempotent_and_never_overwrites_a_set_value(git_env, capsys):
    repository = _repository(git_env, "sp")
    _register("sp", repository)
    _register("pinned", repository, repo="/hand/corrected/.git")

    cli.cmd_backfill_repo()
    first = shell.read_registry()["repositories"]

    cli.cmd_backfill_repo()
    second = shell.read_registry()["repositories"]

    assert first == second
    assert second["pinned"]["repo"] == "/hand/corrected/.git"
    assert "already set" in capsys.readouterr().out


def test_backfill_repo_skips_an_entry_outside_any_git_repository(git_env, capsys):
    plain = git_env / "not-a-repo"
    plain.mkdir()
    _register("plain", str(plain))

    assert cli.cmd_backfill_repo() == 0

    out = capsys.readouterr().out
    assert "skip   plain" in out
    assert "skipped 1" in out
    # Null is not written over null: a no-op must not read as work.
    assert "repo" not in shell.read_registry()["repositories"]["plain"]


def test_backfill_repo_dry_run_reports_without_writing(git_env, capsys):
    repository = _repository(git_env, "sp")
    _register("sp", repository)

    assert cli.cmd_backfill_repo("--dry-run") == 0

    out = capsys.readouterr().out
    assert "would fill 1" in out
    assert "repo" not in shell.read_registry()["repositories"]["sp"]

    cli.cmd_backfill_repo()
    assert shell.read_registry()["repositories"]["sp"]["repo"] is not None


def test_backfill_repo_rejects_an_unknown_option(git_env):
    with pytest.raises(SystemExit):
        cli.cmd_backfill_repo("--force")


def test_main_dispatches_backfill_repo(git_env):
    repository = _repository(git_env, "sp")
    _register("sp", repository)
    with pytest.raises(SystemExit) as exc:
        cli.main(["backfill-repo"])
    assert exc.value.code == 0
    assert shell.read_registry()["repositories"]["sp"]["repo"] is not None


def test_main_rejects_an_unknown_registry_command(git_env, capsys):
    with pytest.raises(SystemExit):
        cli.main(["frobnicate"])
    assert "add, rm, backfill-repo or window-name" in capsys.readouterr().err


def test_cmd_add_records_the_repo_for_a_real_repository(git_env):
    # cmd_add's own expand-phase contract, exercised with a real `git` on PATH.
    repository = _repository(git_env, "sp")
    cli.cmd_add(repository)
    assert shell.read_registry()["repositories"]["sp"]["repo"] is not None


def test_cmd_add_records_a_null_repo_outside_a_repository(git_env):
    plain = git_env / "loose"
    plain.mkdir()
    cli.cmd_add(str(plain))
    entry = shell.read_registry()["repositories"]["loose"]
    assert entry["repo"] is None
    assert "repo" in entry


# ── window-name ────────────────────────────────────────────────────────────────


def _seed(repositories: dict) -> None:
    shell.write_registry({"repositories": repositories})


def _window(repository: str) -> str | None:
    window: str | None = shell.read_registry()["repositories"][repository].get("tmux_window")
    return window


def test_window_name_prints_stored_value_else_repository_name(isolated_env, capsys):
    _seed({"alpha-beta-gamma": {"tmux_window": "abg"}, "widget": {}})
    assert cli.cmd_window_name(["alpha-beta-gamma"]) == 0
    assert cli.cmd_window_name(["widget"]) == 0
    assert capsys.readouterr().out.split() == ["abg", "widget"]


def test_window_name_set_writes_and_prints(isolated_env, capsys):
    _seed({"widget-factory": {"path": "/p"}})
    assert cli.cmd_window_name(["widget-factory", "--set", "wf"]) == 0
    assert capsys.readouterr().out.strip() == "wf"
    entry = shell.read_registry()["repositories"]["widget-factory"]
    assert entry["tmux_window"] == "wf" and entry["path"] == "/p"


@pytest.mark.parametrize("bad, needle", [("a.b", "'.' or ':'"), ("", "empty"), ("taken", "name of repository")])
def test_window_name_set_rejects_with_reason_and_writes_nothing(isolated_env, capsys, bad, needle):
    _seed({"me": {}, "taken": {}})
    with pytest.raises(SystemExit) as exc:
        cli.cmd_window_name(["me", "--set", bad])
    assert exc.value.code == 1
    assert needle in capsys.readouterr().err
    assert _window("me") is None


def test_window_name_set_rejects_session_name_from_environment(isolated_env, monkeypatch, capsys):
    _seed({"me": {}})
    monkeypatch.setenv("BORG_TMUX_SESSION", "work")
    with pytest.raises(SystemExit):
        cli.cmd_window_name(["me", "--set", "work"])
    assert "session name" in capsys.readouterr().err
    assert cli.cmd_window_name(["me", "--set", "borg"]) == 0
    assert _window("me") == "borg"


def test_window_name_derive_writes_for_legacy_and_default_session_is_borg(isolated_env, capsys):
    _seed({"borg-collective": {"tmux_window": "borg-collective"}})
    assert cli.cmd_window_name(["borg-collective", "--derive"]) == 0
    assert capsys.readouterr().out.strip() == "collective"
    assert _window("borg-collective") == "collective"


def test_window_name_derive_leaves_explicit_choice_alone(isolated_env, capsys):
    _seed({"alpha-beta-gamma": {"tmux_window": "custom"}})
    assert cli.cmd_window_name(["alpha-beta-gamma", "--derive"]) == 0
    assert capsys.readouterr().out.strip() == "custom"
    assert _window("alpha-beta-gamma") == "custom"


def test_window_name_unknown_repository_and_bad_args(isolated_env, capsys):
    _seed({"me": {}})
    for argv in (["ghost"], [], ["me", "--bogus"], ["me", "--set"]):
        with pytest.raises(SystemExit) as exc:
            cli.cmd_window_name(argv)
        assert exc.value.code == 1


def test_main_dispatches_window_name(isolated_env, capsys):
    _seed({"me": {}})
    with pytest.raises(SystemExit) as exc:
        cli.main(["window-name", "me", "--set", "m"])
    assert exc.value.code == 0
    assert _window("me") == "m"


# ── ssh-agent (#488) ───────────────────────────────────────────────────────────


def test_ssh_agent_defaults_off_and_set_on_off_round_trips(isolated_env, capsys):
    _seed({"widget": {"path": "/p"}})
    assert cli.cmd_ssh_agent(["widget"]) == 0
    assert cli.cmd_ssh_agent(["widget", "--set", "on"]) == 0
    assert shell.read_registry()["repositories"]["widget"] == {"path": "/p", "ssh_agent": True}
    assert cli.cmd_ssh_agent(["widget"]) == 0
    assert cli.cmd_ssh_agent(["widget", "--set", "off"]) == 0
    assert shell.read_registry()["repositories"]["widget"] == {"path": "/p"}
    assert capsys.readouterr().out.split() == ["off", "on", "on", "off"]


def test_ssh_agent_rejects_unknown_repository_and_bad_args(isolated_env):
    _seed({"me": {}})
    for argv in (["ghost"], [], ["me", "--bogus"], ["me", "--set"], ["me", "--set", "maybe"]):
        with pytest.raises(SystemExit) as exc:
            cli.cmd_ssh_agent(argv)
        assert exc.value.code == 1


def test_main_dispatches_ssh_agent(isolated_env):
    _seed({"me": {}})
    with pytest.raises(SystemExit) as exc:
        cli.main(["ssh-agent", "me", "--set", "on"])
    assert exc.value.code == 0
    assert shell.read_registry()["repositories"]["me"]["ssh_agent"] is True


# ── borg add --name / the path-already-registered check ────────────────────────


def _seed_entry(name, path, **extra):
    shell.registry_merge(name, {"path": str(path), "source": "cli", **extra})


def test_cmd_add_name_overrides_the_basename(isolated_env, capsys):
    proj_dir = isolated_env / "monorepo" / "widget-kit"
    proj_dir.mkdir(parents=True)

    cli.cmd_add(str(proj_dir), "widgets")

    repositories = shell.read_registry()["repositories"]
    assert list(repositories) == ["widgets"]
    assert repositories["widgets"]["path"] == str(proj_dir)
    assert "Registered: widgets" in capsys.readouterr().out


def test_cmd_add_bare_and_path_forms_still_name_by_basename(isolated_env, monkeypatch):
    first = isolated_env / "alpha"
    second = isolated_env / "beta"
    first.mkdir()
    second.mkdir()
    cli.cmd_add(str(first))
    monkeypatch.chdir(second)
    cli.cmd_add(None)
    assert sorted(shell.read_registry()["repositories"]) == ["alpha", "beta"]


def test_cmd_add_without_name_is_a_noop_when_the_path_is_held_under_another_name(isolated_env, capsys):
    proj_dir = isolated_env / "widget-kit"
    proj_dir.mkdir()
    _seed_entry("widgets", proj_dir, tmux_window="wdg")
    before = shell.read_registry()

    exit_code = cli.cmd_add(str(proj_dir))

    out = capsys.readouterr().out
    assert exit_code == 0
    assert "widgets" in out
    assert shell.read_registry() == before


def test_cmd_add_with_a_different_name_refuses_and_names_the_holder(isolated_env, capsys):
    proj_dir = isolated_env / "widget-kit"
    proj_dir.mkdir()
    _seed_entry("widgets", proj_dir)
    before = shell.read_registry()

    with pytest.raises(SystemExit) as raised:
        cli.cmd_add(str(proj_dir), "gadgets")

    assert raised.value.code == 1
    assert "'widgets'" in capsys.readouterr().err
    assert shell.read_registry() == before


def test_cmd_add_with_the_holding_name_keeps_the_update_path(isolated_env, capsys):
    proj_dir = isolated_env / "widget-kit"
    proj_dir.mkdir()
    _seed_entry("widgets", proj_dir, tmux_window="wdg", note="kept")

    cli.cmd_add(str(proj_dir), "widgets")

    entry = shell.read_registry()["repositories"]["widgets"]
    assert entry["tmux_window"] == "wdg"
    assert entry["note"] == "kept"
    assert entry["source"] == "cli"
    assert list(shell.read_registry()["repositories"]) == ["widgets"]


def test_cmd_add_with_either_name_of_an_existing_twin_keeps_the_update_path(isolated_env, capsys):
    # The old bug left one path under two names. --name naming EITHER is an update of that entry,
    # not a refusal, whichever comes first in the registry; a third name is refused naming both.
    proj_dir = isolated_env / "widget-kit"
    proj_dir.mkdir()
    _seed_entry("widgets", proj_dir, tmux_window="wdg")
    _seed_entry("widget-kit", proj_dir, note="twin", source="scan")

    cli.cmd_add(str(proj_dir), "widget-kit")

    repositories = shell.read_registry()["repositories"]
    assert sorted(repositories) == ["widget-kit", "widgets"]
    assert repositories["widget-kit"]["note"] == "twin"
    assert repositories["widget-kit"]["source"] == "cli"
    assert repositories["widgets"]["tmux_window"] == "wdg"

    before = shell.read_registry()
    with pytest.raises(SystemExit) as raised:
        cli.cmd_add(str(proj_dir), "gadgets")
    err = capsys.readouterr().err
    assert raised.value.code == 1
    assert "'widgets'" in err and "'widget-kit'" in err
    assert shell.read_registry() == before


def test_path_check_ignores_a_trailing_slash_in_the_stored_path(isolated_env):
    proj_dir = isolated_env / "widget-kit"
    proj_dir.mkdir()
    _seed_entry("widgets", str(proj_dir) + "/")

    assert cli.cmd_add(str(proj_dir)) == 0
    assert list(shell.read_registry()["repositories"]) == ["widgets"]


def test_path_check_resolves_symlinks_on_the_added_path(isolated_env):
    proj_dir = isolated_env / "widget-kit"
    proj_dir.mkdir()
    link = isolated_env / "shortcut"
    link.symlink_to(proj_dir)
    _seed_entry("widgets", proj_dir)

    with pytest.raises(SystemExit):
        cli.cmd_add(str(link), "gadgets")
    assert list(shell.read_registry()["repositories"]) == ["widgets"]


def test_path_check_resolves_symlinks_in_the_stored_path(isolated_env):
    proj_dir = isolated_env / "widget-kit"
    proj_dir.mkdir()
    link = isolated_env / "shortcut"
    link.symlink_to(proj_dir)
    _seed_entry("widgets", link)

    assert cli.cmd_add(str(proj_dir)) == 0
    assert list(shell.read_registry()["repositories"]) == ["widgets"]


def test_main_parses_name_in_both_spellings_and_rejects_a_bare_flag(isolated_env, capsys):
    first = isolated_env / "one"
    second = isolated_env / "two"
    first.mkdir()
    second.mkdir()
    with pytest.raises(SystemExit):
        cli.main(["add", str(first), "--name", "uno"])
    with pytest.raises(SystemExit):
        cli.main(["add", "--name=dos", str(second)])
    assert sorted(shell.read_registry()["repositories"]) == ["dos", "uno"]

    with pytest.raises(SystemExit) as raised:
        cli.main(["add", str(first), "--name"])
    assert raised.value.code == 1
    assert "--name needs a value" in capsys.readouterr().err


def test_main_add_path_under_other_name_still_exits_nonzero(isolated_env, capsys):
    proj = isolated_env / "proj"
    proj.mkdir()
    with pytest.raises(SystemExit) as ok:
        cli.main(["add", str(proj), "--name", "one"])
    assert ok.value.code == 0

    with pytest.raises(SystemExit) as exc_info:
        cli.main(["add", str(proj), "--name", "two"])

    assert exc_info.value.code == 1
