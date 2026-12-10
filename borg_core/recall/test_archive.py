"""Tier 1 tests for the transcript archive sweep: a temp HOME, no model, no network."""

from __future__ import annotations

import errno
import json
import os
import threading
from pathlib import Path

import pytest

from borg_core.recall import archive


@pytest.fixture(autouse=True)
def _home(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.delenv("CLAUDE_CONFIG_DIR", raising=False)
    monkeypatch.delenv(archive.ENV_SWITCH, raising=False)
    return home


def _write(path: Path, text: str = "{}\n") -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def _populate(home: Path) -> list[Path]:
    projects = home / ".claude" / "projects"
    return [
        _write(projects / "-dev-a" / "s1.jsonl", "one\n"),
        _write(projects / "-dev-a" / "s1" / "subagents" / "agent-1.jsonl", "sub\n"),
        _write(projects / "-dev-b" / "s2.jsonl.superseded-123", "old\n"),
        _write(projects / "-dev-b" / "s3.jsonl", "three\n"),
    ]


def _archived(root: Path) -> list[Path]:
    return sorted(p for p in root.rglob("*") if p.is_file() and "@" in p.name)


def test_sweep_links_every_jsonl_and_superseded_file(_home: Path) -> None:
    sources = _populate(_home)
    _write(_home / ".claude" / "projects" / "-dev-a" / "notes.txt")
    result = archive.sweep()
    assert (result.seen, result.linked) == (4, 4)
    for src in sources:
        rel = src.relative_to(_home / ".claude" / "projects")
        dest = archive.archive_dir() / archive.archive_name(rel, src.stat().st_ino)
        assert dest.exists() and dest.samefile(src)
    assert len(_archived(archive.archive_dir())) == 4


def test_second_sweep_changes_nothing(_home: Path) -> None:
    _populate(_home)
    archive.sweep()
    before = sorted(str(p) for p in archive.archive_dir().rglob("*"))
    again = archive.sweep()
    assert again.linked == 0
    after = [p for p in sorted(str(p) for p in archive.archive_dir().rglob("*"))]
    assert after == before


def test_inode_swap_adds_a_second_name_and_keeps_the_first(_home: Path) -> None:
    src = _populate(_home)[0]
    first_inode = src.stat().st_ino
    archive.sweep()
    src.unlink()
    _write(src, "replacement\n")
    assert src.stat().st_ino != first_inode
    result = archive.sweep()
    assert result.linked == 1
    rel = src.relative_to(_home / ".claude" / "projects")
    kept = archive.archive_dir() / archive.archive_name(rel, first_inode)
    added = archive.archive_dir() / archive.archive_name(rel, src.stat().st_ino)
    assert kept.read_text(encoding="utf-8") == "one\n"
    assert added.read_text(encoding="utf-8") == "replacement\n"


def test_in_place_append_grows_the_archived_link(_home: Path) -> None:
    src = _populate(_home)[0]
    archive.sweep()
    with src.open("a", encoding="utf-8") as handle:
        handle.write("more\n")
    assert archive.sweep().linked == 0
    rel = src.relative_to(_home / ".claude" / "projects")
    assert (archive.archive_dir() / archive.archive_name(rel, src.stat().st_ino)).read_text() == "one\nmore\n"


def test_deleting_a_source_leaves_the_archive_copy_readable(_home: Path) -> None:
    sources = _populate(_home)
    archive.sweep()
    for src in sources:
        src.unlink()
    assert archive.sweep().seen == 0
    texts = sorted(p.read_text(encoding="utf-8") for p in _archived(archive.archive_dir()))
    assert texts == ["old\n", "one\n", "sub\n", "three\n"]


def test_exdev_exits_nonzero_naming_exdev_and_both_paths(
    _home: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    src = _populate(_home)[0]

    def fake_link(*_args: object, **_kwargs: object) -> None:
        raise OSError(errno.EXDEV, "Invalid cross-device link")

    monkeypatch.setattr(os, "link", fake_link)
    assert archive.main([]) == 1
    err = capsys.readouterr().err
    assert "EXDEV" in err
    assert str(src) in err and str(archive.archive_dir()) in err
    assert not (archive.archive_dir() / archive.STAMP_NAME).exists()


def test_switch_off_is_a_no_op(_home: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _populate(_home)
    monkeypatch.setenv(archive.ENV_SWITCH, "0")
    assert archive.main([]) == 0
    assert not archive.archive_dir().exists()


def test_stamp_records_the_sweep(_home: Path) -> None:
    _populate(_home)
    archive.sweep()
    stamp = json.loads((archive.archive_dir() / archive.STAMP_NAME).read_text(encoding="utf-8"))
    assert (stamp["version"], stamp["seen"], stamp["linked"]) == (1, 4, 4)
    assert stamp["iso"].endswith("Z") and isinstance(stamp["ts"], float)
    assert stamp["source"] == str(_home / ".claude" / "projects")


def test_concurrent_sweeps_neither_error_nor_duplicate(_home: Path) -> None:
    _populate(_home)
    errors: list[BaseException] = []

    def run() -> None:
        try:
            archive.sweep()
        except BaseException as exc:  # noqa: BLE001 -- the test asserts none escaped
            errors.append(exc)

    threads = [threading.Thread(target=run) for _ in range(6)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    assert not errors
    assert len(_archived(archive.archive_dir())) == 4
    assert not list(archive.archive_dir().rglob(".tmp-*"))


def test_missing_source_root_sweeps_nothing(_home: Path) -> None:
    result = archive.sweep()
    assert (result.seen, result.linked) == (0, 0)
