"""Thin `subprocess` wrapper around `gh`. Argv lists only, never a shell string."""

from __future__ import annotations

import json
import subprocess

VIEW_FIELDS = "statusCheckRollup,headRefOid,mergeStateStatus,state,mergeCommit"


class GhError(RuntimeError):
    """`gh` could not be run or exited non-zero where the caller needed it to succeed."""


GH_TIMEOUT = 120.0


def run(argv: list[str]) -> tuple[int, str, str]:
    """Run `gh` with `argv`; return (returncode, stdout, stderr). Timeout or missing `gh` raises GhError."""
    try:
        proc = subprocess.run(["gh", *argv], capture_output=True, text=True, check=False, timeout=GH_TIMEOUT)
    except subprocess.TimeoutExpired as exc:
        raise GhError(f"gh {' '.join(argv[:2])} timed out after {GH_TIMEOUT:g}s") from exc
    except OSError as exc:
        raise GhError(f"cannot run gh: {exc}") from exc
    return proc.returncode, proc.stdout, proc.stderr


def _repo(repo: str) -> list[str]:
    return ["--repo", repo] if repo else []


def view(n: int, repo: str = "") -> dict:
    """Fetch the gate-relevant JSON fields of PR `n`."""
    rc, out, err = run(["pr", "view", str(n), "--json", VIEW_FIELDS, *_repo(repo)])
    if rc != 0:
        raise GhError(f"gh pr view {n} failed: {err.strip() or out.strip()}")
    try:
        doc: dict = json.loads(out)
    except ValueError as exc:
        raise GhError(f"gh pr view {n} returned non-JSON output") from exc
    return doc


def update_branch(n: int, repo: str = "", rebase: bool = True) -> tuple[int, str]:
    """Bring PR `n` up to date with its base branch (a rebase, or a merge when `rebase` is False)."""
    rc, out, err = run(["pr", "update-branch", str(n), *(["--rebase"] if rebase else []), *_repo(repo)])
    return rc, (err or out).strip()


def required_names(n: int, repo: str = "") -> set[str]:
    """Names of the checks branch protection requires on PR `n`. No required checks gives an empty set."""
    rc, out, err = run(["pr", "checks", str(n), "--required", "--json", "name", *_repo(repo)])
    if out.strip():  # gh exits 1 or 8 for failing or pending checks and still prints the list
        try:
            return {item["name"] for item in json.loads(out)}
        except (ValueError, KeyError, TypeError) as exc:
            raise GhError(f"gh pr checks {n} --required returned unreadable output") from exc
    if "no required checks" in err.lower():
        return set()
    raise GhError(f"gh pr checks {n} --required failed (exit {rc}): {err.strip()}")


def repo_settings(repo: str = "") -> dict:
    """Which merge methods the repository allows (`squashMergeAllowed`, `mergeCommitAllowed`, `rebaseMergeAllowed`)."""
    fields = "squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed"
    rc, out, err = run(["repo", "view", *([repo] if repo else []), "--json", fields])
    if rc != 0:
        raise GhError(f"gh repo view failed: {err.strip() or out.strip()}")
    try:
        doc: dict = json.loads(out)
    except ValueError as exc:
        raise GhError("gh repo view returned non-JSON output") from exc
    return doc


def diff(n: int, repo: str = "") -> str:
    """The text of `gh pr diff` for PR `n`; empty when gh failed (GitHub refuses a too-large diff)."""
    rc, out, _err = run(["pr", "diff", str(n), *_repo(repo)])
    return out if rc == 0 else ""


def patch_id(text: str) -> str:
    """`git patch-id --verbatim` of `text` (whitespace kept); empty for an empty diff or when git fails."""
    if not text.strip():
        return ""
    try:
        proc = subprocess.run(
            ["git", "patch-id", "--verbatim"],
            input=text,
            capture_output=True,
            text=True,
            check=False,
            timeout=GH_TIMEOUT,
        )
    except (OSError, subprocess.TimeoutExpired):
        return ""
    words = proc.stdout.split()
    return words[0] if proc.returncode == 0 and words else ""


def comment_bodies(n: int, repo: str = "") -> list[str]:
    """The bodies of every comment on PR `n`, oldest first."""
    rc, out, err = run(["pr", "view", str(n), "--json", "comments", *_repo(repo)])
    if rc != 0:
        raise GhError(f"gh pr view {n} failed: {err.strip() or out.strip()}")
    try:
        return [str(c.get("body") or "") for c in json.loads(out).get("comments") or []]
    except (ValueError, AttributeError) as exc:
        raise GhError(f"gh pr view {n} returned unreadable comments") from exc


def post_comment(n: int, body: str, repo: str = "") -> None:
    """Post `body` as a comment on PR `n`."""
    rc, out, err = run(["pr", "comment", str(n), "--body", body, *_repo(repo)])
    if rc != 0:
        raise GhError(f"gh pr comment {n} failed: {err.strip() or out.strip()}")


def rerun_failed(run_id: str, repo: str = "") -> tuple[int, str]:
    """Re-run the failed jobs of workflow run `run_id`; return (returncode, message)."""
    rc, out, err = run(["run", "rerun", run_id, "--failed", *_repo(repo)])
    return rc, (err or out).strip()


def merge(n: int, head: str, method: str = "squash", repo: str = "", delete_branch: bool = True) -> tuple[int, str]:
    """Merge PR `n` only if its head is still `head`; return (returncode, message)."""
    flags = ["--delete-branch"] if delete_branch else []
    rc, out, err = run(["pr", "merge", str(n), f"--{method}", *flags, "--match-head-commit", head, *_repo(repo)])
    return rc, (err or out).strip()
