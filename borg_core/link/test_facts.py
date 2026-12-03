"""Oracles for the pure deriver (docs/plans/directives/2026-12-02-derive-dont-store.md, S1).

Every expected value is written by hand from the directive's tables, never computed by the code under test. The
end-to-end proof against real git repositories and a fake pane listing is test_truth.py; these pin each rule alone so a
mutation names the rule it broke.
"""

from __future__ import annotations

import ast
from datetime import datetime
from pathlib import Path

import pytest

from borg_core.link import facts


@pytest.mark.parametrize("command", ["claude", "cortex", "2.1.205", "10.0.1"])
def test_an_agent_pane_is_claude_cortex_or_claudes_version(command):
    assert facts.is_agent_command(command)


@pytest.mark.parametrize("command", ["zsh", "nvim", "claude-code", "claudex", "xcortex", "2.1", "v2.1.205", "2.1.205b"])
def test_anything_else_is_not_an_agent_pane(command):
    assert not facts.is_agent_command(command)


def test_parse_panes_splits_on_the_first_tab_and_skips_lines_without_a_path():
    listing = "claude\t/dev/a\nzsh\nnvim\t\n2.1.205\t/dev/with\ttab\n"
    assert facts.parse_panes(listing) == [("claude", "/dev/a"), ("2.1.205", "/dev/with\ttab")]


PATHS = [("outer", "/dev/outer"), ("inner", "/dev/outer/inner"), ("app", "/dev/app"), ("root", "/")]


@pytest.mark.parametrize(
    ("path", "expected"),
    [
        ("/dev/outer", "outer"),
        ("/dev/outer/src", "outer"),
        ("/dev/outer/inner", "inner"),
        ("/dev/outer/inner/src/deep", "inner"),
        ("/dev/app", "app"),
        ("/dev/app-two", None),
        ("/dev", None),
        ("/elsewhere", None),
    ],
)
def test_a_pane_belongs_to_the_longest_whole_component_prefix(path, expected):
    # "/" has no components, so it owns nothing rather than everything.
    assert facts.owner(path, PATHS) == expected


def test_the_longest_prefix_wins_whatever_order_the_registry_lists_them_in():
    assert facts.owner("/dev/outer/inner/x", list(reversed(PATHS))) == "inner"


def test_live_repositories_counts_agent_panes_only_and_ignores_unowned_paths():
    panes = [
        ("zsh", "/dev/app"),
        ("claude", "/dev/outer/inner/src"),
        ("2.1.205", "/dev/outer"),
        ("cortex", "/tmp/elsewhere"),
    ]
    assert facts.live_repositories(panes, PATHS) == {"inner", "outer"}


@pytest.mark.parametrize(
    ("live", "hook", "word"),
    [
        (False, "waiting", "idle"),
        (False, "active", "idle"),
        (False, None, "idle"),
        (True, "waiting", "waiting"),
        (True, "active", "active"),
        (True, "idle", "open"),
        (True, None, "open"),
        (True, "open", "open"),
        (True, "weird", "open"),
    ],
)
def test_status_word_is_the_directives_table(live, hook, word):
    assert facts.status_word(live, hook) == word


REFLOG = (
    "0000000000000000000000000000000000000000 1111111111111111111111111111111111111111 A U <a@x> 1764000000 +0000\t"
    "commit (initial): one\n"
    "1111111111111111111111111111111111111111 2222222222222222222222222222222222222222 A U <a@x> 1764500000 -0700\t"
    "commit: two\n"
)


def test_the_newest_reflog_entry_is_the_last_line():
    assert facts.newest_reflog_epoch(REFLOG) == 1764500000


def test_a_torn_last_line_falls_back_to_the_previous_entry():
    assert facts.newest_reflog_epoch(REFLOG + "3333 4444 A U <a@x> 17645") == 1764500000


@pytest.mark.parametrize("reflog", ["", "\n", "not a reflog line\n"])
def test_no_parseable_entry_is_none(reflog):
    assert facts.newest_reflog_epoch(reflog) is None


@pytest.mark.parametrize(
    ("name", "stamp"),
    [
        ("2026-12-03-142904-5235d9.md", datetime(2026, 12, 3, 14, 29, 4)),
        ("2026-12-03-142904.md", datetime(2026, 12, 3, 14, 29, 4)),
        ("2026-09-25-1704.md", datetime(2026, 9, 25, 17, 4, 0)),
        ("2026-09-25-1704-policy.md", datetime(2026, 9, 25, 17, 4, 0)),
    ],
)
def test_a_checkpoint_is_timed_by_its_name(name, stamp):
    assert facts.checkpoint_stamp(name) == stamp


@pytest.mark.parametrize(
    "name", ["notes.md", "2026-12-03.md", "2026-12-03-1429045.md", "2026-02-30-120000.md", "x-2026-12-03-1429.md"]
)
def test_a_name_that_states_no_valid_time_is_none(name):
    assert facts.checkpoint_stamp(name) is None


def test_the_auto_checkpoint_marker_is_found_with_or_without_fields():
    assert facts.is_auto_checkpoint("# x\n<!-- borg:auto-checkpoint session=sweep -->\n")
    assert facts.is_auto_checkpoint("<!-- borg:auto-checkpoint -->")
    assert not facts.is_auto_checkpoint("# a checkpoint that mentions borg:auto-checkpoint in prose\n")


@pytest.mark.parametrize(
    ("commit", "checkpoint", "expected"),
    [
        (None, None, (None, None)),
        (100, None, (100, "commit")),
        (None, 200, (200, "checkpoint")),
        (100, 200, (200, "checkpoint")),
        (300, 200, (300, "commit")),
        (200, 200, (200, "commit")),
    ],
)
def test_last_touched_is_the_newer_owner_and_a_tie_is_the_commit(commit, checkpoint, expected):
    assert facts.last_touched(commit, checkpoint) == expected


def test_porcelain_count_counts_every_line_untracked_included():
    assert facts.porcelain_count(" M a.txt\n?? new.txt\n\n") == 2
    assert facts.porcelain_count("") == 0


def test_derive_entry_replaces_the_stored_copies():
    stored = {"path": "/p", "status": "active", "last_activity": "2099-01-01T00:00:00Z", "pinned": True}
    got = facts.derive_entry(stored, False, (1764500000, "commit"))
    assert got == {
        "path": "/p",
        "status": "idle",
        "last_activity": "2025-11-30T10:53:20Z",
        "last_activity_source": "commit",
        "pinned": True,
    }
    assert stored["status"] == "active" and "last_activity_source" not in stored


def test_never_touched_is_null_with_no_source():
    got = facts.derive_entry({"status": "idle", "last_activity": "2026-04-14T00:00:00Z"}, False, (None, None))
    assert (got["last_activity"], got["last_activity_source"]) == (None, None)


def test_an_archived_row_stays_archived_even_with_a_live_pane():
    assert facts.derive_entry({"status": "archived"}, True, (None, None))["status"] == "archived"


def test_a_waiting_reason_survives_only_on_a_waiting_row():
    entry = {"status": "waiting", "waiting_reason": "needs a call"}
    assert facts.derive_entry(entry, True, (None, None))["waiting_reason"] == "needs a call"
    assert "waiting_reason" not in facts.derive_entry(entry, False, (None, None))


def test_facts_imports_only_pure_roots():
    """No I/O of any kind: W9004 permits `pathlib`, `json` and `datetime`, so an exact root set is the finer gate."""
    tree = ast.parse(Path(facts.__file__).read_text(encoding="utf-8"))
    roots, borg = set(), set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            roots.update(alias.name.split(".")[0] for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
            roots.add(node.module.split(".")[0])
            if node.module == "borg_core":
                borg.update(alias.name for alias in node.names)
    assert roots == {"__future__", "borg_core", "datetime", "re"}
    assert borg == {"timefmt"}
