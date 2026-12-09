"""Unit tests for borg_core.registry.core (pure logic)."""

import pytest

from borg_core.registry import core


# ── strip_control_chars ───────────────────────────────────────────────────────


def test_strip_control_chars_keeps_tab_lf_cr():
    text = "a\tb\nc\rd"
    assert core.strip_control_chars(text) == text


def test_strip_control_chars_removes_other_c0_controls():
    text = "a\x00b\x01c\x1fd"
    assert core.strip_control_chars(text) == "abcd"


def test_strip_control_chars_leaves_printable_text_untouched():
    text = '{"path": "/Users/noah/dev/troth", "summary": null}'
    assert core.strip_control_chars(text) == text


def test_strip_control_chars_empty_string():
    assert core.strip_control_chars("") == ""


# ── merge_entry ────────────────────────────────────────────────────────────────


def test_merge_entry_with_no_existing_entry_returns_new_data():
    assert core.merge_entry(None, {"path": "/a"}) == {"path": "/a"}


def test_merge_entry_shallow_merges_new_fields_over_existing():
    existing = {"path": "/old", "pinned": True, "color": "red"}
    data = {"path": "/new", "summary": None}
    result = core.merge_entry(existing, data)
    assert result == {"path": "/new", "pinned": True, "color": "red", "summary": None}


def test_merge_entry_does_not_mutate_existing_dict():
    existing = {"path": "/old"}
    core.merge_entry(existing, {"path": "/new"})
    assert existing == {"path": "/old"}


def test_merge_entry_with_empty_dict_existing():
    assert core.merge_entry({}, {"path": "/a"}) == {"path": "/a"}


# ── build_add_entry ──────────────────────────────────────────────────────────


def test_build_add_entry_full_fields():
    entry = core.build_add_entry(
        path="/Users/noah/dev/troth",
        source="cli",
        tmux_session="borg",
        tmux_window="troth",
        session_id="abc-123",
        repo="/Users/noah/dev/troth/.git",
    )
    # No last_activity key: last touched is derived at read time (derive-dont-store S2).
    assert entry == {
        "path": "/Users/noah/dev/troth",
        "source": "cli",
        "tmux_session": "borg",
        "tmux_window": "troth",
        "claude_session_id": "abc-123",
        "summary": None,
        "repo": "/Users/noah/dev/troth/.git",
    }


def test_build_add_entry_omitted_repo_is_null_not_missing():
    # THE EXPAND PHASE'S CONTRACT. `repo` defaults, so a caller that has not been taught the field
    # still produces a valid entry -- but the key is PRESENT and null rather than absent, so the
    # difference between "not in a git repository" and "written before the field existed" stays
    # readable in the JSON. `link.core.repo_sources` treats both as a group of one.
    entry = core.build_add_entry(
        path="/Users/noah/dev/troth",
        source="cli",
        tmux_session="borg",
        tmux_window=None,
        session_id=None,
    )
    assert entry["repo"] is None
    assert "repo" in entry


def test_build_add_entry_no_session_or_tmux_window_yields_null_fields():
    entry = core.build_add_entry(
        path="/Users/noah/dev/fresh",
        source="cli",
        tmux_session="borg",
        tmux_window=None,
        session_id=None,
    )
    assert entry["tmux_window"] is None
    assert entry["claude_session_id"] is None
    assert "last_activity" not in entry
    assert entry["summary"] is None


def test_build_add_entry_empty_string_tmux_window_normalizes_to_none():
    entry = core.build_add_entry(path="/p", source="cli", tmux_session="borg", tmux_window="", session_id="")
    assert entry["tmux_window"] is None
    assert entry["claude_session_id"] is None


# ── short tmux window names ────────────────────────────────────────────────────────────────────


def _reg(**windows):
    """Registry repositories dict: name -> entry; a value of None means no tmux_window."""
    return {name: ({"tmux_window": w} if w else {}) for name, w in windows.items()}


@pytest.mark.parametrize(
    "candidate, needle",
    [
        ("", "empty"),
        ("a.b", "'.' or ':'"),
        ("a:b", "'.' or ':'"),
        ("borg", "session name"),
        ("widget", "name of repository 'widget'"),
        ("wf", "tmux window of repository 'other'"),
    ],
)
def test_validate_rejects_with_reason(candidate, needle):
    repositories = _reg(me=None, widget=None, other="wf")
    reason = core.validate_window_name(candidate, "me", "borg", repositories)
    assert reason is not None and needle in reason


def test_validate_accepts_free_name_and_own_name_and_own_window():
    repositories = _reg(me="old", widget=None)
    assert core.validate_window_name("fresh", "me", "borg", repositories) is None
    assert core.validate_window_name("me", "me", "borg", repositories) is None
    assert core.validate_window_name("old", "me", "borg", repositories) is None


def test_validate_tolerates_null_entries():
    assert core.validate_window_name("x", "me", "borg", {"me": None, "o": None}) is None


@pytest.mark.parametrize(
    "repository, session, others, expected",
    [
        ("widget", "borg", {}, "widget"),
        ("takeout-sort", "borg", {}, "takeout"),
        ("snowflake-tabletop", "borg", {}, "tabletop"),
        ("claude-plugins", "borg", {}, "plugins"),
        ("takeout-sorter-x", "borg", {}, "tsx"),
        ("takeout-sorting", "borg", {}, "takeout"),
        ("widget-factory", "borg", {}, "widget"),
        ("alpha-beta-gamma", "borg", {}, "abg"),
        ("alpha_beta-gamma-delta", "borg", {}, "abgd"),
        ("product-design-system", "borg", {}, "product-ds"),
        ("longproduct-design-system", "borg", {}, "lds"),
        ("widget-site", "borg", {}, "widget"),
        ("acme-snowflake", "borg", {}, "acme"),
        ("borg-collective", "borg", {}, "collective"),
        ("borg-collective", "work", {}, "borg"),
        ("snowflake-tabletop", "tabletop", {}, "snowflake"),
    ],
)
def test_derive_table(repository, session, others, expected):
    assert core.derive_window_name(repository, session, _reg(**others)) == expected


def test_derive_prefers_segment_other_repositories_do_not_share():
    repositories = _reg(**{"acme-api": None, "acme-web": None})
    assert core.derive_window_name("acme-ledgering", "borg", repositories) == "ledgering"
    assert core.derive_window_name("acme-ledgering", "borg", {}) == "acme"


def test_derive_never_a_cut_off_leading_segment_when_distinctive_fits():
    for repository in ("snowflake-tabletop", "claude-plugins", "github-reviewer", "supabase-migrations"):
        derived = core.derive_window_name(repository, "borg", {})
        assert derived == repository.split("-", 1)[1]
        assert len(derived) <= 10


def test_derive_is_at_most_ten_chars_unless_collision_lengthens():
    names = ["snowflake-tabletop", "claude-plugins", "takeout-sort", "a-b-c-d-e", "averyverylongname-x"]
    for name in names:
        assert len(core.derive_window_name(name, "borg", {})) <= 10


def test_derive_session_collision_falls_to_next_segment():
    assert core.derive_window_name("borgxy-thing", "borgxy", {}) == "thing"


def test_derive_collision_on_other_repositories_window_falls_to_next_candidate():
    repositories = _reg(other="widget")
    assert core.derive_window_name("widget-factory", "borg", repositories) == "factory"


def test_derive_initials_collision_falls_to_segment():
    repositories = _reg(other="abg")
    assert core.derive_window_name("alpha-beta-gamma", "borg", repositories) == "alpha"


def test_derive_grows_prefix_when_every_segment_is_taken():
    repositories = _reg(one="alphabetag", two="deltaepsil")
    assert core.derive_window_name("alphabetagamma-deltaepsilon", "borg", repositories) == "alphabetaga"


def test_derive_falls_back_to_full_name_when_every_prefix_taken():
    name = "alpha-beta-gamma-delta"
    taken = {f"p{n}": name[:n].rstrip("-") for n in range(11, len(name))}
    repositories = _reg(abgd="abgd", alpha="alpha", beta="beta", gamma="gamma", delta="delta", **taken)
    assert core.derive_window_name(name, "borg", repositories) == name


def test_derive_is_deterministic():
    repositories = _reg(x=None)
    assert core.derive_window_name("alpha-beta-gamma", "borg", repositories) == core.derive_window_name(
        "alpha-beta-gamma", "borg", repositories
    )


@pytest.mark.parametrize(
    "entry, expected",
    [
        (None, True),
        ({}, True),
        ({"tmux_window": None}, True),
        ({"tmux_window": ""}, True),
        ({"tmux_window": "proj"}, True),
        ({"tmux_window": "pj"}, False),
    ],
)
def test_needs_derivation(entry, expected):
    assert core.needs_derivation(entry, "proj") is expected
