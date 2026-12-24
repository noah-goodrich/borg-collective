"""Sandbox for the watcher's impure rungs: a stub `gh` on PATH and a private HOME/state/config.

The stub is a real executable the code under test spawns, so the argv it builds, the exit codes it
tolerates and the stdout it parses are all exercised. Nothing here touches the real `gh`, the real
home directory or the real state root.
"""

from __future__ import annotations

import os
import stat
import subprocess
from pathlib import Path

import pytest

_STUB = r"""#!/bin/sh
d="$GH_STUB_DIR"
n=$(cat "$d/count" 2>/dev/null || echo 0)
n=$((n + 1))
echo "$n" > "$d/count"
{ printf 'CALL'; for a in "$@"; do printf '\037%s' "$(printf '%s' "$a" | tr '\n' '\036')"; done; printf '\n'; } >> "$d/calls.log"
case "$1 $2" in
  "api graphql") kind=graphql ;;
  "pr view")
    case "$*" in
      *"--json comments"*) kind=comments ;;
      *"--json state"*) kind=state ;;
      *) kind=other ;;
    esac ;;
  "pr comment")
    prev=""
    for a in "$@"; do
      if [ "$prev" = "--body" ]; then printf '%s' "$a" > "$d/posted-$n.txt"; fi
      prev="$a"
    done
    kind=post ;;
  *) kind=other ;;
esac
[ -f "$d/$kind.sleep" ] && exec sleep "$(cat "$d/$kind.sleep")"
[ -f "$d/$kind.out" ] && cat "$d/$kind.out"
exit "$(cat "$d/$kind.rc" 2>/dev/null || echo 0)"
"""


class GhStub:
    """Handle on the stub's canned responses and its call log."""

    def __init__(self, root: Path) -> None:
        self.root = root

    def respond(self, kind: str, out: str = "", rc: int = 0) -> None:
        """Set stdout and exit code for `graphql`, `comments`, `state` or `post`."""
        (self.root / f"{kind}.out").write_text(out, encoding="utf-8")
        (self.root / f"{kind}.rc").write_text(str(rc), encoding="utf-8")

    def hang(self, kind: str, seconds: int = 5) -> None:
        """Make the stub sleep instead of answering, so the caller's timeout is what ends the call."""
        (self.root / f"{kind}.sleep").write_text(str(seconds), encoding="utf-8")

    def calls(self) -> list[list[str]]:
        """Every invocation so far, as its argument list (embedded newlines restored)."""
        log = self.root / "calls.log"
        if not log.exists():
            return []
        return [
            [arg.replace("\x1e", "\n") for arg in line.split("\x1f")[1:]]
            for line in log.read_text(encoding="utf-8").split("\n")
            if line
        ]

    def posted(self) -> list[str]:
        """The `--body` of every `gh pr comment` call, in call order."""
        return [p.read_text(encoding="utf-8") for p in sorted(self.root.glob("posted-*.txt"))]


@pytest.fixture(name="gh")
def _gh(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> GhStub:
    stub_dir = tmp_path / "gh-stub"
    bin_dir = tmp_path / "bin"
    stub_dir.mkdir()
    bin_dir.mkdir()
    exe = bin_dir / "gh"
    exe.write_text(_STUB, encoding="utf-8")
    exe.chmod(exe.stat().st_mode | stat.S_IXUSR)
    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path / "config"))
    monkeypatch.setenv("BORG_DIR", str(tmp_path / "config" / "borg"))
    monkeypatch.setenv("GH_STUB_DIR", str(stub_dir))
    monkeypatch.setenv("PATH", f"{bin_dir}{os.pathsep}/usr/bin{os.pathsep}/bin")
    return GhStub(stub_dir)


def git_in(repo: Path, *args: str) -> None:
    """Run `git -C repo <args>`, raising on failure."""
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True)


def head_sha(repo: Path) -> str:
    """The full sha of `repo`'s HEAD."""
    out = subprocess.run(
        ["git", "-C", str(repo), "rev-parse", "HEAD"], check=True, capture_output=True, text=True
    )
    return out.stdout.strip()


@pytest.fixture(name="clone")
def _clone(tmp_path: Path) -> Path:
    """A local repository with one commit adding `f.txt`, for real tree comparisons."""
    path = tmp_path / "clone"
    path.mkdir()
    git_in(path, "init", "-q", "-b", "main")
    (path / "f.txt").write_text("one\n", encoding="utf-8")
    git_in(path, "add", "-A")
    git_in(path, "commit", "-q", "-m", "first")
    return path
