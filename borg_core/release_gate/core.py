"""Pure release-gate logic (#536). Takes text and lists, never runs git: `shell.py` gathers the facts.

A change that touches plugin content passes only when the PR carries the `unreleased` label, or head VERSION is
strictly greater than base VERSION (semver order, build metadata ignored) and v<head VERSION> is not tagged.

"Plugin content" is derived from scripts/build-plugin.sh itself: every $HOOKS_SRC/<file> and $LIB_SRC/<file> it names
(comment lines ignored), plus build-plugin.sh (it writes hooks.json) and what it globs for the other two: agents/*.md
(top level only) and every non-dotfile under skills/<name>/ where skills/<name>/SKILL.md exists. The skills rule needs
a tree lookup, so the glob over-selects and `classify_changed` narrows it with the set of skills that have a manifest.
"""

from __future__ import annotations

import re
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field

_NUM = r"(?:0|[1-9][0-9]*)"  # a numeric identifier: no leading zero (semver 2.0.0 items 2 and 9)
_ID = r"[0-9A-Za-z-]+"
_PRE = rf"(?:{_NUM}|[0-9]*[A-Za-z-][0-9A-Za-z-]*)"
SEMVER_RE = re.compile(rf"{_NUM}\.{_NUM}\.{_NUM}(-{_PRE}(\.{_PRE})*)?(\+{_ID}(\.{_ID})*)?")
LOOSE_SEMVER_RE = re.compile(rf"[0-9]+\.[0-9]+\.[0-9]+(-{_ID}(\.{_ID})*)?(\+{_ID}(\.{_ID})*)?")
UNRELEASED_LABEL = "unreleased"
SKILLS_GLOB = ":(glob)skills/*/**"
AGENTS_GLOB = ":(glob)agents/*.md"
MANIFEST_RE = re.compile(r"skills/([^/]+)/SKILL\.md")
BUILD_SCRIPT = "scripts/build-plugin.sh"


class GateError(Exception):
    """A named fail-closed step: the gate refuses to pass unchecked. The message omits the FAILED lead."""


@dataclass(frozen=True)
class Verdict:
    """`passed` picks the stream and exit code: pass prints `lines` on stdout, a failure prints them on stderr."""

    passed: bool
    lines: list[str] = field(default_factory=list)


def _scrape_sources(var: str, directory: str, code: str) -> list[str]:
    pattern = re.compile(rf"\${{?{var}}}?\"?/([A-Za-z0-9._-]+\.sh)")  # $V/x, ${{V}}/x, "$V"/x and "${{V}}"/x
    return [f"{directory}/{name}" for name in re.findall(pattern, code)]


def derive_plugin_paths(build_text: str, source: str) -> list[str]:
    """The pathspecs for plugin content, from build-plugin.sh text. `source` names where the text came from."""
    code = "\n".join(line for line in build_text.splitlines() if not line.lstrip().startswith("#"))
    hooks = _scrape_sources("HOOKS_SRC", "hooks", code)
    if len(hooks) == 0:
        raise GateError(f"derive plugin paths: no $HOOKS_SRC/<file> found in {source}.")
    libs = _scrape_sources("LIB_SRC", "lib", code)
    if len(libs) == 0:
        raise GateError(f"derive plugin paths: no $LIB_SRC/<file> found in {source}.")
    return sorted(set(hooks + libs + [SKILLS_GLOB, AGENTS_GLOB, BUILD_SCRIPT]))


def skill_name(path: str) -> str | None:
    """The `<name>` of a candidate `skills/<name>/...` path, or None when it is never plugin content.

    Never plugin content: outside skills/, a top-level skills/ file, or any path component starting with a dot.
    """
    if not path.startswith("skills/"):
        return None
    rest = path[len("skills/") :]
    if "/" not in rest or f"/{rest}".find("/.") != -1:
        return None
    return rest.split("/", 1)[0]


def skill_names_to_check(paths: Iterable[str]) -> set[str]:
    """The skill names whose SKILL.md the shell layer must look up (at head or base)."""
    return {name for name in (skill_name(p) for p in paths) if name}


def manifest_skills(tree_paths: Iterable[str]) -> set[str]:
    """The skill names that have a skills/<name>/SKILL.md among the paths of a tree listing."""
    return {m.group(1) for m in (MANIFEST_RE.fullmatch(p) for p in tree_paths) if m}


def classify_changed(paths: Iterable[str], skills_with_manifest: set[str]) -> list[str]:
    """The changed paths that are plugin content.

    The pathspec already selected them. It over-selects what build-plugin.sh's bash globs skip: skills without a
    SKILL.md (narrowed here by `skills_with_manifest`) and agents/ dotfiles (bash's `*.md` skips them, git's does not).
    """
    kept: list[str] = []
    for path in paths:
        if not path:
            continue
        if path.startswith("agents/") and path.rsplit("/", 1)[-1].startswith("."):
            continue
        if path.startswith("skills/") and skill_name(path) not in skills_with_manifest:
            continue
        kept.append(path)
    return kept


def parse_version(raw: str, ref: str) -> str:
    """The VERSION text with all whitespace removed, validated as semver. `ref` names where it was read."""
    version = "".join(raw.split())
    if version == "":
        raise GateError(f"VERSION at {ref} is empty; refusing to pass unchecked.")
    if not SEMVER_RE.fullmatch(version):
        if LOOSE_SEMVER_RE.fullmatch(version):
            raise GateError(f"VERSION '{version}' at {ref} has a numeric identifier with a leading zero; refusing.")
        raise GateError(
            f"VERSION '{version}' at {ref} is not a semver (X.Y.Z, X.Y.Z-pre or X.Y.Z+build); refusing to pass."
        )
    return version


def _cmp(a: float | str | bytes, b: float | str | bytes) -> int:
    return (a > b) - (a < b)  # type: ignore[operator]


def _cmp_ident(a: str, b: str) -> int:
    """Semver identifier order: numeric below alphanumeric, numerics by value, text by byte."""
    a_num, b_num = a.isascii() and a.isdigit(), b.isascii() and b.isdigit()
    if a_num and b_num:
        return _cmp(int(a), int(b))
    if a_num:
        return -1
    if b_num:
        return 1
    return _cmp(a.encode(), b.encode())


def compare_semver(a: str, b: str) -> int:
    """-1, 0 or 1 by semver precedence. Both must match SEMVER_RE. Build metadata (+...) is ignored."""
    a, b = a.split("+", 1)[0], b.split("+", 1)[0]
    core_a, _, pre_a = a.partition("-")
    core_b, _, pre_b = b.partition("-")
    for x, y in zip(core_a.split("."), core_b.split(".")):
        c = _cmp_ident(x, y)
        if c:
            return c
    if not pre_a and not pre_b:
        return 0
    if not pre_a:
        return 1
    if not pre_b:
        return -1
    ids_a, ids_b = pre_a.split("."), pre_b.split(".")
    for x, y in zip(ids_a, ids_b):
        c = _cmp_ident(x, y)
        if c:
            return c
    return _cmp(len(ids_a), len(ids_b))


def has_label(labels: str, wanted: str = UNRELEASED_LABEL) -> bool:
    """True when `wanted` is one of the comma separated labels, compared stripped and case-folded."""
    return wanted.strip().casefold() in (label.strip().casefold() for label in labels.split(","))


def _is_tagged(version: str, tags: list[str]) -> bool:
    """True when a v* tag has the same precedence as `version` (build metadata ignored on both sides)."""
    for tag in tags:
        candidate = tag[1:]
        if SEMVER_RE.fullmatch(candidate) and compare_semver(candidate, version) == 0:
            return True
    return False


def _failure(changed: list[str], reason: str, base_version: str) -> Verdict:
    return Verdict(
        False,
        [
            f"release-gate FAILED: this change edits plugin content, and {reason}.",
            "The plugin mirror is built from the tag, so these edits would sit on main unshipped and every "
            "'borg setup' would print DRIFT (#466, #521).",
            "Plugin files changed:",
            *[f"  {p}" for p in changed],
            "Do ONE of:",
            f"  1. Bump VERSION past {base_version} in this PR, to a version no tag uses yet (a release PR).",
            "  2. Add the label 'unreleased' to this PR. The label alone passes the gate; it is recommended (not "
            f"checked) that you also list the PR under the 'Main after {base_version} (unreleased)' section of "
            "docs/upgrading.md.",
        ],
    )


def decide(
    changed: list[str],
    labels: str,
    refs: tuple[str, str],
    read_version: Callable[[str], str],
    read_tags: Callable[[], list[str]],
) -> Verdict:
    """The verdict. `refs` is (head, base); `read_version(ref)` returns that ref's VERSION text and `read_tags` the
    v* tags. Both are called only when the verdict needs them, so a PR with no plugin content (or the label) never
    reads VERSION. Either may raise GateError, which the caller turns into a fail-closed exit.
    """
    head_ref, base_ref = refs
    if not changed:
        return Verdict(True, ["release-gate: no plugin content changed. OK."])
    if has_label(labels):
        return Verdict(True, ["release-gate: plugin content changed, accepted by the 'unreleased' label. OK."])
    head = parse_version(read_version(head_ref), head_ref)
    base = parse_version(read_version(base_ref), base_ref)
    tags = read_tags()
    if len(tags) == 0:
        raise GateError("no v* tags in this clone; fetch tags (actions/checkout with fetch-depth: 0 does).")
    if compare_semver(head, base) != 1:
        reason = f"head VERSION {head} is not greater than base VERSION {base}"
    elif _is_tagged(head, tags):
        reason = f"head VERSION {head} is greater than base VERSION {base}, but v{head} is already tagged"
    else:
        return Verdict(
            True, [f"release-gate: head VERSION {head} > base VERSION {base} and v{head} is not tagged yet. OK."]
        )
    return _failure(changed, reason, base)
