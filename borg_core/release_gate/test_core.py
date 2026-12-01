"""The release-gate verdict, with no git: text and lists in, a verdict out."""

from __future__ import annotations

import pytest

from borg_core.release_gate import core

BUILD = """#!/usr/bin/env bash
# old: _b "$HOOKS_SRC/old.sh"
    # and "$LIB_SRC/gone.sh"
_b "$HOOKS_SRC/bash-guard.sh" "$HOOKS_DST/bash-guard.sh" 0
_b "${HOOKS_SRC}/braced.sh"
x="${LIB_SRC}/newlib.sh"
y="$LIB_SRC/plain.sh"
"""


def _gate(changed, labels="", head="0.9.15", base="0.9.14", tags=("v0.9.14",)):
    versions = {"h": head, "b": base}
    return core.decide(changed, labels, ("h", "b"), versions.__getitem__, lambda: list(tags))


@pytest.mark.parametrize(
    ("a", "b", "want"),
    [
        ("0.9.10", "0.9.9", 1),
        ("0.9.9", "0.9.10", -1),
        ("1.0.0", "1.0.0", 0),
        ("0.9.15", "0.9.15-rc1", 1),
        ("0.9.14-rc1", "0.9.14", -1),
        ("0.9.15-rc.10", "0.9.15-rc.2", 1),
        ("0.9.15-alpha", "0.9.15-rc1", -1),
        ("0.9.15-1", "0.9.15-alpha", -1),
        ("0.9.15-rc", "0.9.15-rc.1", -1),
        ("0.10.0+build.2", "0.10.0+build.1", 0),
        ("0.10.1+build.1", "0.10.0+build.9", 1),
        ("1.0.0-Z", "1.0.0-a", -1),
    ],
)
def test_compare_semver(a, b, want):
    assert core.compare_semver(a, b) == want


@pytest.mark.parametrize("bad", ["0.9.x", "1.2", "v1.2.3", "1.2.3-", "1.2.3+", "1.2.3.4", "1.2.3-@", ""])
def test_parse_version_rejects_non_semver(bad):
    with pytest.raises(core.GateError):
        core.parse_version(bad, "head")


def test_parse_version_strips_all_whitespace_and_names_the_step():
    assert core.parse_version(" 0.9.14\n", "main") == "0.9.14"
    with pytest.raises(core.GateError, match=r"VERSION at abc123 is empty"):
        core.parse_version("\n", "abc123")
    with pytest.raises(core.GateError, match=r"VERSION '0.9.x' at abc123 is not a semver"):
        core.parse_version("0.9.x\n", "abc123")


def test_derive_plugin_paths_ignores_comments_and_takes_braced_forms():
    paths = core.derive_plugin_paths(BUILD, "HEAD:scripts/build-plugin.sh")
    assert paths == sorted(
        [
            "hooks/bash-guard.sh",
            "hooks/braced.sh",
            "lib/newlib.sh",
            "lib/plain.sh",
            ":(glob)skills/*/**",
            ":(glob)agents/*.md",
            "scripts/build-plugin.sh",
        ]
    )


def test_derive_plugin_paths_fails_closed_without_hooks():
    with pytest.raises(core.GateError, match=r"derive plugin paths: no \$HOOKS_SRC/<file> found in X"):
        core.derive_plugin_paths("#!/usr/bin/env bash\necho nothing\n", "X")


def test_derive_plugin_paths_fails_closed_without_libs():
    with pytest.raises(core.GateError, match=r"derive plugin paths: no \$LIB_SRC/<file> found in X"):
        core.derive_plugin_paths('_b "$HOOKS_SRC/a.sh" "$HOOKS_DST/a.sh" 0\n', "X")


@pytest.mark.parametrize(
    ("path", "want"),
    [
        ("skills/x/SKILL.md", "x"),
        ("skills/x/references/deep.md", "x"),
        ("skills/README.md", None),
        ("skills/x/.hidden", None),
        ("skills/.git/x", None),
        ("skills/x/.d/f.md", None),
        ("docs/note.md", None),
    ],
)
def test_skill_name(path, want):
    assert core.skill_name(path) == want


def test_classify_changed_keeps_only_shipped_skills():
    changed = ["hooks/a.sh", "skills/x/SKILL.md", "skills/draft/notes.md", "skills/README.md", "agents/b.md", ""]
    assert core.classify_changed(changed, {"x"}) == ["hooks/a.sh", "skills/x/SKILL.md", "agents/b.md"]
    assert core.skill_names_to_check(changed) == {"x", "draft"}


def test_no_plugin_content_passes_without_reading_anything():
    def boom(*_):
        raise AssertionError("read")

    verdict = core.decide([], "", ("h", "b"), boom, boom)
    assert verdict.passed
    assert verdict.lines == ["release-gate: no plugin content changed. OK."]


def test_label_passes_without_reading_version():
    def boom(*_):
        raise AssertionError("read")

    verdict = core.decide(["hooks/a.sh"], "bug,unreleased", ("h", "b"), boom, boom)
    assert verdict.passed
    assert "'unreleased' label" in verdict.lines[0]


def test_label_must_match_exactly():
    assert core.has_label("bug,unreleased")
    assert not core.has_label("not-unreleased")
    assert not core.has_label("")


@pytest.mark.parametrize("labels", ["Unreleased", "bug, unreleased", " UNRELEASED ,bug", "unreleased\t"])
def test_label_compares_stripped_and_casefolded(labels):
    assert core.has_label(labels)


def test_bump_past_base_untagged_passes():
    verdict = _gate(["hooks/a.sh"])
    assert verdict.passed
    assert verdict.lines == [
        "release-gate: head VERSION 0.9.15 > base VERSION 0.9.14 and v0.9.15 is not tagged yet. OK."
    ]


def test_unchanged_version_fails_with_both_remedies():
    verdict = _gate(["hooks/a.sh", "skills/x/SKILL.md"], head="0.9.14")
    text = "\n".join(verdict.lines)
    assert not verdict.passed
    assert "head VERSION 0.9.14 is not greater than base VERSION 0.9.14" in text
    assert "  hooks/a.sh" in verdict.lines and "  skills/x/SKILL.md" in verdict.lines
    assert "Bump VERSION past 0.9.14" in text
    assert "'Main after 0.9.14 (unreleased)'" in text


def test_greater_but_tagged_fails():
    verdict = _gate(["hooks/a.sh"], tags=("v0.9.14", "v0.9.15"))
    assert not verdict.passed
    assert "v0.9.15 is already tagged" in verdict.lines[0]


def test_tagging_an_unrelated_version_changes_nothing():
    assert not _gate(["hooks/a.sh"], head="0.9.14", tags=("v0.9.9", "v0.9.14")).passed
    assert _gate(["hooks/a.sh"], tags=("v0.9.9", "v1.0.0")).passed


def test_head_equal_to_base_and_untagged_still_fails():
    assert not _gate(["hooks/a.sh"], head="0.9.14", tags=("v0.9.9",)).passed


def test_build_metadata_never_counts_as_a_bump():
    assert not _gate(["hooks/a.sh"], head="0.10.0+build.2", base="0.10.0+build.1").passed
    assert _gate(["hooks/a.sh"], head="0.10.1+build.1", base="0.10.0+build.1").passed


def test_no_tags_fails_closed():
    with pytest.raises(core.GateError, match=r"no v\* tags in this clone; fetch tags"):
        _gate(["hooks/a.sh"], tags=())


def test_non_semver_head_fails_closed_naming_the_ref():
    with pytest.raises(core.GateError, match=r"VERSION '0.9.x' at h is not a semver"):
        _gate(["hooks/a.sh"], head="0.9.x")


def test_read_errors_propagate():
    def unreadable(ref):
        raise core.GateError(f"could not read VERSION at {ref} (git show failed).")

    with pytest.raises(core.GateError, match="could not read VERSION at h"):
        core.decide(["hooks/a.sh"], "", ("h", "b"), unreadable, lambda: ["v1.0.0"])


def test_derive_plugin_paths_accepts_the_quoted_variable_forms():
    text = (
        '_b "$HOOKS_SRC"/quoted.sh x\n'
        '_b "${HOOKS_SRC}"/bracequoted.sh x\n'
        'y="$LIB_SRC"/qlib.sh\n'
        'z="${LIB_SRC}"/bqlib.sh\n'
    )
    paths = core.derive_plugin_paths(text, "X")
    for want in ("hooks/quoted.sh", "hooks/bracequoted.sh", "lib/qlib.sh", "lib/bqlib.sh"):
        assert want in paths


def test_build_metadata_on_head_does_not_dodge_the_tag_check():
    verdict = _gate(["hooks/a.sh"], head="0.9.15+hotfix", tags=("v0.9.14", "v0.9.15"))
    assert not verdict.passed
    assert "already tagged" in verdict.lines[0]
    assert not _gate(["hooks/a.sh"], head="0.9.15", tags=("v0.9.14", "v0.9.15+build.7")).passed


def test_a_tag_that_is_not_semver_is_ignored_by_the_tag_check():
    assert _gate(["hooks/a.sh"], tags=("v0.9.14", "vnext", "v0.9.x")).passed


@pytest.mark.parametrize("bad", ["01.2.3", "1.02.3", "1.2.03", "1.0.0-01", "1.0.0-rc.01"])
def test_parse_version_rejects_leading_zeros_naming_them(bad):
    with pytest.raises(core.GateError, match="leading zero"):
        core.parse_version(bad, "head")


@pytest.mark.parametrize("ok", ["0.0.0", "1.0.0-0", "1.0.0-0a", "1.0.0-a01", "1.0.0-rc.1", "1.0.0+001"])
def test_parse_version_accepts_zero_and_alphanumerics_with_zeros(ok):
    assert core.parse_version(ok, "head") == ok


def test_agents_dotfiles_never_ship_and_never_trip_the_gate():
    changed = ["agents/.draft.md", "agents/b.md", "hooks/a.sh"]
    assert core.classify_changed(changed, set()) == ["agents/b.md", "hooks/a.sh"]


def test_manifest_skills_reads_a_tree_listing():
    listing = [
        "skills/x/SKILL.md",
        "skills/y/references/SKILL.md",
        "skills/SKILL.md",
        "skills/z/skill.md",
        "skills/w/SKILL.md",
    ]
    assert core.manifest_skills(listing) == {"x", "w"}
