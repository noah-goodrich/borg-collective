"""Durable operation receipts for scripted batches; never execute recorded data."""

from __future__ import annotations

import hashlib
from datetime import datetime, timezone
from pathlib import Path

from borg_core.cortex_cost import storage

MAX_OPERATIONS = 500


def _valid_digest(value: str) -> None:
    if not isinstance(value, str) or len(value) != 64 or any(char not in "0123456789abcdef" for char in value):
        raise ValueError("input digest must be a lowercase SHA-256 of inputs, revision, policy, and environment")


def record(path: Path, operation: str, digest: str, status: str, artifact: str = "") -> dict:
    """Record a batch step; successful steps are reusable only for identical inputs."""
    _valid_digest(digest)
    if not operation or len(operation) > 120 or any(ord(char) < 32 for char in operation):
        raise ValueError("operation must be a short printable identifier")
    if status not in {"started", "succeeded", "failed", "uncertain"}:
        raise ValueError("unsupported operation status")
    if len(artifact) > 500 or "\n" in artifact:
        raise ValueError("artifact must be a short path, not inline output")
    with storage.locked(path.with_suffix(".lock")):
        journal = storage.read_json(path, missing={"schema_version": 1, "operations": {}})
        operations = _operations(journal)
        key = hashlib.sha256(operation.encode()).hexdigest()
        if key not in operations and len(operations) >= MAX_OPERATIONS:
            raise ValueError("journal is full; start a new bounded batch")
        existing = operations.get(key, {})
        if existing.get("digest") == digest and existing.get("status") == "succeeded":
            return {"status": "already_succeeded", "artifact": existing.get("artifact", "")}
        operations[key] = {
            "operation": operation,
            "digest": digest,
            "status": status,
            "artifact": artifact,
            "updated_at": datetime.now(timezone.utc).isoformat(),
        }
        storage.atomic_json(path, journal)
        return {"status": status, "operation": operation}


def _operations(journal: dict) -> dict:
    operations = journal.get("operations")
    if journal.get("schema_version") != 1 or not isinstance(operations, dict):
        raise ValueError("unsupported operation journal")
    if any(not isinstance(row, dict) for row in operations.values()):
        raise ValueError("invalid operation journal row")
    return operations


def pending(path: Path, expected: dict[str, str]) -> dict:
    """Classify outstanding work offline; uncertain writes always require readback."""
    journal = storage.read_json(path, missing={"schema_version": 1, "operations": {}})
    operations = _operations(journal)
    result: dict[str, list] = {"reuse": [], "run": [], "readback": []}
    for operation, digest in expected.items():
        _valid_digest(digest)
        row = operations.get(hashlib.sha256(operation.encode()).hexdigest(), {})
        bucket = {"started": "readback", "uncertain": "readback"}.get(row.get("status"))
        if bucket is None:
            bucket = "reuse" if row.get("digest") == digest and row.get("status") == "succeeded" else "run"
        result[bucket].append(operation)
    return result
