"""Scripted batch recovery must not replay completed or uncertain writes."""

import socket
import subprocess

import pytest

from borg_core.cortex_cost import journal

DIGEST = "a" * 64


def test_saved_success_and_uncertainty(tmp_path, monkeypatch):
    def refuse(*_args, **_kwargs):
        raise AssertionError("journal cannot invoke a model, network, or subprocess")

    monkeypatch.setattr(subprocess, "run", refuse)
    monkeypatch.setattr(socket, "create_connection", refuse)
    path = tmp_path / "receipt.json"
    journal.record(path, "page-a", DIGEST, "succeeded", "artifacts/page-a.json")
    journal.record(path, "page-b", DIGEST, "started")
    journal.record(path, "page-c", DIGEST, "failed")
    result = journal.pending(path, {"page-a": DIGEST, "page-b": DIGEST, "page-c": DIGEST, "page-d": DIGEST})
    assert result == {"reuse": ["page-a"], "readback": ["page-b"], "run": ["page-c", "page-d"]}
    before = path.read_bytes()
    assert journal.record(path, "page-a", DIGEST, "started")["status"] == "already_succeeded"
    assert path.read_bytes() == before
    assert journal.pending(path, {"page-a": "b" * 64})["run"] == ["page-a"]


def test_missing_journal_does_not_write(tmp_path):
    path = tmp_path / "missing/file.json"
    assert journal.pending(path, {"a": DIGEST})["run"] == ["a"]
    assert not path.parent.exists()


def test_invalid_digest_and_status_rejected(tmp_path):
    with pytest.raises(ValueError):
        journal.record(tmp_path / "a.json", "a", "bad", "succeeded")
    with pytest.raises(ValueError):
        journal.record(tmp_path / "a.json", "a", DIGEST, "approved")
