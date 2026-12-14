"""The impure half of the cold-return guard: `hooks/borg-cold-return-guard.sh` runs `python3 -m` on this.

UserPromptSubmit, main sessions only. Exit 2 holds the first prompt of a cold, large session (stderr is the message the
user reads; Claude Code appends the original prompt); exit 0 lets it through. The decision is `cold_guard.verdict`.

FAILS OPEN: `BORG_COLD_GUARD=0` (the wrapper also honors `BORG_NO_SESSION_HOOKS=1`), a subagent payload, a slash or bang
prompt, a missing or garbled transcript, an empty tail, an unpriced model, an unwritable state directory and any crash
all exit 0. A hold is only issued after its state
file is on disk, because without one the resend could never pass. A hold first writes a fresh checkpoint (the PreCompact
writer, trigger `cold-return`) so /clear restores this session's work; a writer failure only changes the message.

State: `<state root>/cold-guard/<session_id>.json` records the hold; any prompt within RESEND_WINDOW_S of it passes.
Log: `<state root>/cold-guard.jsonl`, one row per hold and per pass, rotated by `retention.rotate_log`.
"""

from __future__ import annotations

import json
import os
import re
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

from borg_core import paths, retention
from borg_core.checkpoint import precompact, precompact_hook, prepare_shell
from borg_core.spend import cold_guard

TAIL_BYTES = 256 * 1024
_SAFE_ID = re.compile(r"^[A-Za-z0-9_-]{1,128}$")


def _tail(path: str) -> list[str]:
    """The last `TAIL_BYTES` of the transcript as lines, the first (possibly cut) line dropped."""
    with open(path, "rb") as handle:
        size = handle.seek(0, os.SEEK_END)
        handle.seek(max(0, size - TAIL_BYTES))
        raw = handle.read().decode("utf-8", errors="replace")
    lines = str.split(raw, "\n")  # not splitlines: U+2028 and friends can sit inside a JSON string
    return lines[1:] if size > TAIL_BYTES else lines


def _log_cap() -> int:
    """`BORG_LOG_CAP_BYTES` as `_borg_rotate_log` reads it, else the shared default."""
    try:
        return int(os.environ["BORG_LOG_CAP_BYTES"])
    except (KeyError, ValueError):
        return retention.LOG_CAP_BYTES


def _log(row: dict) -> None:
    """Append one JSONL row; a failure is swallowed, the hold or pass stands."""
    try:
        log = paths.state_root() / "cold-guard.jsonl"
        log.parent.mkdir(parents=True, exist_ok=True)
        retention.rotate_log(log, _log_cap())
        with log.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(row, separators=(",", ":")) + "\n")
    except OSError:
        pass


def _prune(directory: Path) -> None:
    """Delete hold files past the resend window, so abandoned sessions leave nothing behind."""
    for old in directory.glob("*.json"):
        try:
            if time.time() - old.stat().st_mtime > cold_guard.RESEND_WINDOW_S:
                old.unlink(missing_ok=True)
        except OSError:
            pass


def _held_at(state: Path) -> dict | None:
    """The recorded hold when it is still inside the resend window, else None."""
    try:
        held = json.loads(state.read_text(encoding="utf-8"))
        return held if time.time() - float(held["held_at"]) <= cold_guard.RESEND_WINDOW_S else None
    except (OSError, ValueError, KeyError, TypeError):
        return None


def _prompt_passes_unseen(payload: dict) -> bool:
    """A subagent, a slash command (/clear included) or a bang command is never held."""
    prompt = payload.get("prompt")
    return "agent_id" in payload or not isinstance(prompt, str) or prompt.lstrip()[:1] in ("", "/", "!")


def _checkpoint_age(cwd: object, now: datetime) -> int | None:
    """Age of the newest checkpoint in the repository root's store, the one the writer and /clear use."""
    if not isinstance(cwd, str) or not cwd:
        return None
    root = prepare_shell.repository_root(cwd, prepare_shell.Budget())
    name, _ = precompact_hook.newest_checkpoint(os.path.join(root, ".borg", "checkpoints"))
    return cold_guard.checkpoint_age_s(name, now) if name else None


def _write_fresh_checkpoint(payload: dict) -> bool:
    """Write the checkpoint /clear will restore; True only when a file was written. Any failure is False."""
    try:
        return bool(
            precompact_hook.write_checkpoint(
                {
                    "cwd": payload.get("cwd"),
                    "session_id": payload.get("session_id"),
                    "transcript_path": payload.get("transcript_path"),
                    "trigger": precompact.COLD_RETURN_TRIGGER,
                }
            )
        )
    # JUSTIFICATION: the hold must still happen when the writer fails, by contract
    except Exception:  # pylint: disable=broad-exception-caught
        return False


def run(payload: dict) -> int:
    """The exit status for one UserPromptSubmit payload; prints the hold message to stderr."""
    session = payload.get("session_id")
    if _prompt_passes_unseen(payload) or not isinstance(session, str) or not _SAFE_ID.match(session):
        return 0
    now = datetime.now(timezone.utc)
    state = paths.state_root() / "cold-guard" / f"{session}.json"
    held = _held_at(state)
    if held is not None:
        _log({"ts": datetime.isoformat(now), "event": "pass", "session_id": session, **held.get("facts", {})})
        state.unlink(missing_ok=True)
        return 0
    transcript = payload.get("transcript_path")
    if not isinstance(transcript, str) or not transcript:
        return 0
    found = cold_guard.verdict(_tail(transcript), now)
    if found is None:
        return 0
    facts = {
        "idle_s": found.idle_s,
        "context": found.context,
        "model": found.model,
        "cost_usd": round(found.cost_usd, 4),
    }
    state.parent.mkdir(parents=True, exist_ok=True)
    _prune(state.parent)
    state.write_text(json.dumps({"held_at": time.time(), "facts": facts}), encoding="utf-8")
    _log({"ts": datetime.isoformat(now), "event": "hold", "session_id": session, **facts})
    fresh = _write_fresh_checkpoint(payload)
    age = None if fresh else _checkpoint_age(payload.get("cwd"), now)
    print(cold_guard.hold_message(found, age, fresh=fresh), end="", file=sys.stderr)
    return 2


def main() -> int:
    """Read the payload from stdin; any failure at all is a pass."""
    if os.environ.get("BORG_COLD_GUARD") == "0":
        return 0
    try:
        payload = json.load(sys.stdin)
        return run(payload) if isinstance(payload, dict) else 0
    # JUSTIFICATION: a hook on every prompt must fail open on any error, by contract
    except Exception:  # pylint: disable=broad-exception-caught
        return 0


if __name__ == "__main__":
    sys.exit(main())
