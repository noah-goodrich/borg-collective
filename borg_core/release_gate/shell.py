"""The git side of the release gate: gathers the facts `core` judges. Every failure is a named GateError."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

from borg_core.release_gate.core import (
    BUILD_SCRIPT,
    GateError,
    derive_plugin_paths,
    manifest_skills,
    skill_names_to_check,
)


def _git(root: Path, *args: str) -> subprocess.CompletedProcess[str]:
    step = f"git {args[0]}"
    try:
        return subprocess.run(["git", "-C", str(root), *args], capture_output=True, encoding="utf-8", check=False)
    except OSError as exc:  # FileNotFoundError: git is not installed or not on PATH
        raise GateError(f"{step}: could not run git ({exc}); refusing to pass unchecked.") from exc
    except UnicodeDecodeError as exc:
        raise GateError(f"{step}: output is not UTF-8 ({exc}); refusing to pass unchecked.") from exc


def repo_root() -> Path:
    """The repository to judge: RELEASE_GATE_ROOT. scripts/release-gate.sh always sets it from its own location
    (an inherited value is overwritten), so the wrapper judges the repository it lives in; tests that judge a
    throwaway repository call this module with the variable set.

    Never the caller's working directory: run from inside another repository, that would judge the wrong one.
    """
    root = os.environ.get("RELEASE_GATE_ROOT")
    if not root:
        raise GateError("find the repository: RELEASE_GATE_ROOT is not set (scripts/release-gate.sh sets it).")
    return Path(root)


def plugin_paths(root: Path, ref: str = "") -> list[str]:
    """The pathspecs, from build-plugin.sh at `ref` (the PR head) or, with no ref, from the working tree."""
    if ref:
        source = f"{ref}:{BUILD_SCRIPT}"
        done = _git(root, "show", source)
        if done.returncode != 0:
            raise GateError(f"derive plugin paths: could not read {source} (git show failed).")
        text = done.stdout
    else:
        build = root / BUILD_SCRIPT
        if not build.is_file():
            raise GateError(f"derive plugin paths: {build} is missing.")
        source = str(build)
        try:
            text = build.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as exc:
            raise GateError(f"derive plugin paths: could not read {build} ({exc}).") from exc
    return derive_plugin_paths(text, source)


def diff_names(root: Path, base: str, head: str, pathspecs: list[str]) -> list[str]:
    """Paths changed on head since the merge base, narrowed by `pathspecs`."""
    done = _git(root, "diff", "--name-only", "--no-renames", "-z", f"{base}...{head}", "--", *pathspecs)
    if done.returncode != 0:
        raise GateError(f"could not diff {base}...{head} (git diff failed); refusing to pass unchecked.")
    return [p for p in done.stdout.split("\0") if p]


def _manifest_skills_at(root: Path, ref: str) -> set[str]:
    """The skill names that have a skills/<name>/SKILL.md at `ref`: one `git ls-tree`, any failure is named."""
    done = _git(root, "ls-tree", "-r", "--name-only", "-z", ref, "--", "skills")
    if done.returncode != 0:
        raise GateError(f"could not list skills/ at {ref} (git ls-tree failed); refusing to pass unchecked.")
    return manifest_skills(done.stdout.split("\0"))


def skills_with_manifest(root: Path, base: str, head: str, paths: list[str]) -> set[str]:
    """The skill names among `paths` whose skills/<name>/SKILL.md exists at head or base (a deleted skill counts)."""
    names = skill_names_to_check(paths)
    if not names:
        return set()
    return names & (_manifest_skills_at(root, head) | _manifest_skills_at(root, base))


def read_version(root: Path, ref: str) -> str:
    """The raw VERSION text at `ref`."""
    done = _git(root, "show", f"{ref}:VERSION")
    if done.returncode != 0:
        raise GateError(f"could not read VERSION at {ref} (git show failed).")
    return done.stdout


def version_tags(root: Path) -> list[str]:
    """Every v* tag in the clone."""
    done = _git(root, "tag", "-l", "v*")
    if done.returncode != 0:
        raise GateError("could not list tags (git tag failed); refusing to pass unchecked.")
    return done.stdout.split()
