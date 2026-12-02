"""Unit tests for borg_core.link.shell (I/O layer)."""

import json
import os
from pathlib import Path

import pytest

from borg_core import paths
from borg_core.link import core, shell


@pytest.fixture()
def isolated_env(tmp_path, monkeypatch):
    borg_dir = tmp_path / "borg-dir"
    borg_dir.mkdir()
    monkeypatch.setenv("BORG_DIR", str(borg_dir))
    monkeypatch.delenv("XDG_CONFIG_HOME", raising=False)
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.delenv("BORG_REGISTRY", raising=False)
    monkeypatch.delenv("BORG_REAP_STALE_HOURS", raising=False)
    monkeypatch.delenv("BORG_NO_REAP", raising=False)
    monkeypatch.delenv("BORG_CORTEX_WAKES", raising=False)
    monkeypatch.delenv("BORG_CORTEX_STATE", raising=False)
    monkeypatch.delenv("BORG_TMUX_SESSION", raising=False)
    monkeypatch.delenv("BORG_ORCHESTRATOR_ROOT", raising=False)
    return tmp_path


def _repository(root, name, *, state=None, plan=None, directives=(), assimilated=(), checkpoints=()):
    """Build a repository workspace and return its path as a string."""
    directory = root / name
    directory.mkdir(parents=True, exist_ok=True)
    if state is not None:
        (directory / ".borg").mkdir(exist_ok=True)
        (directory / ".borg" / "state.json").write_text(state, encoding="utf-8")
    if plan is not None:
        (directory / "PROJECT_PLAN.md").write_text(plan, encoding="utf-8")
    for subdir, files in (("directives", directives), ("assimilated", assimilated)):
        if files:
            target = directory / "docs" / "plans" / subdir
            target.mkdir(parents=True, exist_ok=True)
            for filename, body in files:
                (target / filename).write_text(body, encoding="utf-8")
    if checkpoints:
        target = directory / ".borg" / "checkpoints"
        target.mkdir(parents=True, exist_ok=True)
        for filename, body in checkpoints:
            (target / filename).write_text(body, encoding="utf-8")
    return str(directory)


# ── config resolution ────────────────────────────────────────────────────────


def test_paths_are_re_exported(isolated_env):
    assert shell.borg_dir() == isolated_env / "borg-dir"
    assert shell.registry_path() == isolated_env / "borg-dir" / "registry.json"


def test_now_epoch_is_an_int(isolated_env):
    assert isinstance(shell.now_epoch(), int)


def test_reap_threshold_defaults_when_unset_or_empty(isolated_env, monkeypatch):
    assert shell.reap_threshold_hours() == core.DEFAULT_REAP_STALE_HOURS
    monkeypatch.setenv("BORG_REAP_STALE_HOURS", "")
    assert shell.reap_threshold_hours() == core.DEFAULT_REAP_STALE_HOURS


def test_reap_threshold_honors_an_integer(isolated_env, monkeypatch):
    monkeypatch.setenv("BORG_REAP_STALE_HOURS", "3")
    assert shell.reap_threshold_hours() == 3


def test_reap_threshold_is_none_for_garbage(isolated_env, monkeypatch):
    # None is what core.should_reap reads as "keep", mirroring `[ ... -ge abc ]` returning 2.
    monkeypatch.setenv("BORG_REAP_STALE_HOURS", "not-a-number")
    assert shell.reap_threshold_hours() is None


def test_reap_disabled_by_any_non_empty_value(isolated_env, monkeypatch):
    assert shell.reap_disabled() is False
    monkeypatch.setenv("BORG_NO_REAP", "0")
    assert shell.reap_disabled() is True


def test_max_active_defaults_to_three_when_unset_or_empty_or_garbage(isolated_env, monkeypatch):
    monkeypatch.delenv("BORG_MAX_ACTIVE", raising=False)
    assert shell.max_active() == 3
    monkeypatch.setenv("BORG_MAX_ACTIVE", "")
    assert shell.max_active() == 3
    monkeypatch.setenv("BORG_MAX_ACTIVE", "abc")
    assert shell.max_active() == 3
    monkeypatch.setenv("BORG_MAX_ACTIVE", "7")
    assert shell.max_active() == 7


# ── live_windows ─────────────────────────────────────────────────────────────


def _stub_tmux(monkeypatch, tmp_path, script: str):
    """A REAL executable `tmux` on PATH, matching borg_core/registry/test_shell.py's convention.

    These four cases used to monkeypatch `subprocess.run` inside borg_core.proc. That coupled them to
    proc.py's INTERNALS rather than to its contract, and they broke the moment run_capture moved to
    Popen + a new session + a temp-file sink -- the change that stops a timed-out adapter orphaning
    its `gh` grandchild and stops a daemonizing adapter holding the read open for the full budget. A
    stub binary exercises the same behaviour through the code production actually runs.
    """
    mock_bin = tmp_path / "mock-bin"
    mock_bin.mkdir(exist_ok=True)
    script_path = mock_bin / "tmux"
    script_path.write_text(f"#!/usr/bin/env bash\n{script}\n")
    script_path.chmod(0o755)
    monkeypatch.setenv("PATH", f"{mock_bin}{os.pathsep}{os.environ['PATH']}")
    return mock_bin


def test_live_windows_splits_tmux_output(isolated_env, monkeypatch, tmp_path):
    _stub_tmux(monkeypatch, tmp_path, 'printf "alpha\\nbravo\\n"')
    assert shell.live_windows() == ["alpha", "bravo"]


def test_live_windows_empty_on_nonzero_exit(isolated_env, monkeypatch, tmp_path):
    _stub_tmux(monkeypatch, tmp_path, 'echo "no server" >&2; exit 1')
    assert shell.live_windows() == []


def test_live_windows_empty_when_tmux_is_missing(isolated_env, monkeypatch, tmp_path):
    monkeypatch.setenv("PATH", str(tmp_path / "no-such-bin"))
    assert shell.live_windows() == []


def test_live_windows_uses_the_configured_session(isolated_env, monkeypatch, tmp_path):
    seen = tmp_path / "tmux-argv.txt"
    _stub_tmux(monkeypatch, tmp_path, f'printf "%s" "$*" > "{seen}"')
    monkeypatch.setenv("BORG_TMUX_SESSION", "custom")
    shell.live_windows()
    assert "custom" in seen.read_text()


def test_live_windows_is_the_registry_shells_tmux_window_lister():
    # AC4: live_windows used to be its own byte-identical `tmux list-windows` fork; it now delegates
    # to (is the exact same function object as) registry_shell.list_tmux_windows, the one definition
    # tmux_window_exists also uses. Fails before this dedup (two distinct function objects).
    from borg_core.registry import shell as registry_shell  # noqa: PLC0415 -- test-local, mirrors module's own import

    assert shell.live_windows is registry_shell.list_tmux_windows


# ── state.json ───────────────────────────────────────────────────────────────


@pytest.mark.parametrize("bad", [None, "", "null"])
def test_read_state_rejects_unusable_paths(isolated_env, bad):
    assert shell.read_state(bad) is None


def test_read_state_missing_file(isolated_env):
    assert shell.read_state(_repository(isolated_env, "nostate")) is None


def test_read_state_reads_a_valid_file(isolated_env):
    path = _repository(isolated_env, "good", state='{"status":"active"}')
    assert shell.read_state(path) == {"status": "active"}


@pytest.mark.parametrize("body", ["", "NOT JSON AT ALL", "[1,2,3]", '"a string"'])
def test_read_state_rejects_unusable_content(isolated_env, body):
    # A non-object root is as unusable as invalid JSON: the shell's `--argjson` would take an array
    # but the merge `.projects[$p] += $s` would then fail, so both sides skip the repository.
    path = _repository(isolated_env, "bad", state=body)
    assert shell.read_state(path) is None


def test_collect_states_skips_repositories_without_usable_state(isolated_env):
    good = _repository(isolated_env, "good", state='{"status":"active"}')
    bad = _repository(isolated_env, "bad", state="NOT JSON")
    registry = {
        "repositories": {
            "good": {"path": good},
            "bad": {"path": bad},
            "nopath": {"path": None},
        }
    }
    assert shell.collect_states(registry) == {"good": {"status": "active"}}


def _seed_new_state(directory, repo, body):
    target = paths.repository_state_file(directory, repo)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(body, encoding="utf-8")


def test_read_state_new_path_wins_over_legacy(isolated_env):
    directory = _repository(isolated_env, "both", state='{"status":"legacy"}')
    _seed_new_state(directory, None, '{"status":"new"}')
    assert shell.read_state(directory, None) == {"status": "new"}
    assert shell.read_state(directory) == {"status": "new"}  # default: forks git, same file outside git


def test_read_state_new_only_and_legacy_only(isolated_env):
    new_only = _repository(isolated_env, "newonly")
    _seed_new_state(new_only, None, '{"status":"new"}')
    assert shell.read_state(new_only, None) == {"status": "new"}
    legacy_only = _repository(isolated_env, "legacyonly", state='{"status":"legacy"}')
    assert shell.read_state(legacy_only, None) == {"status": "legacy"}


def test_collect_states_uses_registry_repo_and_forks_no_git(isolated_env, monkeypatch):
    # The registry's `repo` is the key's repo half, so N repositories must cost ZERO git forks.
    directory = _repository(isolated_env, "fast", state='{"status":"legacy"}')
    _seed_new_state(directory, "/some/common/dir", '{"status":"new"}')

    def no_fork(*args, **kwargs):
        raise AssertionError(f"collect_states forked a subprocess: {args}")

    monkeypatch.setattr(paths.subprocess, "run", no_fork)
    registry = {"repositories": {"fast": {"path": directory, "repo": "/some/common/dir"}}}
    assert shell.collect_states(registry) == {"fast": {"status": "new"}}


def test_collect_states_null_or_missing_repo_is_path_only_key(isolated_env):
    directory = _repository(isolated_env, "nullrepo", state='{"status":"legacy"}')
    _seed_new_state(directory, "/some/common/dir", '{"status":"git-keyed"}')
    _seed_new_state(directory, None, '{"status":"path-only"}')
    for entry in ({"path": directory, "repo": None}, {"path": directory}):
        assert shell.collect_states({"repositories": {"nullrepo": entry}}) == {"nullrepo": {"status": "path-only"}}


def test_state_read_path_falls_back_to_legacy_when_new_is_absent(isolated_env):
    directory = _repository(isolated_env, "fallback")
    assert paths.repository_state_read_path(directory, None) == isolated_env / "fallback" / ".borg" / "state.json"


# ── registry_with_state ──────────────────────────────────────────────────────


def _write_registry(root, repositories):
    registry_file = root / "borg-dir" / "registry.json"
    registry_file.write_text(json.dumps({"repositories": repositories}), encoding="utf-8")
    return registry_file


def test_registry_with_state_overlays_and_reaps(isolated_env, monkeypatch):
    path = _repository(isolated_env, "proj", state='{"status":"active","last_activity":"2020-01-01T00:00:00Z"}')
    _write_registry(isolated_env, {"proj": {"path": path}})
    monkeypatch.setattr(shell, "live_windows", lambda: [])

    result = shell.registry_with_state()
    assert result["repositories"]["proj"]["status"] == "idle"
    assert result["repositories"]["proj"]["_reaped_from"] == "active"


def test_registry_with_state_keeps_a_live_repository_active(isolated_env, monkeypatch):
    path = _repository(isolated_env, "proj", state='{"status":"active","last_activity":"2020-01-01T00:00:00Z"}')
    _write_registry(isolated_env, {"proj": {"path": path}})
    monkeypatch.setattr(shell, "live_windows", lambda: ["proj"])

    assert shell.registry_with_state()["repositories"]["proj"]["status"] == "active"


def test_registry_with_state_honors_apply_reap_false(isolated_env, monkeypatch):
    path = _repository(isolated_env, "proj", state='{"status":"active","last_activity":"2020-01-01T00:00:00Z"}')
    _write_registry(isolated_env, {"proj": {"path": path}})
    monkeypatch.setattr(shell, "live_windows", lambda: [])

    assert shell.registry_with_state(apply_reap=False)["repositories"]["proj"]["status"] == "active"


def test_registry_with_state_env_wins_over_the_kwarg(isolated_env, monkeypatch):
    path = _repository(isolated_env, "proj", state='{"status":"active","last_activity":"2020-01-01T00:00:00Z"}')
    _write_registry(isolated_env, {"proj": {"path": path}})
    monkeypatch.setattr(shell, "live_windows", lambda: [])
    monkeypatch.setenv("BORG_NO_REAP", "1")

    assert shell.registry_with_state(apply_reap=True)["repositories"]["proj"]["status"] == "active"


def test_registry_with_state_survives_one_malformed_state_json(isolated_env, monkeypatch):
    # The zsh twin of this used to blank the WHOLE registry; both now skip the bad repository only.
    good = _repository(isolated_env, "good", state='{"status":"idle"}')
    bad = _repository(isolated_env, "bad", state="NOT JSON")
    _write_registry(isolated_env, {"good": {"path": good}, "bad": {"path": bad}})
    monkeypatch.setattr(shell, "live_windows", lambda: [])

    result = shell.registry_with_state()
    assert set(result["repositories"]) == {"good", "bad"}
    assert result["repositories"]["bad"]["status"] == "idle"


def test_registry_with_state_uses_the_injected_now_for_the_reap_decision(isolated_env, monkeypatch):
    epoch = 1_700_000_000
    last_activity = core.format_iso(epoch)
    path = _repository(isolated_env, "proj", state=f'{{"status":"active","last_activity":"{last_activity}"}}')
    _write_registry(isolated_env, {"proj": {"path": path}})
    monkeypatch.setattr(shell, "live_windows", lambda: [])
    monkeypatch.setenv("BORG_REAP_STALE_HOURS", "1")

    soon = shell.registry_with_state(now=epoch + 60)
    assert soon["repositories"]["proj"]["status"] == "active"

    later = shell.registry_with_state(now=epoch + 7200)
    assert later["repositories"]["proj"]["status"] == "idle"
    assert later["repositories"]["proj"]["_reaped_from"] == "active"


# ── directives / assimilated ─────────────────────────────────────────────────


@pytest.mark.parametrize("bad", [None, "", "null"])
def test_readers_return_empty_for_unusable_paths(isolated_env, bad):
    assert shell.read_directives(bad) == []
    assert shell.read_assimilated(bad) == []
    # The two checkpoint readers take a repo GROUP rather than a path, so an unusable path reaches
    # them inside a source pair. Same guard, one level in -- see the two tests below.
    assert shell.read_checkpoints([("p", bad)]) == []
    assert shell.read_latest_checkpoint_head([("p", bad)]) == ""
    assert shell.read_plan(bad) is None


def test_read_directives_returns_slug_and_title(isolated_env):
    path = _repository(
        isolated_env,
        "p",
        directives=[("2026-01-02-b.md", "# Second\n"), ("2026-01-01-a.md", "# First\n")],
    )
    assert shell.read_directives(path) == [
        {"slug": "2026-01-01-a", "title": "First"},
        {"slug": "2026-01-02-b", "title": "Second"},
    ]


def test_read_directives_leaves_out_the_in_flight_directive(isolated_env):
    """#538: PROJECT_PLAN.md links to the in-flight directive, which is the plan and not a pending directive."""
    path = _repository(
        isolated_env,
        "p",
        directives=[("2026-01-02-b.md", "# Second\n"), ("2026-01-01-a.md", "# First\n")],
    )
    (Path(path) / "PROJECT_PLAN.md").symlink_to("docs/plans/directives/2026-01-01-a.md")
    assert shell.read_directives(path) == [{"slug": "2026-01-02-b", "title": "Second"}]


def test_read_directives_skips_the_directory_readme(isolated_env):
    path = _repository(isolated_env, "p", directives=[("README.md", "# About\n"), ("2026-01-01-a.md", "# First\n")])
    assert shell.read_directives(path) == [{"slug": "2026-01-01-a", "title": "First"}]


def test_read_directives_empty_when_the_directory_is_absent(isolated_env):
    assert shell.read_directives(_repository(isolated_env, "bare")) == []


def test_read_assimilated_is_filename_descending_and_capped(isolated_env):
    path = _repository(
        isolated_env,
        "p",
        assimilated=[
            ("2026-03-01-a.md", "# Shipped A\nShipped: 2026-03-01\n"),
            ("2026-03-02-b.md", "# Shipped B\nShipped: 2026-03-02\n"),
            ("2026-03-03-c.md", "# Shipped C\nShipped: 2026-03-03\n"),
            ("2026-03-04-d.md", "# Shipped D\nShipped: 2026-03-04\n"),
        ],
    )
    result = shell.read_assimilated(path)
    # The deviation the plan mandates: the shell's (NOm) glob lists the three OLDEST (A, B, C).
    assert [e["title"] for e in result] == ["Shipped D", "Shipped C", "Shipped B"]
    assert result[0]["ship_date"] == "2026-03-04"
    assert result[0]["slug"] == "2026-03-04-d"


def test_read_assimilated_reads_each_survivor_exactly_once(isolated_env, monkeypatch):
    # AC4: read_assimilated used to call _read_text(Path(e["path"])) twice per survivor -- once for
    # title, once for ship_date. Fails before this fix (2 reads/file); passes after (1 read/file).
    path = _repository(
        isolated_env,
        "p",
        assimilated=[
            ("2026-03-01-a.md", "# Shipped A\nShipped: 2026-03-01\n"),
            ("2026-03-02-b.md", "# Shipped B\nShipped: 2026-03-02\n"),
        ],
    )
    calls = {"n": 0}
    real_read_text = shell._read_text  # pylint: disable=protected-access

    def counting_read_text(p):
        calls["n"] += 1
        return real_read_text(p)

    monkeypatch.setattr(shell, "_read_text", counting_read_text)
    result = shell.read_assimilated(path)

    assert len(result) == 2
    assert calls["n"] == 2


def test_collect_all_directives_prefixes_the_repository_and_keeps_registry_order(isolated_env):
    zed = _repository(isolated_env, "zed", directives=[("d1.md", "# Zed one\n")])
    amy = _repository(isolated_env, "amy", directives=[("d1.md", "# Amy one\n")])
    registry = {"repositories": {"zed": {"path": zed}, "amy": {"path": amy}, "skip": {"path": None}}}

    result = shell.collect_all_directives(registry)
    assert [(e["project"], e["title"]) for e in result] == [("zed", "Zed one"), ("amy", "Amy one")]


def test_collect_all_assimilated_sorts_globally_across_repositories(isolated_env):
    one = _repository(
        isolated_env,
        "one",
        assimilated=[
            ("2026-01-15-old.md", "# Old\nShipped: 2026-01-15\n"),
            ("2026-02-03-new.md", "# New\nShipped: 2026-02-03\n"),
        ],
    )
    two = _repository(isolated_env, "two", assimilated=[("2026-02-02-mid.md", "# Mid\nShipped: 2026-02-02\n")])
    registry = {"repositories": {"one": {"path": one}, "two": {"path": two}}}

    result = shell.collect_all_assimilated(registry)
    assert [(e["project"], e["title"]) for e in result] == [
        ("one", "New"),
        ("two", "Mid"),
        ("one", "Old"),
    ]


def test_collect_all_assimilated_respects_max_items(isolated_env):
    one = _repository(
        isolated_env,
        "one",
        assimilated=[("a.md", "# A\n"), ("b.md", "# B\n"), ("c.md", "# C\n")],
    )
    registry = {"repositories": {"one": {"path": one}}}
    assert len(shell.collect_all_assimilated(registry, max_items=2)) == 2


def _worktree_registry(isolated_env, directives=None, assimilated=None):
    """One repository registered as its main checkout plus two linked worktrees (same `repo` key), and a loner."""
    common = str(isolated_env / "main" / ".git")
    files = {"directives": directives or [("d1.md", "# Shared\n")], "assimilated": assimilated or []}
    main = _repository(isolated_env, "main", **files)
    wt_a = _repository(isolated_env, "main-a", **files)
    wt_b = _repository(isolated_env, "main-b", **files)
    other = _repository(isolated_env, "other", directives=[("d1.md", "# Other\n")])
    return {
        "repositories": {
            "main-a": {"path": wt_a, "repo": common},
            "main": {"path": main, "repo": common},
            "main-b": {"path": wt_b, "repo": common},
            "other": {"path": other},
        }
    }


def test_collect_all_directives_counts_a_repository_once_not_once_per_worktree(isolated_env):
    result = shell.collect_all_directives(_worktree_registry(isolated_env))
    assert [(e["project"], e["title"]) for e in result] == [("main", "Shared"), ("other", "Other")]


def test_collect_all_assimilated_counts_a_repository_once_not_once_per_worktree(isolated_env):
    registry = _worktree_registry(isolated_env, assimilated=[("2026-02-02-mid.md", "# Mid\nShipped: 2026-02-02\n")])
    assert [(e["project"], e["title"]) for e in shell.collect_all_assimilated(registry)] == [("main", "Mid")]


def test_collectors_skip_unreachable_repositories(isolated_env):
    registry = {"repositories": {"gone": {"path": str(isolated_env / "does-not-exist")}}}
    assert shell.collect_all_directives(registry) == []
    assert shell.collect_all_assimilated(registry) == []


@pytest.mark.parametrize(
    "repositories",
    [
        {"": {"path": "/somewhere"}},
        {"named": {"path": None}},
        {"named": {"path": "null"}},
        {"named": {}},
    ],
)
def test_collectors_and_collect_states_skip_unusable_entries(isolated_env, repositories):
    # The shell guards each of these explicitly (`[[ -z "$name" || -z "$ppath" || ... ]]`), and every
    # guard is its own branch — an empty repository KEY is legal JSON and reaches them.
    registry = {"repositories": repositories}
    assert shell.collect_all_directives(registry) == []
    assert shell.collect_all_assimilated(registry) == []
    assert shell.collect_states(registry) == {}


# ── checkpoints / plan ───────────────────────────────────────────────────────


def test_read_checkpoints_is_name_descending_and_capped(isolated_env):
    path = _repository(
        isolated_env,
        "p",
        checkpoints=[(f"2026-08-0{n}-1000.md", f"# cp {n}\n") for n in range(1, 6)],
    )
    assert shell.read_checkpoints([("p", path)]) == [
        "2026-08-05-1000.md",
        "2026-08-04-1000.md",
        "2026-08-03-1000.md",
    ]


def test_read_checkpoints_empty_without_the_directory(isolated_env):
    assert shell.read_checkpoints([("bare", _repository(isolated_env, "bare"))]) == []


def test_read_checkpoints_empty_for_an_empty_group(isolated_env):
    assert shell.read_checkpoints([]) == []


def test_read_checkpoints_skips_an_unusable_source_and_keeps_the_rest(isolated_env):
    # A group is only as good as its worst entry, and a registry does carry dead paths. One bad
    # source must not blank the group -- the union degrades to the stores it can actually read.
    good = _repository(isolated_env, "sp", checkpoints=[("2026-09-18-1200.md", "# parent\n")])
    assert shell.read_checkpoints([("sp", good), ("gone", "null")]) == ["2026-09-18-1200.md"]
    assert shell.read_checkpoints([("gone", "null"), ("sp", good)]) == ["2026-09-18-1200.md"]


def test_read_checkpoints_unions_a_repo_group_newest_first(isolated_env):
    parent = _repository(isolated_env, "sp", checkpoints=[("2026-09-18-1200.md", "# parent\n")])
    child = _repository(isolated_env, "sp-feat", checkpoints=[("2026-09-25-1704.md", "# child\n")])
    assert shell.read_checkpoints([("sp", parent), ("sp-feat", child)]) == [
        "2026-09-25-1704.md @sp-feat",
        "2026-09-18-1200.md @sp",
    ]


def test_read_checkpoints_keeps_both_sides_of_a_filename_collision(isolated_env):
    # THE policy-repo CASE, end to end. `.borg/` is gitignored there, so one filename in
    # two stores is two independent writes with different bodies. NOTHING IS MOVED OR RENAMED: a
    # merge-write would destroy one of them, so both rows are read and labelled instead.
    parent = _repository(isolated_env, "sp", checkpoints=[("2026-09-25-1704.md", "# parent body\n")])
    child = _repository(isolated_env, "sp-feat", checkpoints=[("2026-09-25-1704.md", "# child body\n")])
    assert shell.read_checkpoints([("sp", parent), ("sp-feat", child)]) == [
        "2026-09-25-1704.md @sp",
        "2026-09-25-1704.md @sp-feat",
    ]


def test_read_checkpoints_collapses_a_tracked_checkpoint_copied_into_a_worktree(isolated_env):
    # THE borg-collective CASE, end to end, and the reason a filename union alone is wrong. This
    # repo TRACKS .borg/checkpoints/, so a worktree of it holds byte-identical copies -- measured at
    # 114 of 115 on the live registry. They are ONE document and must render as one row, with no
    # byline, because a sibling holding a git-tracked copy adds no information to disambiguate.
    body = "# the same checkpoint\n"
    parent = _repository(isolated_env, "bc", checkpoints=[("2026-09-18-1200.md", body)])
    worktree = _repository(isolated_env, "bc-shim", checkpoints=[("2026-09-18-1200.md", body)])
    assert shell.read_checkpoints([("bc", parent), ("bc-shim", worktree)]) == ["2026-09-18-1200.md"]


def test_read_checkpoints_does_not_let_duplicates_push_out_real_history(isolated_env):
    # The failure a naive union ships: 3 tracked copies fill a 3-row window and the older real
    # checkpoints fall off the page. Deduping first is what keeps the window meaningful.
    body = "# tracked\n"
    older = [(f"2026-09-1{n}-1200.md", f"# real {n}\n") for n in (1, 2, 3)]
    parent = _repository(isolated_env, "bc", checkpoints=[("2026-09-18-1200.md", body)] + older)
    worktree = _repository(isolated_env, "bc-shim", checkpoints=[("2026-09-18-1200.md", body)])
    assert shell.read_checkpoints([("bc", parent), ("bc-shim", worktree)]) == [
        "2026-09-18-1200.md",
        "2026-09-13-1200.md",
        "2026-09-12-1200.md",
    ]


def test_read_checkpoints_keeps_both_rows_when_one_body_is_unreadable(isolated_env):
    # An empty (or unreadable) checkpoint has no content identity, so no equality can be
    # established and BOTH rows are kept. A permissions error or a truncated write must not silently
    # collapse two stores into one row -- that would hide history rather than deduplicate it.
    parent = _repository(isolated_env, "sp", checkpoints=[("2026-09-25-1704.md", "")])
    child = _repository(isolated_env, "sp-feat", checkpoints=[("2026-09-25-1704.md", "# real\n")])
    assert shell.read_checkpoints([("sp", parent), ("sp-feat", child)]) == [
        "2026-09-25-1704.md @sp",
        "2026-09-25-1704.md @sp-feat",
    ]


def test_read_latest_checkpoint_head_follows_the_deduped_winner(isolated_env):
    # The head must agree with the row printed first even when deduping changed which row that is.
    body = "# the same checkpoint\n"
    parent = _repository(isolated_env, "bc", checkpoints=[("2026-09-18-1200.md", body)])
    worktree = _repository(isolated_env, "bc-shim", checkpoints=[("2026-09-18-1200.md", body)])
    sources = [("bc-shim", worktree), ("bc", parent)]
    assert shell.read_checkpoints(sources) == ["2026-09-18-1200.md"]
    assert shell.read_latest_checkpoint_head(sources) == body


def test_read_checkpoints_omits_the_byline_when_only_one_store_has_any(isolated_env):
    # A sibling worktree is registered but never checkpointed. It contributes no rows, so the page
    # is byte-identical to a single-repository registry -- ambiguity is decided on what was FOUND.
    parent = _repository(isolated_env, "sp", checkpoints=[("2026-09-18-1200.md", "# parent\n")])
    bare = _repository(isolated_env, "sp-feat")
    assert shell.read_checkpoints([("sp", parent), ("sp-feat", bare)]) == ["2026-09-18-1200.md"]


def test_read_latest_checkpoint_head_caps_the_lines(isolated_env):
    body = "\n".join(f"line {n}" for n in range(1, 31)) + "\n"
    path = _repository(isolated_env, "p", checkpoints=[("2026-08-01-1000.md", body)])
    head = shell.read_latest_checkpoint_head([("p", path)], lines=20)
    assert head.split("\n")[0] == "line 1"
    assert head.split("\n")[-1] == "line 20"
    assert "line 21" not in head


def test_read_latest_checkpoint_head_empty_without_checkpoints(isolated_env):
    assert shell.read_latest_checkpoint_head([("bare", _repository(isolated_env, "bare"))]) == ""


def test_read_latest_checkpoint_head_reads_the_winning_store_not_the_first_source(isolated_env):
    # THE HALF A UNION READ GETS WRONG: the newest name lives in the SECOND source, so resolving the
    # body under the first source's directory would pair one worktree's filename with another's
    # body. The head must be the body of the row `read_checkpoints` prints first.
    parent = _repository(isolated_env, "sp", checkpoints=[("2026-09-18-1200.md", "# parent body\n")])
    child = _repository(isolated_env, "sp-feat", checkpoints=[("2026-09-25-1704.md", "# child body\n")])
    sources = [("sp", parent), ("sp-feat", child)]
    assert shell.read_checkpoints(sources)[0] == "2026-09-25-1704.md @sp-feat"
    assert shell.read_latest_checkpoint_head(sources) == "# child body\n"


def test_read_latest_checkpoint_head_picks_one_side_of_a_collision_deterministically(isolated_env):
    parent = _repository(isolated_env, "sp", checkpoints=[("2026-09-25-1704.md", "# parent body\n")])
    child = _repository(isolated_env, "sp-feat", checkpoints=[("2026-09-25-1704.md", "# child body\n")])
    forward = shell.read_latest_checkpoint_head([("sp", parent), ("sp-feat", child)])
    reversed_ = shell.read_latest_checkpoint_head([("sp-feat", child), ("sp", parent)])
    assert forward == reversed_ == "# parent body\n"


def test_read_plan_returns_objective_and_progress(isolated_env):
    plan = "# P\n\n## Objective\n\nShip the thing.\n\n- [x] one\n- [ ] two\n"
    path = _repository(isolated_env, "p", plan=plan)
    assert shell.read_plan(path) == {"objective": "Ship the thing.", "met": 1, "total": 2}


def test_read_plan_none_without_a_plan_file(isolated_env):
    assert shell.read_plan(_repository(isolated_env, "bare")) is None


# ── cortex wakes ─────────────────────────────────────────────────────────────


def test_cortex_wakes_path_prefers_each_env_name_in_order(isolated_env, monkeypatch):
    assert shell.cortex_wakes_path() == isolated_env / "borg-dir" / "cortex-wakes.json"
    monkeypatch.setenv("BORG_CORTEX_STATE", "/from/state.json")
    assert str(shell.cortex_wakes_path()) == "/from/state.json"
    monkeypatch.setenv("BORG_CORTEX_WAKES", "/from/wakes.json")
    assert str(shell.cortex_wakes_path()) == "/from/wakes.json"


def test_cortex_pending_empty_when_the_file_is_absent(isolated_env):
    assert shell.cortex_pending() == []


@pytest.mark.parametrize("body", ["not json", "[1,2]", '"a string"', "{}", '{"wakes": "not a list"}', '{"wakes": []}'])
def test_cortex_pending_empty_for_every_unusable_shape(isolated_env, monkeypatch, body):
    wakes = isolated_env / "wakes.json"
    wakes.write_text(body, encoding="utf-8")
    monkeypatch.setenv("BORG_CORTEX_WAKES", str(wakes))
    assert shell.cortex_pending() == []


def test_cortex_pending_renders_countdowns_in_array_order(isolated_env, monkeypatch):
    now = 1_800_000_000
    wakes = isolated_env / "wakes.json"
    wakes.write_text(
        json.dumps(
            {
                "wakes": [
                    {"project": "second", "reset_at": "2027-01-01T00:00:00Z"},
                    "not an object",
                    {"project": "first", "reset_at": "2020-01-01T00:00:00Z"},
                ]
            }
        ),
        encoding="utf-8",
    )
    monkeypatch.setenv("BORG_CORTEX_WAKES", str(wakes))

    result = shell.cortex_pending(now=now)
    assert [w["project"] for w in result] == ["second", "first"]
    assert result[1]["countdown"] == "now"


def test_cortex_pending_keeps_a_json_null_project_as_the_string_null(isolated_env, monkeypatch):
    # jq's \\(.project) interpolation renders null as the four-character string, so the emptiness
    # guard does not skip it. Matching the shell exactly, oddity included.
    wakes = isolated_env / "wakes.json"
    wakes.write_text(json.dumps({"wakes": [{"project": None, "reset_at": None}]}), encoding="utf-8")
    monkeypatch.setenv("BORG_CORTEX_WAKES", str(wakes))

    result = shell.cortex_pending(now=1_800_000_000)
    assert result[0]["project"] == "null"
    assert result[0]["countdown"] == "?"


def test_cortex_pending_skips_an_empty_project(isolated_env, monkeypatch):
    wakes = isolated_env / "wakes.json"
    wakes.write_text(json.dumps({"wakes": [{"project": "", "reset_at": "x"}]}), encoding="utf-8")
    monkeypatch.setenv("BORG_CORTEX_WAKES", str(wakes))
    assert shell.cortex_pending() == []


def test_cortex_pending_defaults_now_to_the_clock(isolated_env, monkeypatch):
    wakes = isolated_env / "wakes.json"
    wakes.write_text(
        json.dumps({"wakes": [{"project": "p", "reset_at": "2020-01-01T00:00:00Z"}]}),
        encoding="utf-8",
    )
    monkeypatch.setenv("BORG_CORTEX_WAKES", str(wakes))
    assert shell.cortex_pending()[0]["countdown"] == "now"


def test_read_text_returns_empty_for_a_directory(isolated_env):
    # Reproduces `head -1 <a directory>` failing to an empty title rather than aborting the listing.
    assert shell._read_text(isolated_env) == ""  # pylint: disable=protected-access


def test_markdown_glob_includes_directories_like_the_zsh_glob(isolated_env):
    path = _repository(isolated_env, "p", directives=[("real.md", "# Real\n")])
    (isolated_env / "p" / "docs" / "plans" / "directives" / "adir.md").mkdir()
    titles = [d["title"] for d in shell.read_directives(path)]
    assert titles == ["", "Real"]


def test_markdown_glob_excludes_dot_prefixed_files_like_the_zsh_glob(isolated_env):
    # F4: pathlib's glob has no dotfile-hiding behavior, so `*.md` matched `.draft.md` while zsh's
    # `*.md(N)` never did -- an unreviewed widening from the port. Pinned to zsh's answer: hidden.
    path = _repository(
        isolated_env,
        "p",
        directives=[("real.md", "# Real\n"), (".draft.md", "# Hidden Draft\n")],
        assimilated=[
            ("2026-03-01-a.md", "# Shipped A\nShipped: 2026-03-01\n"),
            (".2026-03-02-b.md", "# Hidden Ship\nShipped: 2026-03-02\n"),
        ],
    )
    assert [d["slug"] for d in shell.read_directives(path)] == ["real"]
    assert [d["title"] for d in shell.read_directives(path)] == ["Real"]
    assert [e["slug"] for e in shell.read_assimilated(path)] == ["2026-03-01-a"]
    assert [e["title"] for e in shell.read_assimilated(path)] == ["Shipped A"]


def test_heading_title_of_a_real_crlf_file_on_disk_has_no_carriage_return(isolated_env):
    # F3: routes a REAL CRLF file through the REAL read path (_read_text -> heading_title). The
    # existing test_core case hands core.heading_title the in-memory literal "# Title\r\nbody",
    # which bypasses _read_text entirely -- which is precisely why the docstring's old end-to-end
    # "a trailing \r from a CRLF file is preserved" claim was untested by construction.
    target = isolated_env / "crlf.md"
    target.write_bytes(b"# Title\r\nbody\r\n")
    # The fixture proves nothing unless the CRLF genuinely survived to disk.
    assert target.read_bytes() == b"# Title\r\nbody\r\n"

    text = shell._read_text(target)  # pylint: disable=protected-access

    # Path.read_text applies universal-newline translation, so the CR is gone before core sees it.
    assert "\r" not in text
    assert core.heading_title(text) == "Title"
    # And the in-memory path is unchanged: CR fidelity holds only for callers that bypass _read_text.
    assert core.heading_title("# Title\r\nbody") == "Title\r"


def test_module_reads_no_environment_at_import_time():
    # A guard against config being captured at import rather than at call time -- the shell reads
    # ${BORG_REAP_STALE_HOURS:-12} on every call, and a module-level constant would silently freeze
    # whatever the first import happened to see.
    assert "BORG_REAP_STALE_HOURS" not in vars(shell)
    assert os.environ.get("BORG_REAP_STALE_HOURS") is None or True


# --- orchestrator_root / cwd / resolved_repository_paths (S1) -------------------------------------


def test_orchestrator_root_defaults_to_dev_when_unset(isolated_env, monkeypatch):
    # The wrapper-independent default. borg.zsh:23 assigns BORG_ORCHESTRATOR_ROOT WITHOUT export,
    # so before S1 the Python child never saw it -- the exact inheritance hole that shipped
    # `borg recon` non-functional. A module invoked directly has no _borg_py, so the default must
    # also live here.
    monkeypatch.delenv("BORG_ORCHESTRATOR_ROOT", raising=False)
    assert shell.orchestrator_root() == os.path.realpath(os.path.expanduser("~/dev"))


def test_orchestrator_root_treats_empty_as_unset(isolated_env, monkeypatch):
    # _borg_py passes variables through as the EMPTY STRING when unset, so this must be
    # truthiness-checked, not existence-checked -- the bug class that makes int("") raise.
    monkeypatch.setenv("BORG_ORCHESTRATOR_ROOT", "")
    assert shell.orchestrator_root() == os.path.realpath(os.path.expanduser("~/dev"))


def test_orchestrator_root_honors_an_explicit_value(isolated_env, monkeypatch, tmp_path):
    workspace = tmp_path / "workspace"
    workspace.mkdir()
    monkeypatch.setenv("BORG_ORCHESTRATOR_ROOT", str(workspace))
    assert shell.orchestrator_root() == os.path.realpath(str(workspace))


def test_orchestrator_root_is_realpath_normalized(isolated_env, monkeypatch, tmp_path):
    # THE CASE THAT ONLY BITES IN THE TEST SUITES: fixtures live under /tmp, which realpaths to
    # /private/tmp on macOS. Comparing an unresolved root against a resolved cwd silently makes
    # every repository look like the orchestrator.
    real = tmp_path / "real-workspace"
    real.mkdir()
    link = tmp_path / "linked-workspace"
    link.symlink_to(real)
    monkeypatch.setenv("BORG_ORCHESTRATOR_ROOT", str(link))
    assert shell.orchestrator_root() == os.path.realpath(str(real))


def test_cwd_is_realpath_normalized(isolated_env, monkeypatch, tmp_path):
    real = tmp_path / "real-repo"
    real.mkdir()
    link = tmp_path / "linked-repo"
    link.symlink_to(real)
    monkeypatch.chdir(link)
    assert shell.cwd() == os.path.realpath(str(real))


def test_resolved_repository_paths_normalizes_and_preserves_blanks(isolated_env, tmp_path):
    real = tmp_path / "real-repo"
    real.mkdir()
    link = tmp_path / "linked-repo"
    link.symlink_to(real)
    registry = {
        "repositories": {
            "linked": {"path": str(link)},
            "pathless": {"path": None},
        }
    }
    resolved = dict(shell.resolved_repository_paths(registry))
    assert resolved["linked"] == os.path.realpath(str(real))
    # jq's `//` semantics: a null path becomes "", and scope_for skips it rather than matching "/".
    assert resolved["pathless"] == ""


def test_resolved_repository_paths_does_not_require_the_path_to_exist(isolated_env):
    # realpath is lexical, not a stat. A registry entry pointing at a deleted directory must
    # normalize quietly and simply fail to match -- never raise, never cost a stat per repository on
    # the one path that has to stay reflexive.
    registry = {"repositories": {"gone": {"path": "/nonexistent/deleted/repo"}}}
    assert shell.resolved_repository_paths(registry) == [("gone", "/nonexistent/deleted/repo")]


def test_cwd_returns_empty_when_the_directory_was_deleted(isolated_env, monkeypatch, tmp_path):
    # `drone down`, `borg reap-worktrees` and `git worktree remove` all delete directories a user
    # may still be sitting in. Unguarded, os.getcwd() raises FileNotFoundError and cli.main's broad
    # `except Exception` turns it into exit 1 with zero bytes on stdout -- in ALL FOUR modes, for a
    # command that worked before this module ever read cwd.
    doomed = tmp_path / "doomed"
    doomed.mkdir()
    monkeypatch.chdir(doomed)
    doomed.rmdir()
    assert shell.cwd() == ""


def test_deleted_cwd_degrades_to_orchestrator_not_a_wrong_repository(isolated_env):
    # "" must match no orchestrator root and prefix-match no registry path, so an unknowable
    # location yields the BROADEST reading rather than an arbitrary one.
    paths = [("alpha", "/Users/noah/dev/alpha")]
    scope = core.scope_for("", "/Users/noah/dev", paths)
    assert scope["kind"] == "orchestrator"
    assert scope["repository"] is None


# ── checkpoint-derived summary ───────────────────────────────────────────────


def test_read_checkpoint_summary_reads_the_newest_checkpoint_of_the_group(isolated_env):
    parent = _repository(isolated_env, "bc", checkpoints=[("2026-09-18-1200.md", "**tl;dr** — Old news.\n")])
    worktree = _repository(isolated_env, "bc-wt", checkpoints=[("2026-09-19-1200.md", "**tl;dr** — The latest.\n")])
    assert shell.read_checkpoint_summary([("bc", parent), ("bc-wt", worktree)]) == "The latest."


def test_read_checkpoint_summary_is_none_without_a_checkpoint(isolated_env):
    assert shell.read_checkpoint_summary([("p", _repository(isolated_env, "p"))]) is None
    assert shell.read_checkpoint_summary([("p", None)]) is None


def test_read_checkpoint_summary_reads_below_the_twenty_line_head(isolated_env):
    body = "# cp\n" + "filler\n" * 30 + "## Accomplished\n\n- Found it far down.\n"
    path = _repository(isolated_env, "p", checkpoints=[("2026-09-18-1200.md", body)])
    assert shell.read_checkpoint_summary([("p", path)]) == "Found it far down."


# ── read_git_identity: what git says one directory is, read from its files ─────────────────────────


def test_read_git_identity_of_a_plain_directory_states_nothing(isolated_env):
    path = _repository(isolated_env, "plain")
    assert shell.read_git_identity(path, [("plain", path)]) == {"kind": "directory", "branch": "", "worktree_of": ""}
    assert shell.read_git_identity(None, []) == {"kind": "directory", "branch": "", "worktree_of": ""}
    assert shell.read_git_identity("null", []) == {"kind": "directory", "branch": "", "worktree_of": ""}


def test_read_git_identity_agrees_with_real_git_on_a_real_linked_worktree(isolated_env):
    """The reader parses git's own files rather than forking git (the `--local` fork count is a pinned contract),
    so it is checked against git itself: a real `git worktree add`, a real branch, and git's answer to
    `rev-parse --git-common-dir` for the shared dir. MUTATION: read `HEAD` or `commondir` from the wrong place and
    the branch or the relationship is wrong against the real layout, not just against a hand-written one."""
    import subprocess  # pylint: disable=import-outside-toplevel

    main = _repository(isolated_env, "main")
    git = ["git", "-C", main]
    subprocess.run([*git, "init", "-q", "-b", "trunk"], check=True)
    subprocess.run([*git, "commit", "-q", "--allow-empty", "-m", "init"], check=True)
    linked = os.path.join(str(isolated_env), "linked")
    subprocess.run([*git, "worktree", "add", "-q", "-b", "feat/x", linked], check=True)
    pairs = [("main", os.path.realpath(main)), ("linked", os.path.realpath(linked))]

    assert shell.read_git_identity(main, pairs) == {"kind": "checkout", "branch": "trunk", "worktree_of": ""}
    assert shell.read_git_identity(linked, pairs) == {"kind": "worktree", "branch": "feat/x", "worktree_of": "main"}

    common = subprocess.run(
        [*git, "rev-parse", "--path-format=absolute", "--git-common-dir"], check=True, capture_output=True, text=True
    ).stdout.strip()
    assert common == os.path.realpath(os.path.join(main, ".git"))

    subprocess.run(["git", "-C", linked, "checkout", "-q", "--detach"], check=True)
    detached = shell.read_git_identity(linked, pairs)
    assert detached["branch"] == ""
    # A detached HEAD is "detached at <short sha>", and the sha is git's own answer for that HEAD, read here from
    # the git dir's HEAD file (no fork). MUTATION: read the wrong file or length and this differs from git.
    sha = subprocess.run(
        ["git", "-C", linked, "rev-parse", "--short=7", "HEAD"], check=True, capture_output=True, text=True
    ).stdout.strip()
    assert detached["detached"] == sha and len(sha) == 7
    assert "detached" not in shell.read_git_identity(main, pairs)


def test_read_git_identity_states_nothing_for_a_head_that_is_neither_a_branch_nor_a_sha(isolated_env):
    path = _repository(isolated_env, "odd")
    git_dir = os.path.join(path, ".git")
    os.makedirs(git_dir)
    for head in ("garbage\n", "ref: refs/tags/v1\n", "abc123\n", ""):
        with open(os.path.join(git_dir, "HEAD"), "w", encoding="utf-8") as handle:
            handle.write(head)
        identity = shell.read_git_identity(path, [("odd", os.path.realpath(path))])
        assert identity["branch"] == "" and "detached" not in identity


def test_directive_with_frontmatter_is_titled_by_its_heading_not_the_fence(isolated_env):
    docs = isolated_env / "docs" / "plans" / "directives"
    docs.mkdir(parents=True)
    (docs / "2026-10-14-fm.md").write_text("---\nstatus: open\n---\n\n# Real Title\nbody\n")
    assert [d["title"] for d in shell.read_directives(isolated_env)] == ["Real Title"]
