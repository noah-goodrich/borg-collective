"""The recall retro loop (R2d): a Stop hook tells a session about the misses `usage.py` writes; retros run on pickup.

Directive: docs/plans/directives/2026-12-10-past-session-recall-catalog.md, "Retros: every miss gets a root cause".

    <state>/recall-eval/misses.jsonl   the queue (usage.log_miss)
    <state>/recall-eval/retros.jsonl   the ledger: one row per signature a retro was started or finished for
    <state>/recall-eval/golden.jsonl   private golden set; `done` appends the retro's row (never committed)

THE HOOK (`hooks/borg-recall-retro.sh` runs `python3 -m borg_core.recall.retro hook`) reads the Stop payload and ASKS,
never commands: when this session's own organic misses have no retro and no note yet, it prints a short non-blocking
`systemMessage` saying how many are pending and that `borg recall retro pending --briefs` shows them with their retro
briefs. It never blocks the stop and never orders a spawn; a person or the Queen picks a retro up when they choose. A
`noted` ledger row is written BEFORE the message is printed, so a repeat stop stays quiet, and a ledger that cannot be
written means no message. A payload with `stop_hook_active` is never noted. Misses are deduped by `signature` across
every session and by `miss_class` (one search episode in one session is one pending item).

FRESHNESS: when the checkout this code runs from is behind origin/main (local refs only: no fetch, a few ms, any git
error means no line), the note and `retro pending` lead with one line saying so. A miss logged by a stale checkout may
already be fixed on main; the line is printed once per listing, not stamped on each miss.

MISSES WITH NO RETRO stay in `pending()` and show on `borg link` for the Queen.
So does a `started` row with no `done` row after STALE_AFTER_HOURS.

FAILS OPEN: `BORG_RECALL_RETRO=0`, `BORG_NO_SESSION_HOOKS=1`, a headless entrypoint (sdk-*), a missing log, a torn line
and any crash print nothing and exit 0.

CLI: `retro hook` (stdin payload), `retro pending [--briefs]` (the unreviewed misses, one line each, then each brief),
and
`retro done <signature> --pr <url> --q <words> --expect <pointer>...` which the retro nanoprobe runs last.
"""

from __future__ import annotations

import argparse
import calendar
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

from borg_core import paths
from borg_core.recall import usage

SHOWN_MAX = 3
# A `started` row with no `done` row this old counts as unreviewed again; a
# fresher one is still in flight.
STALE_AFTER_HOURS = 24
# The source tree the hook runs from (BORG_ROOT when set), so a brief names this machine's checkout.
REPOSITORY = os.environ.get("BORG_ROOT") or str(Path(__file__).resolve().parents[2])
WORKTREES = "${XDG_STATE_HOME:-$HOME/.local/state}/borg/worktrees/borg-collective"
# A `done` row with a PR keeps its miss class covered this long (the PR is presumed open; a merged fix stops the miss).
OPEN_PR_DAYS = 7
# Query misses (zero_hit, reworded) of one session no further apart than this are one search episode.
EPISODE_SECONDS = usage.REFORMULATION_SECONDS
# Path parts that make a deny miss one class: the same false positive reaches the hook as many different commands.
_CLASS_PARTS = ("tool-results", "memory", "workflows")
_PROJECT_PATH = re.compile(r"(?:\.claude|CLAUDE_CONFIG_DIR\}?)/projects/([^\s'\"|;)]*)")
_CLIMB = re.compile(r"/\.\.(?=[/\s'\"|;)]|$)")
ROOT_CAUSES = (
    "not archived",
    "not indexed, or a stale sync",
    "the extractor drops that content",
    "tokenizing",
    "ranked below the top 5",
    "query terms",
    "deny message unclear",
)
SHELL_RULES = (
    "- Write pipes and `;`/`&&` chains as plain commands (matched per subcommand); `bash -c` only for genuine "
    "control flow\n"
    "- Use `run-in /path command` instead of `cd /path && command`\n"
    "- Use absolute paths, never `~` (e.g. `/Users/noah/dev` not `~/dev`)\n"
    "- No `$()` command substitution in Bash tool calls; use parameter expansion or pipes\n"
    "- Genuine deletions use literal paths; never respell the removal word or script around the check\n"
    "- No inline `#` comments in one-liner bash commands\n"
    "- Read files with Read; search with Grep and Glob where your tool list has them, else `grep`/`find` through Bash "
    "with tight patterns and a named path\n"
    "- Never put backticks or `$(` inside an unquoted heredoc or a double-quoted string; for PR/commit bodies use "
    "`<<'EOF'` or `--body-file`"
)


def retros_path() -> Path:
    """``<state>/recall-eval/retros.jsonl``."""
    return paths.state_root() / "recall-eval" / "retros.jsonl"


def golden_path() -> Path:
    """``<state>/recall-eval/golden.jsonl``, the private golden set."""
    return paths.state_root() / "recall-eval" / "golden.jsonl"


def _read(path: Path) -> list[dict[str, Any]]:
    """Every parseable object line of a jsonl file; a missing file or a torn line is skipped."""
    rows: list[dict[str, Any]] = []
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                try:
                    row = json.loads(line)
                except ValueError:
                    continue
                if isinstance(row, dict):
                    rows.append(row)
    except OSError:
        pass
    return rows


def _append(path: Path, row: dict[str, Any]) -> bool:
    """Append one row; False when it could not be written."""
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(row, ensure_ascii=False, separators=(",", ":")) + "\n")
    except OSError:
        return False
    return True


def _epoch(ts: Any) -> float | None:
    """Seconds since the epoch for a `YYYY-MM-DDTHH:MM:SSZ` stamp, or None when it does not parse."""
    try:
        return float(calendar.timegm(time.strptime(str(ts), "%Y-%m-%dT%H:%M:%SZ")))
    except ValueError:
        return None


def _handled() -> set[Any]:
    """Signatures a retro is finished for or still running on: a `done` row, or a `started` row fresher than the window.

    A `started` row with no parseable stamp counts as stale, so it cannot hide a miss for good.
    """
    cutoff = time.time() - STALE_AFTER_HOURS * 3600
    done: set[Any] = set()
    newest_start: dict[Any, float] = {}
    for row in _read(retros_path()):
        sig = row.get("signature")
        if row.get("state") == "done":
            done.add(sig)
        elif row.get("state") == "started":
            newest_start[sig] = max(newest_start.get(sig, 0.0), _epoch(row.get("ts")) or 0.0)
    return done | {sig for sig, at in newest_start.items() if at >= cutoff}


_QUERY_KINDS = ("zero_hit", "reworded")


def _episodes(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Tag each query miss with its search episode: a run of one session's query misses, each within EPISODE_SECONDS of
    the one before it (the user refining a search, whatever the new terms).

    Episodes CHAIN: the gap is measured from the previous miss, not from the episode's first, so a long run of misses
    each under EPISODE_SECONDS apart stays one episode (and one pending item), however long the run lasts.
    """
    last: dict[Any, tuple[float, str]] = {}
    for row in rows:
        if row.get("kind") not in _QUERY_KINDS:
            continue
        sid, at = row.get("session_id"), _epoch(row.get("ts"))
        if at is None or sid in (None, "", "unknown"):
            continue
        prev = last.get(sid)
        key = prev[1] if prev and 0 <= at - prev[0] <= EPISODE_SECONDS else f"query:{sid}:{row.get('ts')}"
        last[sid] = (at, key)
        row["episode"] = key
    return rows


def _misses() -> list[dict[str, Any]]:
    """The misses log with each query miss tagged by its search episode."""
    return _episodes(_read(usage.misses_path()))


def miss_class(miss: dict[str, Any]) -> str | None:
    """The class of a miss, or None when it has none.

    A deny miss: the non-transcript path parts and file extension its target names (``deny:tool-results.txt``), or None
    when it names neither (a plain transcript read). A query miss (zero_hit, reworded): its search episode
    (``query:<session>:<start>``), set by `_episodes`, so one episode in one session is one class.
    """
    if miss.get("kind") in _QUERY_KINDS:
        return str(miss["episode"]) if miss.get("episode") else None
    target = str(miss.get("target") or "")
    if miss.get("kind") not in ("deny", "override") or not target:
        return None
    found = _PROJECT_PATH.search(target)
    if not found:
        return None
    path = found[1]
    parts = [p for p in _CLASS_PARTS if f"{p}/" in f"{path}/"]
    if _CLIMB.search(f"/{path}"):
        parts.append("climb")
    ext = os.path.splitext(path.rstrip("/"))[1]
    ext = "" if ext.startswith(".jsonl") else ext
    return f"deny:{'+'.join(parts)}{ext}" if parts or ext else None


def _covered_classes() -> set[str]:
    """Miss classes that already have a retro in flight (a fresh `started` row) or an open PR (a `done` row with a `pr`
    inside OPEN_PR_DAYS). A new miss of such a class is recorded but starts no further worker or PR."""
    now = time.time()
    by_sig = {r.get("signature"): miss_class(r) for r in _misses()}
    covered: set[str] = set()
    for row in _read(retros_path()):
        state, at = row.get("state"), _epoch(row.get("ts")) or 0.0
        live = state == "started" and at >= now - STALE_AFTER_HOURS * 3600
        open_pr = state == "done" and row.get("pr") and at >= now - OPEN_PR_DAYS * 86400
        if (live or open_pr) and (cls := by_sig.get(row.get("signature"))):
            covered.add(cls)
    return covered


def pending() -> list[dict[str, Any]]:
    """Organic misses with no live retro, oldest first, one per `signature` (the first occurrence).

    "No live retro" is no `done` row and no `started` row inside STALE_AFTER_HOURS, and no retro on another miss of the
    same class (`miss_class`) that is in flight or has an open PR. Query misses of one search episode in one session
    collapse to the first.
    """
    handled = _handled()
    covered = _covered_classes()
    seen_signatures: set[Any] = set()
    seen_episodes: set[str] = set()
    rows: list[dict[str, Any]] = []
    for row in _misses():
        sig = row.get("signature")
        if not sig or sig in handled or sig in seen_signatures or row.get("origin") != "organic":
            continue
        cls = miss_class(row)
        episode = row.get("episode")
        if cls and (cls in covered or (episode and cls in seen_episodes)):
            continue
        seen_signatures.add(sig)
        if episode and cls:
            seen_episodes.add(cls)
        rows.append(row)
    return rows


def _noted() -> set[Any]:
    """Signatures a session was already told about (a `noted` ledger row)."""
    return {r.get("signature") for r in _read(retros_path()) if r.get("state") == "noted"}


def mine(session_id: str) -> list[dict[str, Any]]:
    """This session's pending misses it has not been told about, one per class."""
    if not session_id or session_id == "unknown":
        return []
    told = _noted()
    found: list[dict[str, Any]] = []
    classes: set[str] = set()
    for row in pending():
        cls = miss_class(row)
        if row.get("session_id") == session_id and row["signature"] not in told and (not cls or cls not in classes):
            found.append(row)
            classes.add(cls or "")
    return found


def _subject(miss: dict[str, Any]) -> str:
    return str(miss.get("terms") or miss.get("target") or "")


def _prior_line(miss: dict[str, Any]) -> str:
    """The brief's line naming the empty first query of a reworded miss, or nothing."""
    return f"- first query (found nothing): {miss['prior']}\n" if miss.get("prior") else ""


def brief(miss: dict[str, Any]) -> str:
    """The prompt for one retro nanoprobe. One deliverable: a fix PR that carries its own proof."""
    sig = str(miss.get("signature", ""))
    branch = f"fix/recall-retro-{sig[:8]}"
    causes = "; ".join(ROOT_CAUSES)
    return (
        f"Repository: borg-collective at {REPOSITORY} (registry name `borg-collective`). Branch: `{branch}`.\n"
        f"Create your own worktree under {WORKTREES}/ for it, work only there, open a PR, then remove the worktree by "
        f"its literal path. Never touch the main checkout. Never use `git stash` (no stash, pop, apply or drop): the "
        f"stash is one ref shared by every worktree, so a pop can take another worker's entry. Commit work in progress "
        f'on your own branch (`git commit -q -m "wip: ..."`) or save a patch file inside your worktree. Changes in '
        f"your worktree that you did not make: report them and leave them alone.\n\n"
        f"## Task\n"
        f"Retro for one past-session recall miss: reproduce it, find its root cause and fix it in one PR. The miss "
        f"(from `<state>/recall-eval/misses.jsonl`):\n"
        f"- kind: {miss.get('kind')} (deny: a hand read of past transcripts was refused; override: the same under "
        f"BORG_RECALL_DENY=0; zero_hit: a query found nothing; reworded: a second query within 2 minutes with no "
        f"show, after one that found nothing)\n"
        f"- {'terms' if 'terms' in miss else 'target'}: {_subject(miss)}\n"
        f"{_prior_line(miss)}"
        f"- session: {miss.get('session_id')}, cwd: {miss.get('cwd')}, at {miss.get('ts')}, signature: {sig}\n\n"
        f"Steps:\n"
        f"0. Branch from a fresh main, never from local HEAD: `git -C {REPOSITORY} fetch -q origin`, then create your "
        f"worktree from `origin/main`. The checkout this miss came from may be behind, and the bug may already be "
        f"fixed on main.\n"
        f"1. Reproduce on that worktree before you write any fix: from the worktree, run `PYTHONPATH=. python3 -m "
        f"borg_core.recall.cli <words>` (the `borg` on PATH runs the main checkout's code, not the worktree's) with "
        f"the original words (and the rewording that did answer, if the transcript at "
        f"{miss.get('transcript_path')} shows one) and say what came back. If it does not reproduce on origin/main, "
        f"stop: record it with `borg recall retro done {sig} --note "
        f'"<already fixed on main, or not archived>"` and open no PR.\n'
        f"2. Classify the root cause as exactly one of: {causes}.\n"
        f"3. Fix it in {REPOSITORY}'s code (borg_core/recall/), with a test that fails before the fix. A change to the "
        f"extractor or the ranking must not lower recall@5 on either golden set; put the private result in the PR "
        f"body.\n"
        f"4. Open the PR (title `fix(recall): <cause> (retro {sig[:8]}, #649)`), do not merge it. The PR body and "
        f"commits are public: keep session IDs, local paths and private names out of them.\n"
        f'5. Record it: `borg recall retro done {sig} --pr <PR URL> --q "<the original words>" --expect <pointer> '
        f"[--expect <pointer> ...] [--key <regex>] --repo <repository>`. This appends the `golden.jsonl` row "
        f"(`id`, `q`, `expect`, `key`, `miss`, `repo`, `retro`) and marks the miss reviewed. `expect` is the pointers "
        f"that answered it; `key` is a regex for the answer probe such as a PR number.\n\n"
        f"Return: PR URL, the root cause, the golden row id. Final report under 600 chars.\n\n"
        f"## Shell rules\n{SHELL_RULES}"
    )


def commits_behind() -> int:
    """How many commits origin/main has that this checkout's HEAD lacks, from local refs only.

    No fetch and no network: the Stop hook runs at every stop in every session, and `rev-list --count` over two local
    refs costs a few ms, so the answer is not cached. Any git error (no git, not a checkout, no origin/main, a timeout,
    odd output) is 0, so the check fails open and quiet.
    """
    try:
        done = subprocess.run(
            ["git", "-C", REPOSITORY, "rev-list", "--count", "HEAD..origin/main"],
            capture_output=True,
            text=True,
            timeout=2,
            check=False,
        )
        return max(int(done.stdout.strip()), 0) if done.returncode == 0 else 0
    except (OSError, ValueError, subprocess.SubprocessError):
        return 0


def freshness_line() -> str:
    """One plain line when this checkout is behind origin/main, else an empty string."""
    behind = commits_behind()
    if not behind:
        return ""
    return f"{behind} commit{'' if behind == 1 else 's'} behind origin/main, pull before reviewing misses."


def note(count: int) -> str:
    """The Stop note: how many misses wait and where to read them. A question to the person, not an order."""
    plural = "" if count == 1 else "es"
    return (
        f"{count} past-session recall miss{plural} pending review. Run `borg recall retro pending --briefs` to see "
        f"them and their retro briefs when you choose."
    )


def verdict(payload: dict[str, Any]) -> dict[str, str] | None:
    """The non-blocking Stop note for this payload, or None. Records the `noted` rows before answering."""
    if payload.get("stop_hook_active"):
        return None
    session_id = payload.get("session_id")
    if not isinstance(session_id, str):
        return None
    misses = mine(session_id)
    if not misses:
        return None
    now = usage.now_iso()
    rows = [{"ts": now, "session_id": session_id, "signature": m["signature"], "state": "noted"} for m in misses]
    if not all(_append(retros_path(), row) for row in rows):
        return None
    behind = freshness_line()
    return {"systemMessage": f"{behind}\n{note(len(misses))}" if behind else note(len(misses))}


def briefs(misses: list[dict[str, Any]]) -> str:
    """One labelled brief per miss, for `retro pending --briefs`."""
    return "\n\n".join(f"=== Retro brief {i} of {len(misses)} ===\n{brief(m)}" for i, m in enumerate(misses, 1))


def summary() -> dict[str, Any]:
    """What `borg link` shows: how many misses have no retro and the newest few, as `kind: subject`."""
    rows = pending()
    newest = [f"{r.get('kind')}: {_subject(r)[:60]}" for r in reversed(rows[-SHOWN_MAX:])]
    return {"count": len(rows), "newest": newest}


def record_done(args: argparse.Namespace) -> int:
    """`retro done`: append the golden row and mark the signature finished."""
    miss = next((r for r in _read(usage.misses_path()) if r.get("signature") == args.signature), None)
    if miss is None:
        print(f"retro: no miss with signature {args.signature}", file=sys.stderr)
        return 1
    reproduced = bool(args.q and args.expect)
    if not (reproduced or args.note):
        print(
            "retro: give --q and --expect (the golden row), or --note for a miss that did not reproduce",
            file=sys.stderr,
        )
        return 1
    today = usage.now_iso()[:10]
    ok = True
    if reproduced:
        golden = {
            "id": args.id or f"retro-{args.signature}",
            "q": args.q,
            "expect": args.expect,
            "key": args.key or "",
            "miss": miss.get("kind"),
            "repo": args.repo or "",
            "retro": f"{today} {args.pr}".strip(),
        }
        ok = _append(golden_path(), golden)
    ledger = {"ts": usage.now_iso(), "session_id": miss.get("session_id"), "signature": args.signature, "state": "done"}
    if args.pr:
        ledger["pr"] = args.pr
    if args.note:
        ledger["note"] = args.note[:500]
    ok = _append(retros_path(), ledger) and ok
    print(f"retro {args.signature}: {'recorded' if ok else 'could not write the logs'}")
    return 0 if ok else 1


def _hook() -> None:
    """Read the Stop payload from stdin and print the note, if any. Exit 0 whatever happens."""
    try:
        with open(0, encoding="utf-8", errors="replace", closefd=False) as handle:
            payload = json.loads(handle.read() or "{}")
        result = verdict(payload) if isinstance(payload, dict) else None
        if result:
            print(json.dumps(result))
    # JUSTIFICATION: a Stop hook that raises must not disturb the session; the fail-open contract is the point.
    except Exception:  # pylint: disable=broad-exception-caught
        pass


def main(argv: list[str] | None = None) -> int:
    """`hook`, `pending` or `done`."""
    # JUSTIFICATION: argparse's builder chain (parser, sub-parsers) is the library's own API shape.
    # pylint: disable=clean-arch-demeter
    parser = argparse.ArgumentParser(prog="borg recall retro")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("hook")
    sub.add_parser("pending").add_argument("--briefs", action="store_true")
    done = sub.add_parser("done")
    done.add_argument("signature")
    done.add_argument("--pr", default="")
    done.add_argument("--q", default="")
    done.add_argument("--expect", action="append", default=[])
    done.add_argument("--key", default="")
    done.add_argument("--repo", default="")
    done.add_argument("--id", default="")
    done.add_argument("--note", default="")
    args = parser.parse_args(argv)
    if args.cmd == "hook":
        _hook()
        return 0
    if args.cmd == "pending":
        rows = pending()
        if rows and (behind := freshness_line()):
            print(behind)
        for row in rows:
            print(f"{row.get('signature')}  {row.get('kind')}  {row.get('ts')}  {_subject(row)[:80]}")
        if args.briefs and rows:
            print("\n" + briefs(rows))
        return 0
    return record_done(args)


if __name__ == "__main__":
    sys.exit(main())
