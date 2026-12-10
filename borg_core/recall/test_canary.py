"""Tier 1 tests for the archive coverage canary: a temp HOME, fixed mtimes, no model, no network."""

from __future__ import annotations

import json
import os
import time
from pathlib import Path

import pytest

from borg_core.recall import archive, canary

HOUR = 3600


@pytest.fixture(autouse=True)
def _home(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.delenv("CLAUDE_CONFIG_DIR", raising=False)
    monkeypatch.delenv(archive.ENV_SWITCH, raising=False)
    return home


def _transcript(home: Path, name: str, age: float) -> Path:
    path = home / ".claude" / "projects" / "-dev-a" / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("{}\n", encoding="utf-8")
    when = time.time() - age
    os.utime(path, (when, when))
    return path


def _stamp(age: float) -> None:
    directory = archive.archive_dir()
    directory.mkdir(parents=True, exist_ok=True)
    (directory / archive.STAMP_NAME).write_text(json.dumps({"version": 1, "ts": time.time() - age}), encoding="utf-8")


def test_healthy_after_a_real_sweep_is_silent(_home: Path, capsys: pytest.CaptureFixture[str]) -> None:
    _transcript(_home, "s1.jsonl", 2 * HOUR)
    archive.sweep()
    assert canary.check().healthy
    assert canary.main() == 0
    assert capsys.readouterr().out == ""


def test_fires_for_an_old_unarchived_transcript(_home: Path, capsys: pytest.CaptureFixture[str]) -> None:
    for n in range(5):
        _transcript(_home, f"old{n}.jsonl", 5 * HOUR)
    _stamp(HOUR)
    result = canary.check()
    assert result.unarchived == 5
    assert len(result.examples) == 3
    assert not result.stamp_stale
    assert canary.main() == 1
    out = capsys.readouterr().out.splitlines()
    assert out[0] == "transcript archive: 5 transcripts not archived, run borg recall archive"
    assert len(out) == 4
    assert all(".jsonl" in line for line in out[1:])


def test_a_transcript_newer_than_the_stamp_is_not_counted(_home: Path) -> None:
    _transcript(_home, "fresh.jsonl", 60)
    _stamp(HOUR)
    assert canary.check().healthy


def test_a_transcript_written_during_the_sweep_is_within_the_grace(_home: Path) -> None:
    _transcript(_home, "mid.jsonl", HOUR + 60)
    _stamp(HOUR)
    assert canary.check().healthy


def test_an_archived_transcript_is_not_counted(_home: Path) -> None:
    live = _transcript(_home, "kept.jsonl", 5 * HOUR)
    other = archive.archive_dir() / "-dev-a" / f"kept.jsonl@{live.stat().st_ino}"
    other.parent.mkdir(parents=True)
    os.link(live, other)
    _stamp(HOUR)
    assert canary.check().healthy


def test_fires_for_a_stale_stamp(_home: Path, capsys: pytest.CaptureFixture[str]) -> None:
    _stamp(3 * 86400)
    result = canary.check()
    assert result.stamp_stale
    assert canary.main() == 1
    assert capsys.readouterr().out.strip() == "transcript archive: last sweep 3d ago, run borg recall archive"


def test_a_stamp_just_inside_24h_is_healthy(_home: Path) -> None:
    _stamp(23 * HOUR)
    assert canary.check().healthy


def test_fires_for_a_missing_stamp(_home: Path, capsys: pytest.CaptureFixture[str]) -> None:
    result = canary.check()
    assert result.stamp_missing
    assert canary.main() == 1
    assert "no sweep on record" in capsys.readouterr().out


def test_a_malformed_stamp_counts_as_missing(_home: Path) -> None:
    directory = archive.archive_dir()
    directory.mkdir(parents=True)
    (directory / archive.STAMP_NAME).write_text("not json", encoding="utf-8")
    assert canary.check().stamp_missing


def test_silent_when_switched_off(
    _home: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    _transcript(_home, "old.jsonl", 5 * HOUR)
    monkeypatch.setenv(archive.ENV_SWITCH, "0")
    assert canary.main() == 0
    assert capsys.readouterr().out == ""


def test_archive_main_check_flag_dispatches_to_the_canary(_home: Path, capsys: pytest.CaptureFixture[str]) -> None:
    assert archive.main(["--check"]) == 1
    assert "no sweep on record" in capsys.readouterr().out
    archive.sweep()
    assert archive.main(["--check"]) == 0


def test_check_over_1650_transcripts_is_fast(_home: Path) -> None:
    projects = _home / ".claude" / "projects"
    for d in range(33):
        folder = projects / f"-dev-{d}"
        folder.mkdir(parents=True)
        for n in range(50):
            (folder / f"s{n}.jsonl").write_text("{}\n", encoding="utf-8")
    archive.sweep()
    start = time.perf_counter()
    result = canary.check()
    elapsed = time.perf_counter() - start
    print(f"canary check over 1650 transcripts: {elapsed * 1000:.0f} ms")
    assert result.healthy
    assert elapsed < 1.0, f"canary took {elapsed:.2f}s over 1650 transcripts"
