"""The git side of the release gate: gathers the facts `core` judges. Every failure is a named GateError."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

from borg_core.release_gate.core import BUILD_SCRIPT, GateError, derive_plugin_paths, skill_names_to_check


def _git(root: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True, check=False)


def repo_root() -> Path:
    """RELEASE_GATE_ROOT, else the enclosing git work tree."""
    override = os.environ.get("RELEASE_GATE_ROOT")
    if override:
        return Path(override)
    done = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=False)
    if done.returncode != 0:
        raise GateError("find the repository: git rev-parse --show-toplevel failed.")
    return Path(done.stdout.strip())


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
        source, text = str(build), build.read_text()
    return derive_plugin_paths(text, source)


def diff_names(root: Path, base: str, head: str, pathspecs: list[str]) -> list[str]:
    """Paths changed on head since the merge base, narrowed by `pathspecs`."""
    done = _git(root, "diff", "--name-only", "-z", f"{base}...{head}", "--", *pathspecs)
    if done.returncode != 0:
        raise GateError(f"could not diff {base}...{head} (git diff failed); refusing to pass unchecked.")
    return [p for p in done.stdout.split("\0") if p]


def skills_with_manifest(root: Path, base: str, head: str, paths: list[str]) -> set[str]:
    """The skill names among `paths` whose skills/<name>/SKILL.md exists at head or base (a deleted skill counts)."""
    return {
        name
        for name in skill_names_to_check(paths)
        if any(_git(root, "cat-file", "-e", f"{ref}:skills/{name}/SKILL.md").returncode == 0 for ref in (head, base))
    }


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
