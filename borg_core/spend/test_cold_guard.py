"""The cold-return guard: the pure decision, the price table's provenance, and the hook's fail-open contract.

Idle time and context are derived from transcript lines the test writes with timestamps relative to the real clock;
no test passes either number in (docs/agents/testing-tiers.md rule 5).
"""

from __future__ import annotations

import io
import json
import os
import re
import subprocess
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

from borg_core.spend import cold_guard, cold_guard_hook, pricing


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _line(minutes_ago: float, *, read: int = 130_000, model: str = "claude-opus-5-5", **extra) -> str:
    stamp = (_now() - timedelta(minutes=minutes_ago)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    usage = {"input_tokens": 10, "cache_read_input_tokens": read, "cache_creation_input_tokens": 0}
    return json.dumps(
        {"type": "assistant", "timestamp": stamp, "message": {"id": "m", "model": model, "usage": usage}, **extra}
    )


def test_a_cold_large_priced_session_is_held_with_derived_numbers():
    found = cold_guard.verdict([_line(61)], _now())
    assert found is not None
    assert found.idle_s in range(61 * 60, 61 * 60 + 2)
    assert found.context == 130_010
    assert found.cost_usd == pytest.approx(130_010 * pricing.rate_for("opus").write_1h / 1e6)


@pytest.mark.parametrize(
    "build",
    [
        lambda: [_line(59)],
        lambda: [_line(90, read=100_000)],
        lambda: [_line(90, model="mystery-9")],
        list,
        lambda: ["garbled"],
        lambda: ['{"half":'],
    ],
)
def test_every_other_session_passes(build):
    """The lines are built inside the test: a list built at collection would age by the length of the run."""
    assert cold_guard.verdict(build(), _now()) is None


def test_the_last_usage_line_counts_and_a_sidechain_or_synthetic_line_does_not():
    lines = [_line(120), _line(2, isSidechain=True), _line(1, model="<synthetic>")]
    found = cold_guard.verdict(lines, _now())
    assert found is not None and found.idle_s >= 119 * 60


@pytest.mark.parametrize("bad", ["12", None, True, -1])
def test_a_non_integer_count_is_skipped_not_summed(bad):
    entry = json.loads(_line(90))
    entry["message"]["usage"]["input_tokens"] = bad
    assert cold_guard.last_call([json.dumps(entry)]) is None


def test_checkpoint_age_reads_the_filename_stamp_in_local_time():
    written = (_now() - timedelta(hours=3)).astimezone()
    name = written.strftime("%Y-%m-%d-%H%M%S") + "-abc123.md"
    assert cold_guard.checkpoint_age_s(name, _now()) in range(3 * 3600 - 2, 3 * 3600 + 2)
    assert cold_guard.checkpoint_age_s("notes.md", _now()) is None


def test_the_hold_message_is_four_lines_naming_idle_context_cost_age_and_the_cheap_path():
    found = cold_guard.verdict([_line(83, read=186_000)], _now())
    message = cold_guard.hold_message(found, 7200)
    assert len(message.splitlines()) == 4
    for part in ("83 min", "186K tokens", "$1.49 at list price", "(2 h old)", "/clear", "/borg-link", "10 minutes"):
        assert part in message


def test_every_price_row_has_a_source_and_a_date():
    assert pricing.RATES
    for family, rate in pricing.RATES:
        assert rate.source.startswith("https://"), family
        assert re.fullmatch(r"\d{4}-\d{2}-\d{2}", rate.read_on), family


def test_the_idle_line_is_the_one_hour_cache():
    assert cold_guard.IDLE_LIMIT_S == pricing.CACHE_TTL_S == 3600


def test_no_price_literal_appears_outside_the_price_table():
    """A model's per-MTok price spelled in another module would drift from the table (the AC3 grep test)."""
    pattern = re.compile(r"\b(6\.25|12\.5)\b")
    root = Path(__file__).resolve().parents[1]
    offenders = [
        str(path.relative_to(root))
        for path in root.rglob("*.py")
        if path.name != "pricing.py" and not path.name.startswith("test_") and pattern.search(path.read_text("utf-8"))
    ]
    assert not offenders


# ─── the hook, in process: every fault is exit 0 ─────────────────────────────


@pytest.fixture(name="sandbox")
def sandbox_fixture(tmp_path, monkeypatch):
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.delenv("BORG_COLD_GUARD", raising=False)
    return tmp_path


def _run(monkeypatch, payload) -> int:
    monkeypatch.setattr("sys.stdin", io.StringIO(payload if isinstance(payload, str) else json.dumps(payload)))
    return cold_guard_hook.main()


def _payload(transcript: Path, **extra) -> dict:
    return {
        "session_id": "s1",
        "transcript_path": str(transcript),
        "cwd": str(transcript.parent),
        "prompt": "go",
        **extra,
    }


def test_the_hook_holds_and_the_resend_passes(sandbox, monkeypatch, capsys):
    transcript = sandbox / "t.jsonl"
    transcript.write_text(_line(90) + "\n", encoding="utf-8")
    assert _run(monkeypatch, _payload(transcript)) == 2
    assert "90 min" in capsys.readouterr().err
    state = sandbox / "state" / "borg" / "cold-guard" / "s1.json"
    assert state.exists()
    assert _run(monkeypatch, _payload(transcript, prompt="reworded")) == 0
    assert not state.exists()
    rows = [
        json.loads(row) for row in (sandbox / "state" / "borg" / "cold-guard.jsonl").read_text("utf-8").splitlines()
    ]
    assert [row["event"] for row in rows] == ["hold", "pass"]
    assert rows[0]["context"] == 130_010 and rows[0]["idle_s"] >= 90 * 60


def test_a_stale_hold_file_from_an_abandoned_session_is_pruned_on_the_next_hold(sandbox, monkeypatch):
    transcript = sandbox / "t.jsonl"
    transcript.write_text(_line(90) + "\n", encoding="utf-8")
    stale = sandbox / "state" / "borg" / "cold-guard" / "gone.json"
    stale.parent.mkdir(parents=True)
    stale.write_text("{}", encoding="utf-8")
    os.utime(stale, (0, 0))
    assert _run(monkeypatch, _payload(transcript)) == 2
    assert not stale.exists()


def test_a_unicode_line_separator_inside_a_json_string_does_not_cut_the_line(sandbox, monkeypatch):
    transcript = sandbox / "t.jsonl"
    entry = json.loads(_line(90))
    entry["message"]["note"] = "a\u2028b"
    transcript.write_text(json.dumps(entry, ensure_ascii=False) + "\n", encoding="utf-8")
    assert _run(monkeypatch, _payload(transcript)) == 2


@pytest.mark.parametrize(
    "case",
    [
        "missing",
        "garbled",
        "empty",
        "unpriced",
        "no-path",
        "bad-payload",
        "list-payload",
        "no-session",
        "unsafe-session",
    ],
)
def test_every_fault_exits_zero(sandbox, monkeypatch, case):
    """The mutation check: change `main`'s except branch to return 1 and the garbled-payload cases go red."""
    transcript = sandbox / "t.jsonl"
    transcript.write_text(_line(90, model="mystery-9" if case == "unpriced" else "claude-opus-5-5") + "\n", "utf-8")
    payload: object = _payload(transcript)
    if case == "missing":
        transcript.unlink()
    elif case == "garbled":
        transcript.write_bytes(b"\xff\xfe not json\n{")
    elif case == "empty":
        transcript.write_text("", encoding="utf-8")
    elif case == "no-path":
        del payload["transcript_path"]  # type: ignore[attr-defined]
    elif case == "bad-payload":
        payload = "not json"
    elif case == "list-payload":
        payload = "[1, 2]"
    elif case == "no-session":
        del payload["session_id"]  # type: ignore[attr-defined]
    elif case == "unsafe-session":
        payload["session_id"] = "../../etc/x"  # type: ignore[index]
    assert _run(monkeypatch, payload) == 0


def test_the_kill_switch_passes_without_reading_anything(sandbox, monkeypatch):
    transcript = sandbox / "t.jsonl"
    transcript.write_text(_line(90) + "\n", encoding="utf-8")
    monkeypatch.setenv("BORG_COLD_GUARD", "0")
    assert _run(monkeypatch, _payload(transcript)) == 0


def test_only_the_tail_is_read(sandbox, monkeypatch):
    transcript = sandbox / "t.jsonl"
    filler = json.dumps({"type": "user", "message": {"content": "x" * 1000}}) + "\n"
    transcript.write_text(_line(90) + "\n" + filler * 1000, encoding="utf-8")
    assert transcript.stat().st_size > cold_guard_hook.TAIL_BYTES
    assert _run(monkeypatch, _payload(transcript)) == 0


# ─── the hold writes a fresh checkpoint first ────────────────────────────────


def _borg_repo(sandbox: Path, monkeypatch, *, seeded_hours_ago: float | None = None) -> Path:
    """A git repository that borg lives in (`.borg/checkpoints`), optionally holding one older checkpoint."""
    monkeypatch.setenv("HOME", str(sandbox / "home"))
    monkeypatch.delenv("BORG_ORCHESTRATOR_ROOT", raising=False)
    monkeypatch.delenv("BORG_CHECKPOINT_PREPARE_NOW", raising=False)
    repo = sandbox / "repo"
    store = repo / ".borg" / "checkpoints"
    store.mkdir(parents=True)
    subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
    if seeded_hours_ago is not None:
        written = (_now() - timedelta(hours=seeded_hours_ago)).astimezone()
        (store / (written.strftime("%Y-%m-%d-%H%M%S") + "-abcdef.md")).write_text("old\n", encoding="utf-8")
    return repo


def _cold_payload(sandbox: Path, repo: Path, **extra) -> dict:
    transcript = sandbox / "t.jsonl"
    transcript.write_text(_line(90) + "\n", encoding="utf-8")
    return {**_payload(transcript), "cwd": str(repo), **extra}


def test_a_hold_writes_a_fresh_checkpoint_first_and_the_message_names_it(sandbox, monkeypatch, capsys):
    repo = _borg_repo(sandbox, monkeypatch, seeded_hours_ago=3)
    payload = _cold_payload(sandbox, repo)
    assert _run(monkeypatch, payload) == 2
    names = sorted(p.name for p in (repo / ".borg" / "checkpoints").glob("*.md"))
    assert len(names) == 2
    fresh = names[-1]
    assert 0 <= cold_guard.checkpoint_age_s(fresh, _now()) < 30
    body = (repo / ".borg" / "checkpoints" / fresh).read_text("utf-8")
    assert "trigger=cold-return" in body and "session=s1" in body
    err = capsys.readouterr().err
    assert "restores the checkpoint just written" in err
    assert "old)" not in err
    assert len(err.splitlines()) == 4


def test_the_resend_after_a_hold_writes_nothing_more(sandbox, monkeypatch):
    repo = _borg_repo(sandbox, monkeypatch)
    payload = _cold_payload(sandbox, repo)
    assert _run(monkeypatch, payload) == 2
    before = sorted((repo / ".borg" / "checkpoints").iterdir())
    assert _run(monkeypatch, {**payload, "prompt": "reworded"}) == 0
    assert sorted((repo / ".borg" / "checkpoints").iterdir()) == before


@pytest.mark.parametrize("case", ["warm", "slash", "bang", "subagent", "kill-switch"])
def test_nothing_is_written_when_the_prompt_is_not_held(sandbox, monkeypatch, case):
    repo = _borg_repo(sandbox, monkeypatch)
    payload = _cold_payload(sandbox, repo)
    if case == "warm":
        (sandbox / "t.jsonl").write_text(_line(5) + "\n", encoding="utf-8")
    elif case == "slash":
        payload["prompt"] = "/clear"
    elif case == "bang":
        payload["prompt"] = "!ls"
    elif case == "subagent":
        payload["agent_id"] = "a1"
    else:
        monkeypatch.setenv("BORG_COLD_GUARD", "0")
    assert _run(monkeypatch, payload) == 0
    assert not list((repo / ".borg" / "checkpoints").iterdir())


def test_a_writer_that_raises_still_holds_with_the_age_of_the_old_checkpoint(sandbox, monkeypatch, capsys):
    repo = _borg_repo(sandbox, monkeypatch, seeded_hours_ago=3)

    def boom(_payload: dict) -> str:
        raise RuntimeError("disk full")

    monkeypatch.setattr(cold_guard_hook.precompact_hook, "write_checkpoint", boom)
    assert _run(monkeypatch, _cold_payload(sandbox, repo)) == 2
    err = capsys.readouterr().err
    assert "the newest checkpoint (3 h old)" in err
    assert "just written" not in err
    assert (sandbox / "state" / "borg" / "cold-guard" / "s1.json").exists()


def test_a_writer_that_returns_nothing_holds_with_the_old_age_wording(sandbox, monkeypatch, capsys):
    repo = _borg_repo(sandbox, monkeypatch, seeded_hours_ago=3)
    monkeypatch.setattr(cold_guard_hook.precompact_hook, "write_checkpoint", lambda _payload: "")
    assert _run(monkeypatch, _cold_payload(sandbox, repo)) == 2
    assert "the newest checkpoint (3 h old)" in capsys.readouterr().err


def test_a_repository_nobody_registered_with_borg_gets_no_directory_and_the_old_message(sandbox, monkeypatch, capsys):
    monkeypatch.setenv("HOME", str(sandbox / "home"))
    monkeypatch.delenv("BORG_ORCHESTRATOR_ROOT", raising=False)
    repo = sandbox / "plain"
    repo.mkdir()
    subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
    assert _run(monkeypatch, _cold_payload(sandbox, repo)) == 2
    assert not (repo / ".borg").exists()
    err = capsys.readouterr().err
    assert "restores the newest checkpoint, then" in err


def test_the_payload_the_writer_gets_names_cwd_session_transcript_and_the_cold_return_trigger(sandbox, monkeypatch):
    repo = _borg_repo(sandbox, monkeypatch)
    seen: list[dict] = []
    monkeypatch.setattr(cold_guard_hook.precompact_hook, "write_checkpoint", lambda p: seen.append(p) or "x.md")
    payload = _cold_payload(sandbox, repo)
    assert _run(monkeypatch, payload) == 2
    assert seen == [
        {
            "cwd": str(repo),
            "session_id": "s1",
            "transcript_path": payload["transcript_path"],
            "trigger": "cold-return",
        }
    ]


def test_a_session_started_in_a_subdirectory_reads_the_repository_root_checkpoints(sandbox, monkeypatch, capsys):
    repo = _borg_repo(sandbox, monkeypatch, seeded_hours_ago=3)
    sub = repo / "pkg" / "deep"
    sub.mkdir(parents=True)
    monkeypatch.setattr(cold_guard_hook.precompact_hook, "write_checkpoint", lambda _payload: "")
    assert _run(monkeypatch, _cold_payload(sandbox, repo, cwd=str(sub))) == 2
    assert "the newest checkpoint (3 h old)" in capsys.readouterr().err
    assert not (sub / ".borg").exists()


def test_a_subdirectory_session_writes_into_the_repository_root_store(sandbox, monkeypatch, capsys):
    repo = _borg_repo(sandbox, monkeypatch, seeded_hours_ago=3)
    sub = repo / "pkg"
    sub.mkdir()
    assert _run(monkeypatch, _cold_payload(sandbox, repo, cwd=str(sub))) == 2
    assert len(list((repo / ".borg" / "checkpoints").glob("*.md"))) == 2
    assert "just written" in capsys.readouterr().err


def test_the_fresh_message_is_four_lines_and_names_the_cheap_path():
    found = cold_guard.verdict([_line(83, read=186_000)], _now())
    message = cold_guard.hold_message(found, None, fresh=True)
    assert len(message.splitlines()) == 4
    assert "Cheap path: /clear restores the checkpoint just written, then /borg-link." in message
