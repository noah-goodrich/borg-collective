"""Thin I/O: find a session's transcripts, read them, and ask `gh` for the PR list."""

from __future__ import annotations

import json
import os
from pathlib import Path

from borg_core.gh import shell as gh
from borg_core.gh.shell import GhError
from borg_core.spend.core import pr_repositories
from borg_core.spend.parse import PR_URL, Transcript, parse_transcript


class SpendError(RuntimeError):
    """A usage or discovery failure the CLI reports by name and exits 2 on."""


def default_projects_dir() -> Path:
    """`$CLAUDE_CONFIG_DIR/projects`, else `$HOME/.claude/projects`."""
    base = os.environ.get("CLAUDE_CONFIG_DIR")
    return Path(base) / "projects" if base else Path.home() / ".claude" / "projects"


def find_session(projects_dir: Path, prefix: str) -> tuple[Path, list[Path]]:
    """The main transcript whose uuid starts with `prefix`, and its subagent transcripts at any depth.

    Direct and workflow-nested agents both count. Refuses 0 or 2+ matches.
    """
    if not prefix:
        raise SpendError("--session needs a session id or prefix")
    found = sorted(p for p in projects_dir.glob(f"*/{prefix}*.jsonl") if p.is_file())
    if not found:
        raise SpendError(f"no session matches '{prefix}' under {projects_dir}")
    if len(found) > 1:
        raise SpendError(f"session prefix '{prefix}' is ambiguous: " + ", ".join(p.stem for p in found))
    main = found[0]
    return main, sorted((main.parent / main.stem / "subagents").rglob("agent-*.jsonl"))


def _entries(path: Path):
    with path.open(encoding="utf-8", errors="replace") as handle:
        for line in handle:
            try:
                yield json.loads(line)
            except ValueError:
                continue


def _agent_type(path: Path) -> str:
    try:
        meta = json.loads(path.with_suffix(".meta.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return "unknown"
    kind = meta.get("agentType") if isinstance(meta, dict) else None
    return kind if isinstance(kind, str) and kind else "unknown"


def load_session(main: Path, agents: list[Path]) -> list[Transcript]:
    """Parse the main transcript and every subagent transcript."""
    path = main
    try:
        out = [parse_transcript(_entries(main), main.stem)]
        for path in agents:
            out.append(parse_transcript(_entries(path), path.stem, agent=True, agent_type=_agent_type(path)))
    except OSError as exc:
        raise SpendError(f"cannot read transcript {path}: {exc.strerror or exc}") from exc
    return out


LIST_LIMIT = 200


def listed_prs(prs: list[str], start: str, end: str) -> tuple[list[str], list[str], list[str]]:
    """What `gh pr list` shows over the window: (PR URLs, repositories asked, repositories whose list hit the limit).

    Only the repositories the transcripts opened PRs in are asked: nothing in a transcript names the others without
    guessing, so a PR the transcripts missed in any other repository cannot show up here.
    """
    urls: list[str] = []
    repos = pr_repositories(prs)
    truncated: list[str] = []
    for repo in repos:
        argv = ["pr", "list", "--repo", repo, "--state", "all", "--author", "@me", "--limit", str(LIST_LIMIT)]
        code, out, err = gh.run([*argv, "--search", f"created:{start}..{end}", "--json", "url"])
        if code != 0:
            raise SpendError(f"gh pr list failed for {repo}: {err.strip()}")
        rows = json.loads(out or "[]")
        if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
            raise GhError(f"gh pr list for {repo} did not return a list of objects")
        if len(rows) >= LIST_LIMIT:
            truncated.append(repo)
        urls += [row["url"] for row in rows if isinstance(row.get("url"), str) and PR_URL.match(row["url"])]
    return urls, repos, truncated
