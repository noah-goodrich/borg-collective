"""Tier 1 tests for ``borg recall purge``: a temp HOME, XDG_STATE_HOME and CLAUDE_CONFIG_DIR, no model, no network."""

from __future__ import annotations

from pathlib import Path

import pytest

from borg_core.recall import archive, canary, purge

SESSION = "11111111-aaaa"
OTHER = "22222222-bbbb"


@pytest.fixture(autouse=True)
def _env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    home = tmp_path / "home"
    config = tmp_path / "config"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(config))
    monkeypatch.delenv(archive.ENV_SWITCH, raising=False)
    return config / "projects"


def _src(root: Path, rel: str) -> Path:
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("{}\n", encoding="utf-8")
    return path


def _populate(root: Path) -> dict[str, Path]:
    return {
        "main": _src(root, f"-dev-a/{SESSION}.jsonl"),
        "old": _src(root, f"-dev-a/{SESSION}.jsonl.superseded-1"),
        "sub": _src(root, f"-dev-a/{SESSION}/subagents/agent-1.jsonl"),
        "other": _src(root, f"-dev-a/{OTHER}.jsonl"),
        "elsewhere": _src(root, f"-dev-b/{SESSION}.jsonl"),
        "b_other": _src(root, f"-dev-b/{OTHER}.jsonl"),
    }


def _archived() -> set[str]:
    base = archive.archive_dir()
    return {p.relative_to(base).as_posix().rsplit("@", 1)[0] for p in base.rglob("*@*") if p.is_file()}


def test_session_removes_main_superseded_and_subagent_names_across_projects(_env: Path) -> None:
    _populate(_env)
    archive.sweep()
    assert len(_archived()) == 6
    removed = purge.purge(session=SESSION)
    assert len(removed) == 4
    assert _archived() == {f"-dev-a/{OTHER}.jsonl", f"-dev-b/{OTHER}.jsonl"}


def test_session_purge_removes_no_other_session(_env: Path) -> None:
    _populate(_env)
    archive.sweep()
    purge.purge(session=OTHER)
    names = _archived()
    assert f"-dev-a/{SESSION}.jsonl" in names
    assert f"-dev-a/{OTHER}.jsonl" not in names


def test_session_purge_never_touches_the_source(_env: Path) -> None:
    sources = _populate(_env)
    archive.sweep()
    purge.purge(session=SESSION)
    assert all(p.read_text(encoding="utf-8") == "{}\n" for p in sources.values())


def test_project_removes_every_name_under_that_directory_only(_env: Path) -> None:
    _populate(_env)
    archive.sweep()
    removed = purge.purge(project="-dev-a")
    assert len(removed) == 4
    assert _archived() == {f"-dev-b/{SESSION}.jsonl", f"-dev-b/{OTHER}.jsonl"}
    assert not (archive.archive_dir() / "-dev-a").exists()


def test_all_refuses_without_yes_and_removes_nothing(_env: Path, capsys: pytest.CaptureFixture[str]) -> None:
    _populate(_env)
    archive.sweep()
    assert purge.main(["--all"]) == 2
    assert len(_archived()) == 6
    assert (archive.archive_dir() / archive.STAMP_NAME).exists()
    assert "--yes" in capsys.readouterr().err


def test_all_with_yes_removes_names_and_stamp_and_says_the_next_sweep_rearchives(
    _env: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    sources = _populate(_env)
    archive.sweep()
    purge.purge(session=SESSION)
    assert purge.main(["--all", "--yes"]) == 0
    out = capsys.readouterr().out
    assert "removed 2 archive names" in out
    assert "BORG_TRANSCRIPT_ARCHIVE=0" in out
    assert _archived() == set()
    assert not (archive.archive_dir() / archive.STAMP_NAME).exists()
    assert all(p.exists() for p in sources.values())
    archive.sweep()
    assert len(_archived()) == 6


@pytest.mark.parametrize("args", [["--session", SESSION], ["--project", "-dev-a"], ["--all", "--yes"]])
def test_dry_run_lists_and_removes_nothing(_env: Path, capsys: pytest.CaptureFixture[str], args: list[str]) -> None:
    _populate(_env)
    archive.sweep()
    before = _archived()
    assert purge.main([*args, "--dry-run"]) == 0
    out = capsys.readouterr().out.splitlines()
    assert out[-1].startswith("would remove ")
    assert len(out) > 1
    assert _archived() == before
    assert (archive.archive_dir() / archive.STAMP_NAME).exists()
    assert not (archive.archive_dir() / archive.TOMBSTONE_NAME).exists()


def test_purged_session_is_not_relinked_by_the_next_sweep(_env: Path) -> None:
    _populate(_env)
    archive.sweep()
    purge.purge(session=SESSION)
    result = archive.sweep()
    assert result.linked == 0
    assert _archived() == {f"-dev-a/{OTHER}.jsonl", f"-dev-b/{OTHER}.jsonl"}
    fresh = _src(_env, f"-dev-a/{SESSION}/subagents/agent-2.jsonl")
    later = _src(_env, "-dev-a/33333333-cccc.jsonl")
    assert archive.sweep().linked == 1
    assert "-dev-a/33333333-cccc.jsonl" in _archived()
    assert f"-dev-a/{SESSION}/subagents/agent-2.jsonl" not in _archived()
    assert fresh.exists() and later.exists()


def test_purged_project_is_not_relinked_but_other_projects_still_sweep(_env: Path) -> None:
    _populate(_env)
    archive.sweep()
    purge.purge(project="-dev-a")
    _src(_env, "-dev-a/44444444-dddd.jsonl")
    _src(_env, "-dev-b/55555555-eeee.jsonl")
    assert archive.sweep().linked == 1
    names = _archived()
    assert "-dev-b/55555555-eeee.jsonl" in names
    assert not any(n.startswith("-dev-a/") for n in names)


def test_canary_stays_quiet_for_a_purged_session_whose_live_copy_remains(_env: Path) -> None:
    sources = _populate(_env)
    archive.sweep()
    purge.purge(session=SESSION)
    import os
    import time

    old = time.time() - 5 * 3600
    for path in sources.values():
        os.utime(path, (old, old))
    archive.sweep()
    assert canary.check().healthy


def test_session_purge_says_claude_codes_copy_is_untouched_only_while_it_exists(
    _env: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    sources = _populate(_env)
    archive.sweep()
    assert purge.main(["--session", SESSION]) == 0
    assert "Claude Code's own copy" in capsys.readouterr().out
    for key in ("main", "old", "sub", "elsewhere"):
        sources[key].unlink()
    assert purge.main(["--session", SESSION]) == 0
    out = capsys.readouterr().out
    assert "removed 0 archive names" in out
    assert "Claude Code's own copy" not in out


def test_nothing_matched_is_exit_zero_and_bad_usage_is_exit_two(_env: Path, capsys: pytest.CaptureFixture[str]) -> None:
    archive.sweep()
    assert purge.main(["--session", "nope"]) == 0
    assert "removed 0 archive names" in capsys.readouterr().out
    assert purge.main([]) == 2
    assert purge.main(["--session", "a", "--project", "b"]) == 2
    assert purge.main(["--session", "../x"]) == 2
    assert purge.main(["--bogus"]) == 2
